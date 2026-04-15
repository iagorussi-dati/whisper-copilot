use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use serde::Serialize;
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioDevice {
    pub id: String,
    pub name: String,
    pub device_type: String,
    pub is_default: bool,
}

pub fn list_audio_devices() -> Result<Vec<AudioDevice>, String> {
    if let Ok(devices) = list_via_pactl() {
        if !devices.is_empty() {
            return Ok(devices);
        }
    }
    list_via_cpal()
}

fn list_via_pactl() -> Result<Vec<AudioDevice>, String> {
    let mut devices = Vec::new();

    let output = Command::new("pactl")
        .args(["list", "sources", "short"])
        .output()
        .map_err(|e| e.to_string())?;
    let sources = String::from_utf8_lossy(&output.stdout);

    let default_source = Command::new("pactl")
        .args(["get-default-source"])
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string());

    for line in sources.lines() {
        let parts: Vec<&str> = line.split('\t').collect();
        if parts.len() < 2 {
            continue;
        }
        let pw_id = parts[0].trim().to_string();
        let pulse_name = parts[1].to_string();
        let is_monitor = pulse_name.ends_with(".monitor");
        let device_type = if is_monitor { "monitor" } else { "input" };
        let is_default = default_source.as_ref().map(|d| d == &pulse_name).unwrap_or(false);

        // Build friendly name from pulse_name
        let raw = pulse_name
            .replace("alsa_input.", "")
            .replace("alsa_output.", "")
            .replace(".monitor", "")
            .replace(".analog-stereo", "")
            .replace(".mono-fallback", "");

        let name = if raw.starts_with("usb-") {
            // USB device: extract brand/model from "usb-Brand_Model_Serial-00"
            let inner = raw.trim_start_matches("usb-");
            // Take up to the long serial/zeros part
            let parts: Vec<&str> = inner.split('_').collect();
            let meaningful: Vec<&str> = parts.iter()
                .take_while(|p| !p.chars().all(|c| c == '0' || c == '-' || c.is_ascii_digit()))
                .copied()
                .collect();
            let label = if meaningful.is_empty() {
                inner.split('-').next().unwrap_or(inner).replace('_', " ")
            } else {
                meaningful.join(" ")
                    .replace("Technologies ", "")
                    .replace("Inc ", "")
                    .replace("Inc. ", "")
                    .replace("Corporation ", "")
                    .replace("Corp ", "")
                    .trim().to_string()
            };
            if is_monitor {
                format!("🔊 {} (Monitor)", label)
            } else {
                format!("🎙️ {}", label)
            }
        } else if raw.starts_with("pci-") {
            if is_monitor {
                "🔊 Alto-falante integrado (Monitor)".to_string()
            } else {
                "🎙️ Microfone integrado".to_string()
            }
        } else if is_monitor {
            format!("🔊 {} (Monitor)", raw.replace('-', " ").replace('_', " "))
        } else {
            format!("🎙️ {}", raw.replace('-', " ").replace('_', " "))
        };

        // Always use pulse_name as ID — pw-cat --target works with source names
        let id = pulse_name;

        devices.push(AudioDevice {
            id,
            name,
            device_type: device_type.to_string(),
            is_default,
        });
    }

    Ok(devices)
}

fn list_via_cpal() -> Result<Vec<AudioDevice>, String> {
    let host = cpal::default_host();
    let default_input = host.default_input_device().and_then(|d| d.name().ok());

    let mut devices = Vec::new();
    for device in host.devices().map_err(|e| e.to_string())? {
        let name = device.name().unwrap_or_default();
        let has_input = device
            .supported_input_configs()
            .map(|mut c| c.next().is_some())
            .unwrap_or(false);
        if !has_input {
            continue;
        }
        let is_default = default_input.as_ref().map(|d| d == &name).unwrap_or(false);
        devices.push(AudioDevice {
            id: name.clone(),
            name,
            device_type: "input".to_string(),
            is_default,
        });
    }
    Ok(devices)
}

pub fn find_device(device_id: &str) -> Result<cpal::Device, String> {
    let host = cpal::default_host();
    host.devices()
        .map_err(|e| e.to_string())?
        .find(|d| d.name().map(|n| n == device_id).unwrap_or(false))
        .ok_or_else(|| format!("Device not found: {}", device_id))
}

