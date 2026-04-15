use cpal::traits::{DeviceTrait, StreamTrait};
use serde::Serialize;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter};

use super::devices::find_device;
use super::wav::pcm_to_wav;

const SAMPLE_RATE: u32 = 16000;
const RMS_INTERVAL_SAMPLES: usize = SAMPLE_RATE as usize / 10;
const SILENCE_THRESHOLD: f32 = 0.001;
const SILENCE_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Clone, Serialize)]
struct AudioLevelPayload {
    source: String,
    level: f32,
}

#[derive(Clone, Serialize)]
struct StatusPayload {
    mic: String,
    monitor: String,
}

struct SilenceTracker {
    last_signal: Instant,
    notified: bool,
}

impl SilenceTracker {
    fn new() -> Self {
        Self {
            last_signal: Instant::now(),
            notified: false,
        }
    }

    fn update(&mut self, rms: f32) {
        if rms >= SILENCE_THRESHOLD {
            self.last_signal = Instant::now();
            self.notified = false;
        }
    }

    fn is_silent(&mut self) -> bool {
        if self.last_signal.elapsed() > SILENCE_TIMEOUT && !self.notified {
            self.notified = true;
            return true;
        }
        false
    }
}

pub struct AudioCapture {
    device_id: String,
    source_type: String,
    chunk_samples: usize,
    running: Arc<AtomicBool>,
}

impl AudioCapture {
    pub fn new(device_id: String, source_type: String, chunk_duration: Duration) -> Self {
        let chunk_samples = (SAMPLE_RATE as f64 * chunk_duration.as_secs_f64()) as usize;
        Self {
            device_id,
            source_type,
            chunk_samples,
            running: Arc::new(AtomicBool::new(false)),
        }
    }

    pub fn start<F>(&self, app_handle: AppHandle, on_chunk: F) -> std::thread::JoinHandle<()>
    where
        F: Fn(Vec<u8>, String) + Send + 'static,
    {
        self.running.store(true, Ordering::SeqCst);
        let running = self.running.clone();
        let device_id = self.device_id.clone();
        let source_type = self.source_type.clone();
        let chunk_samples = self.chunk_samples;

        std::thread::spawn(move || {
            let is_pipewire_id = device_id.starts_with("alsa_")
                || device_id.chars().all(|c| c.is_ascii_digit())
                || device_id.contains("capture")
                || device_id.contains("combined")
                || device_id.contains("meeting");

            if is_pipewire_id {
                // PipeWire/PulseAudio device — use pw-cat directly
                if let Err(e) = parec_capture(
                    &device_id,
                    &source_type,
                    chunk_samples,
                    &running,
                    &app_handle,
                    &on_chunk,
                ) {
                    log::error!("pw-cat capture failed for {}: {}", source_type, e);
                    emit_device_error(&app_handle, &source_type, &e);
                }
            } else {
                // Try cpal for non-PipeWire devices
                if let Err(e) = cpal_capture(
                    &device_id,
                    &source_type,
                    chunk_samples,
                    &running,
                    &app_handle,
                    &on_chunk,
                ) {
                    log::error!("Audio capture failed: {}", e);
                    emit_device_error(&app_handle, &source_type, &e);
                }
            }
        })
    }

    pub fn stop(&self) {
        self.running.store(false, Ordering::SeqCst);
    }
}

fn emit_device_error(app: &AppHandle, source: &str, error: &str) {
    let _ = app.emit(
        "error",
        serde_json::json!({
            "code": "device_error",
            "message": format!("{} error: {}", source, error),
        }),
    );
    emit_status(app, source, "error");
}

fn emit_status(app: &AppHandle, source: &str, status: &str) {
    let (mic, monitor) = if source == "mic" {
        (status.to_string(), "ok".to_string())
    } else {
        ("ok".to_string(), status.to_string())
    };
    let _ = app.emit("status", StatusPayload { mic, monitor });
}

fn emit_level(app: &AppHandle, source: &str, samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum: f32 = samples.iter().map(|s| s * s).sum();
    let rms = (sum / samples.len() as f32).sqrt();
    let _ = app.emit(
        "audio_level",
        AudioLevelPayload {
            source: source.to_string(),
            level: rms,
        },
    );
    rms
}

fn process_buffer<F>(
    buffer: &mut Vec<i16>,
    rms_buf: &mut Vec<f32>,
    chunk_samples: usize,
    source_type: &str,
    app: &AppHandle,
    on_chunk: &F,
    silence: &mut SilenceTracker,
) where
    F: Fn(Vec<u8>, String) + Send + 'static,
{
    if rms_buf.len() >= RMS_INTERVAL_SAMPLES {
        let rms = emit_level(app, source_type, rms_buf);
        silence.update(rms);
        if silence.is_silent() {
            log::warn!("{} silent for 30s", source_type);
            emit_status(app, source_type, "silent");
        }
        rms_buf.clear();
    }

    if buffer.len() >= chunk_samples {
        let chunk: Vec<i16> = buffer.drain(..chunk_samples).collect();
        // Skip silent chunks to avoid Whisper hallucinations
        let chunk_rms: f32 = {
            let sum: f32 = chunk.iter().map(|s| { let f = *s as f32 / 32768.0; f * f }).sum();
            (sum / chunk.len() as f32).sqrt()
        };
        if chunk_rms < SILENCE_THRESHOLD {
            return; // Don't send silence to transcription
        }
        match pcm_to_wav(&chunk, SAMPLE_RATE) {
            Ok(wav) => on_chunk(wav, source_type.to_string()),
            Err(e) => log::error!("WAV encode error: {}", e),
        }
    }
}