pub fn test_device_stream<F>(device_id: &str, device_type: &str, duration_secs: u64, on_level: F) -> Result<f32, String>
where
    F: Fn(f32),
{
    // Numeric IDs (PipeWire) or alsa_ names -> pw-cat
    if device_id.chars().all(|c| c.is_ascii_digit())
        || device_id.starts_with("alsa_")
        || device_id.contains("capture")
        || device_id.contains("combined")
        || device_id.contains("meeting")
    {
        return test_stream_pwcat(device_id, duration_secs, &on_level);
    }
    test_stream_cpal(device_id, device_type, duration_secs, &on_level)
}

fn test_stream_pwcat<F>(source_name: &str, duration_secs: u64, on_level: &F) -> Result<f32, String>
where
    F: Fn(f32),
{
    use std::io::Read;
    use std::process::Stdio;

    let is_monitor = source_name.contains(".monitor");
    let mut child = if is_monitor {
        Command::new("parec")
            .args([
                &format!("--device={}", source_name),
                "--format=s16le",
                "--channels=1",
                "--rate=16000",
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
                &format!("--target={}", source_name),
                "--format=s16",
                "-",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("pw-cat falhou: {}", e))?
    };

    let mut stdout = child.stdout.take().ok_or("No stdout")?;
    let mut peak: f32 = 0.0;
    let start = std::time::Instant::now();
    let mut rms_buf: Vec<f32> = Vec::new();
    let mut read_buf = [0u8; 19200];
    let mut total_bytes: usize = 0;
    let (frame_size, chunk_samples, skip_bytes) = if is_monitor {
        (2usize, 1600usize, 3200 * 3)
    } else {
        (4usize, 4800usize, 19200 * 3)
    };

    while start.elapsed() < Duration::from_secs(duration_secs) {
        let n = stdout.read(&mut read_buf).map_err(|e| e.to_string())?;
        if n == 0 { break; }
        total_bytes += n;
        if total_bytes <= skip_bytes { continue; }

        for frame in read_buf[..n].chunks_exact(frame_size) {
            let sample = i16::from_le_bytes([frame[0], frame[1]]) as f32 / 32768.0;
            rms_buf.push(sample);
        }

        if rms_buf.len() >= chunk_samples {
            let sum: f32 = rms_buf.iter().map(|s| s * s).sum();
            let rms = (sum / rms_buf.len() as f32).sqrt();
            peak = peak.max(rms);
            on_level(rms);
            rms_buf.clear();
        }
    }

    let _ = child.kill();
    let _ = child.wait();
    Ok(peak)
}

fn test_stream_cpal<F>(device_id: &str, device_type: &str, duration_secs: u64, on_level: &F) -> Result<f32, String>
where
    F: Fn(f32),
{
    let device = find_device(device_id)?;
    let config = cpal::StreamConfig {
        channels: 1,
        sample_rate: cpal::SampleRate(16000),
        buffer_size: cpal::BufferSize::Default,
    };

    let samples: Arc<Mutex<Vec<f32>>> = Arc::new(Mutex::new(Vec::new()));
    let sc = samples.clone();

    let stream = device
        .build_input_stream(
            &config,
            move |data: &[f32], _: &cpal::InputCallbackInfo| {
                if let Ok(mut buf) = sc.lock() {
                    buf.extend_from_slice(data);
                }
            },
            |err| log::error!("Audio stream error: {}", err),
            None,
        )
        .map_err(|e| format!("Erro ao abrir '{}' ({}): {}", device_id, device_type, e))?;

    stream.play().map_err(|e| e.to_string())?;

    let start = std::time::Instant::now();
    let mut peak: f32 = 0.0;

    while start.elapsed() < Duration::from_secs(duration_secs) {
        std::thread::sleep(Duration::from_millis(100));
        if let Ok(mut buf) = samples.lock() {
            if !buf.is_empty() {
                let sum: f32 = buf.iter().map(|s| s * s).sum();
                let rms = (sum / buf.len() as f32).sqrt();
                peak = peak.max(rms);
                on_level(rms);
                buf.clear();
            }
        }
    }

    drop(stream);
    Ok(peak)
}