fn cpal_capture<F>(
    device_id: &str,
    source_type: &str,
    chunk_samples: usize,
    running: &Arc<AtomicBool>,
    app: &AppHandle,
    on_chunk: &F,
) -> Result<(), String>
where
    F: Fn(Vec<u8>, String) + Send + 'static,
{
    let device = find_device(device_id)?;
    let config = cpal::StreamConfig {
        channels: 1,
        sample_rate: cpal::SampleRate(SAMPLE_RATE),
        buffer_size: cpal::BufferSize::Default,
    };

    let buffer: Arc<Mutex<Vec<i16>>> = Arc::new(Mutex::new(Vec::new()));
    let rms_buf: Arc<Mutex<Vec<f32>>> = Arc::new(Mutex::new(Vec::new()));
    let buf_clone = buffer.clone();
    let rms_clone = rms_buf.clone();
    let app_err = app.clone();
    let src = source_type.to_string();

    let stream = device
        .build_input_stream(
            &config,
            move |data: &[f32], _: &cpal::InputCallbackInfo| {
                let pcm: Vec<i16> = data
                    .iter()
                    .map(|s| (s.clamp(-1.0, 1.0) * 32767.0) as i16)
                    .collect();
                if let Ok(mut buf) = buf_clone.lock() {
                    buf.extend_from_slice(&pcm);
                }
                if let Ok(mut rms) = rms_clone.lock() {
                    rms.extend_from_slice(data);
                }
            },
            move |err| {
                log::error!("Stream error: {}", err);
                emit_device_error(&app_err, &src, &err.to_string());
            },
            None,
        )
        .map_err(|e| e.to_string())?;

    stream.play().map_err(|e| e.to_string())?;

    let mut silence = SilenceTracker::new();

    while running.load(Ordering::SeqCst) {
        std::thread::sleep(Duration::from_millis(50));
        if let (Ok(mut buf), Ok(mut rms)) = (buffer.lock(), rms_buf.lock()) {
            process_buffer(
                &mut buf,
                &mut rms,
                chunk_samples,
                source_type,
                app,
                on_chunk,
                &mut silence,
            );
        }
    }

    drop(stream);
    Ok(())
}

fn parec_capture<F>(
    device_id: &str,
    source_type: &str,
    chunk_samples: usize,
    running: &Arc<AtomicBool>,
    app: &AppHandle,
    on_chunk: &F,
) -> Result<(), String>
where
    F: Fn(Vec<u8>, String) + Send + 'static,
{
    use std::io::Read;

    // Resolve source name
    let source = if device_id.ends_with(".monitor")
        || device_id.starts_with("alsa_input.")
        || device_id.starts_with("alsa_output.")
    {
        device_id.to_string()
    } else {
        format!("{}.monitor", device_id)
    };

    let is_monitor = source.contains(".monitor");

    // Use parec for monitors (pw-cat fails silently), pw-cat for inputs
    let mut child = if is_monitor {
        Command::new("parec")
            .args([
                &format!("--device={}", source),
                "--format=s16le",
                "--channels=1",
                &format!("--rate={}", SAMPLE_RATE),
                "--latency-msec=1",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("parec falhou: {}", e))?
    } else {
        Command::new("pw-cat")
            .args([
                "--record",
                &format!("--target={}", source),
                "--format=s16",
                "--channels=1",
                &format!("--rate={}", SAMPLE_RATE),
                "-",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("pw-cat falhou: {}", e))?
    };

    let mut stdout = child.stdout.take().ok_or("No stdout")?;
    let mut buffer: Vec<i16> = Vec::new();
    let mut rms_buf: Vec<f32> = Vec::new();
    let mut read_buf = [0u8; 3200];
    let mut silence = SilenceTracker::new();

    while running.load(Ordering::SeqCst) {
        let n = stdout
            .read(&mut read_buf)
            .map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }

        for chunk in read_buf[..n].chunks_exact(2) {
            let sample = i16::from_le_bytes([chunk[0], chunk[1]]);
            buffer.push(sample);
            rms_buf.push(sample as f32 / 32768.0);
        }

        process_buffer(
            &mut buffer,
            &mut rms_buf,
            chunk_samples,
            source_type,
            app,
            on_chunk,
            &mut silence,
        );
    }

    let _ = child.kill();
    Ok(())
}
