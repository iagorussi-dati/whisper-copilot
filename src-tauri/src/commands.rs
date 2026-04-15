use crate::audio::capture::AudioCapture;
use crate::audio::devices;
use crate::config::settings::{self, AppConfig};
use crate::diarization::{DiarizationEngine, VoiceBank};
use crate::llm::bedrock::BedrockClient;
use crate::transcription::groq::{GroqClient, GroqError};
use serde::Serialize;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, State};

#[derive(Serialize, Clone)]
struct TranscriptEntry {
    speaker: String,
    text: String,
    timestamp: u64,
}

#[derive(Serialize)]
pub struct MeetingResult {
    transcript: Vec<TranscriptEntry>,
    suggestions: Vec<String>,
    summary: String,
}

use std::sync::atomic::Ordering as AtomicOrdering;

pub struct AppState {
    mic_capture: Option<AudioCapture>,
    monitor_capture: Option<AudioCapture>,
    transcript: Arc<Mutex<Vec<TranscriptEntry>>>,
    suggestions: Arc<Mutex<Vec<String>>>,
    bedrock: Option<Arc<BedrockClient>>,
    start_time: Option<Instant>,
    monitor_flags: HashMap<String, Arc<std::sync::atomic::AtomicBool>>,
    diarization: Option<Arc<Mutex<DiarizationEngine>>>,
    voice_bank: Arc<Mutex<VoiceBank>>,
    participants_context: String,
}

impl Default for AppState {
    fn default() -> Self {
        Self {
            mic_capture: None,
            monitor_capture: None,
            transcript: Arc::new(Mutex::new(Vec::new())),
            suggestions: Arc::new(Mutex::new(Vec::new())),
            bedrock: None,
            start_time: None,
            monitor_flags: HashMap::new(),
            diarization: None,
            voice_bank: Arc::new(Mutex::new(VoiceBank::new(0.20))),
            participants_context: String::new(),
        }
    }
}

const MAX_CONTEXT_LINES: usize = 50;

#[tauri::command]
pub fn list_audio_devices() -> Result<Vec<devices::AudioDevice>, String> {
    devices::list_audio_devices()
}

#[tauri::command]
pub async fn test_device(app: AppHandle, device_id: String, device_type: String) -> Result<f32, String> {
    let (tx, mut rx) = tokio::sync::mpsc::channel::<f32>(100);
    let app_c = app.clone();
    let did = device_id.clone();

    tokio::task::spawn_blocking(move || {
        devices::test_device_stream(&did, &device_type, 3, |level| {
            let _ = tx.blocking_send(level);
        })
    });

    let mut sum: f32 = 0.0;
    let mut count: u32 = 0;
    while let Some(level) = rx.recv().await {
        sum += level;
        count += 1;
        let _ = app_c.emit("test_level", serde_json::json!({
            "deviceId": device_id,
            "level": level,
        }));
    }
    let avg = if count > 0 { sum / count as f32 } else { 0.0 };
    Ok(avg)
}

#[tauri::command]
pub fn start_monitor(
    app: AppHandle,
    state: State<'_, Mutex<AppState>>,
    device_id: String,
    device_type: String,
) -> Result<(), String> {
    // Stop only the previous monitor for this same slot (if any)
    if let Ok(mut s) = state.lock() {
        if let Some(old) = s.monitor_flags.remove(&device_id) {
            old.store(true, AtomicOrdering::Relaxed);
        }
    }

    let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_c = stop.clone();

    if let Ok(mut s) = state.lock() {
        s.monitor_flags.insert(device_id.clone(), stop.clone());
    }

    std::thread::spawn(move || {
        let did = device_id.clone();
        let is_pw = did.chars().all(|c| c.is_ascii_digit())
            || did.starts_with("alsa_")
            || did.contains("capture")
            || did.contains("combined")
            || did.contains("meeting");

        if is_pw {
            monitor_pwcat(&did, &app, &stop_c);
        } else {
            monitor_cpal(&did, &device_type, &app, &stop_c);
        }
    });

    Ok(())
}

fn monitor_pwcat(
    source: &str,
    app: &AppHandle,
    stop: &Arc<std::sync::atomic::AtomicBool>,
) {
    use std::io::Read;
    use std::process::Stdio;

    let is_monitor = source.contains(".monitor");

    // Retry loop — restart if process dies
    while !stop.load(AtomicOrdering::Relaxed) {
        let Ok(mut child) = (if is_monitor {
            std::process::Command::new("parec")
                .args([
                    &format!("--device={}", source),
                    "--format=s16le",
                    "--channels=1",
                    "--rate=16000",
                    "--latency-msec=1",
                ])
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()
        } else {
            std::process::Command::new("pw-cat")
                .args([
                    "--record",
                    &format!("--target={}", source),
                    "--format=s16",
                    "-",
                ])
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()
        }) else {
            std::thread::sleep(Duration::from_secs(1));
            continue;
        };

        let Some(mut stdout) = child.stdout.take() else {
            let _ = child.kill();
            let _ = child.wait();
            std::thread::sleep(Duration::from_secs(1));
            continue;
        };

        let (frame_size, chunk_samples) = if is_monitor {
            (2usize, 480usize)   // mono s16 16kHz: 480 = 30ms
        } else {
            (4usize, 1440usize)  // stereo s16 48kHz: 1440 = 30ms
        };
        let mut read_buf = [0u8; 19200];
        let mut rms_buf: Vec<f32> = Vec::new();
        let mut skipped = false;
        let mut skip_remaining: usize = if is_monitor { 3200 * 3 } else { 19200 * 3 };

        while !stop.load(AtomicOrdering::Relaxed) {
            let Ok(n) = stdout.read(&mut read_buf) else { break };
            if n == 0 { break; }

            if !skipped {
                if n <= skip_remaining {
                    skip_remaining -= n;
                    continue;
                }
                skipped = true;
            }

            for frame in read_buf[..n].chunks_exact(frame_size) {
                rms_buf.push(i16::from_le_bytes([frame[0], frame[1]]) as f32 / 32768.0);
            }

            if rms_buf.len() >= chunk_samples {
                let sum: f32 = rms_buf.iter().map(|s| s * s).sum();
                let rms = (sum / rms_buf.len() as f32).sqrt();
                let _ = app.emit("audio_level", serde_json::json!({
                    "deviceId": source,
                    "level": rms,
                }));
                rms_buf.clear();
            }
        }

        let _ = child.kill();
        let _ = child.wait();

        // If stopped, don't retry
        if stop.load(AtomicOrdering::Relaxed) { break; }
        // Brief pause before retry
        std::thread::sleep(Duration::from_millis(500));
    }
}

fn monitor_cpal(
    device_id: &str,
    _device_type: &str,
    app: &AppHandle,
    stop: &Arc<std::sync::atomic::AtomicBool>,
) {
    let Ok(device) = devices::find_device(device_id) else { return };
    let config = cpal::StreamConfig {
        channels: 1,
        sample_rate: cpal::SampleRate(16000),
        buffer_size: cpal::BufferSize::Default,
    };

    let samples: Arc<Mutex<Vec<f32>>> = Arc::new(Mutex::new(Vec::new()));
    let sc = samples.clone();

    use cpal::traits::{DeviceTrait, StreamTrait};
    let Ok(stream) = device.build_input_stream(
        &config,
        move |data: &[f32], _: &cpal::InputCallbackInfo| {
            if let Ok(mut buf) = sc.lock() {
                buf.extend_from_slice(data);
            }
        },
        |err| log::error!("Monitor stream error: {}", err),
        None,
    ) else {
        return;
    };

    let _ = stream.play();
    let app_c = app.clone();
    let did = device_id.to_string();

    while !stop.load(AtomicOrdering::Relaxed) {
        std::thread::sleep(Duration::from_millis(100));
        if let Ok(mut buf) = samples.lock() {
            if !buf.is_empty() {
                let sum: f32 = buf.iter().map(|s| s * s).sum();
                let rms = (sum / buf.len() as f32).sqrt();
                let _ = app_c.emit("audio_level", serde_json::json!({
                    "deviceId": did,
                    "level": rms,
                }));
                buf.clear();
            }
        }
    }

    drop(stream);
}

#[tauri::command]
pub fn stop_monitor(
    state: State<'_, Mutex<AppState>>,
    device_id: String,
) -> Result<(), String> {
    if let Ok(mut s) = state.lock() {
        if let Some(flag) = s.monitor_flags.remove(&device_id) {
            flag.store(true, AtomicOrdering::Relaxed);
        }
    }
    Ok(())
}

#[tauri::command]
pub async fn validate_groq(api_key: String) -> Result<bool, String> {
    GroqClient::validate(&api_key).await.map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn validate_aws(profile: String, region: String) -> Result<String, String> {
    BedrockClient::validate(&profile, &region).await
}

#[tauri::command]
pub fn save_config(app: AppHandle, config: AppConfig) -> Result<(), String> {
    settings::save_config(&app, &config)
}

#[tauri::command]
pub fn load_config(app: AppHandle) -> Result<Option<AppConfig>, String> {
    settings::load_config(&app)
}

#[tauri::command]
pub async fn start_meeting(
    app: AppHandle,
    state: State<'_, Mutex<AppState>>,
    config: AppConfig,
) -> Result<(), String> {
    let bedrock = Arc::new(
        BedrockClient::new(&config.aws_profile, &config.aws_region, &config.bedrock_model_id)
            .await?,
    );

    let transcript_store: Arc<Mutex<Vec<TranscriptEntry>>> = Arc::new(Mutex::new(Vec::new()));
    let suggestions_store: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let chunk_dur = Duration::from_secs(config.chunk_seconds as u64);
    let rt = tokio::runtime::Handle::current();

    start_groq_meeting(
        &app, &state, &config, bedrock, transcript_store, suggestions_store, chunk_dur, rt,
    )?;

    Ok(())
}

fn start_groq_meeting(
    app: &AppHandle,
    state: &State<'_, Mutex<AppState>>,
    config: &AppConfig,
    bedrock: Arc<BedrockClient>,
    transcript_store: Arc<Mutex<Vec<TranscriptEntry>>>,
    suggestions_store: Arc<Mutex<Vec<String>>>,
    chunk_dur: Duration,
    rt: tokio::runtime::Handle,
) -> Result<(), String> {
    let groq = Arc::new(GroqClient::new(
        config.groq_api_key.clone(),
        Some(config.whisper_model.clone()),
        Some(config.language.clone()),
    ));

    // Build participants context
    let mut ctx_parts = Vec::new();
    if !config.my_name.is_empty() {
        ctx_parts.push(format!("- EU (microfone): {}", config.my_name));
    }
    for p in &config.participants {
        let desc = if p.role.is_empty() { p.name.clone() } else { format!("{} - {}", p.name, p.role) };
        ctx_parts.push(format!("- {}", desc));
    }
    let participants_context = if ctx_parts.is_empty() { String::new() } else {
        format!("Participantes da reunião:\n{}", ctx_parts.join("\n"))
    };

    // Init embedding engine (lightweight, no segmentation model)
    let models_dir = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("models");
    let diarization = if config.diarization_provider != "none" {
        match DiarizationEngine::new(&models_dir) {
            Ok(engine) => {
                log::info!("[Diarization] Embedding engine OK");
                Some(Arc::new(Mutex::new(engine)))
            }
            Err(e) => { log::error!("[Diarization] Falha: {e}"); None }
        }
    } else { None };

    let voice_bank = Arc::new(Mutex::new(VoiceBank::new(0.20)));

    // Mic — always "EU"
    let my_label = if config.my_name.is_empty() { "EU".to_string() } else { config.my_name.clone() };
    let mic_capture = config.mic_device_id.as_ref().map(|mic_id| {
        let capture = AudioCapture::new(mic_id.clone(), "mic".into(), chunk_dur);
        let groq_c = groq.clone();
        let bedrock_c = bedrock.clone();
        let app_c = app.clone();
        let ts = transcript_store.clone();
        let ss = suggestions_store.clone();
        let rt = rt.clone();
        let label = my_label.clone();

        capture.start(app.clone(), move |wav_bytes, _source| {
            let groq_c = groq_c.clone();
            let bedrock_c = bedrock_c.clone();
            let app_c = app_c.clone();
            let ts = ts.clone();
            let ss = ss.clone();
            let label = label.clone();
            rt.spawn(async move {
                process_groq_chunk(wav_bytes, &label, &groq_c, &bedrock_c, &app_c, &ts, &ss).await;
            });
        });
        capture
    });

    // Monitor — Groq verbose + embedding voice matching
    let monitor_capture = config.monitor_device_id.as_ref().map(|mon_id| {
        let capture = AudioCapture::new(mon_id.clone(), "monitor".into(), chunk_dur);
        let groq_c = groq.clone();
        let bedrock_c = bedrock.clone();
        let app_c = app.clone();
        let ts = transcript_store.clone();
        let ss = suggestions_store.clone();
        let rt = rt.clone();
        let diar = diarization.clone();
        let vb = voice_bank.clone();
        let pctx = participants_context.clone();

        capture.start(app.clone(), move |wav_bytes, _source| {
            let groq_c = groq_c.clone();
            let bedrock_c = bedrock_c.clone();
            let app_c = app_c.clone();
            let ts = ts.clone();
            let ss = ss.clone();
            let diar = diar.clone();
            let vb = vb.clone();
            let pctx = pctx.clone();

            rt.spawn(async move {
                process_monitor_chunk(
                    wav_bytes, &groq_c, bedrock_c, &app_c, &ts, &ss,
                    diar.as_ref(), &vb, &pctx,
                ).await;
            });
        });
        capture
    });

    {
        let mut s = state.lock().map_err(|e| e.to_string())?;
        s.mic_capture = mic_capture;
        s.monitor_capture = monitor_capture;
        s.bedrock = Some(bedrock);
        s.transcript = transcript_store;
        s.suggestions = suggestions_store;
        s.start_time = Some(Instant::now());
        s.diarization = diarization;
        s.voice_bank = voice_bank;
        s.participants_context = participants_context;
    }

    Ok(())
}

async fn process_monitor_chunk(
    wav_bytes: Vec<u8>,
    groq: &GroqClient,
    bedrock: Arc<BedrockClient>,
    app: &AppHandle,
    transcript: &Arc<Mutex<Vec<TranscriptEntry>>>,
    suggestions: &Arc<Mutex<Vec<String>>>,
    diar: Option<&Arc<Mutex<DiarizationEngine>>>,
    voice_bank: &Arc<Mutex<VoiceBank>>,
    participants_context: &str,
) {
    // Step 1: Groq verbose transcription (~1-2s)
    log::info!("[Monitor] Enviando chunk pro Groq verbose ({} bytes)", wav_bytes.len());
    let groq_segments = match groq.transcribe_verbose(wav_bytes.clone()).await {
        Ok(segs) => {
            log::info!("[Monitor] Groq retornou {} segmentos", segs.len());
            segs
        }
        Err(e) => {
            log::error!("[Monitor] Groq verbose error: {e}");
            return;
        }
    };
    if groq_segments.is_empty() {
        log::info!("[Monitor] Groq retornou 0 segmentos, pulando");
        return;
    }

    // Step 2: Extract embedding per segment, match to voice bank
    let has_diar = diar.is_some();
    let mut voice_labels: Vec<Option<String>> = Vec::new();

    if let Some(diar) = diar {
        let pcm = wav_to_pcm(&wav_bytes).unwrap_or_default();

        if !pcm.is_empty() {
            let diar_c = diar.clone();
            let vb = voice_bank.clone();
            let segs: Vec<(f64, f64)> = groq_segments.iter()
                .map(|s| (s.start, s.end))
                .collect();

            let (tx, rx) = tokio::sync::oneshot::channel();
            let _ = std::thread::Builder::new()
                .stack_size(8 * 1024 * 1024)
                .spawn(move || {
                    let engine = match diar_c.lock() { Ok(e) => e, Err(_) => { let _ = tx.send(Vec::new()); return; } };
                    let mut labels = Vec::new();
                    for (start, end) in &segs {
                        let dur = end - start;
                        let s = (*start * 16000.0) as usize;
                        let e = ((*end * 16000.0) as usize).min(pcm.len());
                        // Need at least 0.25s of audio for embedding
                        if e <= s || e - s < 4000 || dur < 0.3 {
                            labels.push(None);
                            continue;
                        }
                        match engine.extract_embedding(&pcm[s..e]) {
                            Some(emb) => {
                                let m = vb.lock().ok().map(|mut bank| bank.match_or_create(&emb));
                                if let Some(m) = &m {
                                    if m.is_new { log::info!("[Voice] {} NOVA ({:.1}s)", m.voice_label, dur); }
                                    else { log::info!("[Voice] {} sim={:.3} ({:.1}s)", m.voice_label, m.similarity, dur); }
                                }
                                // Only update bank with long segments (better quality embeddings)
                                if dur >= 1.5 {
                                    if let Some(ref m) = m {
                                        if !m.is_new {
                                            if let Ok(mut bank) = vb.lock() { bank.update_embedding(&m.voice_label, &emb); }
                                        }
                                    }
                                }
                                labels.push(m.map(|m| m.voice_label));
                            }
                            None => labels.push(None),
                        }
                    }
                    log::info!("[Monitor] {} embeddings processados", labels.iter().filter(|l| l.is_some()).count());
                    let _ = tx.send(labels);
                });
            voice_labels = rx.await.unwrap_or_default();
        }
    }

    // Step 3: Build and emit transcript entries
    let mut entries: Vec<(String, String)> = Vec::new();

    for (i, seg) in groq_segments.iter().enumerate() {
        let text = seg.text.trim();
        if text.is_empty() { continue; }

        let speaker = if has_diar {
            let raw = voice_labels.get(i).and_then(|l| l.clone()).unwrap_or_else(|| "OUTROS".to_string());
            voice_bank.lock().ok().map(|vb| vb.display_name(&raw)).unwrap_or(raw)
        } else {
            "OUTROS".to_string()
        };

        entries.push((speaker, text.to_string()));
    }

    // Merge consecutive same-speaker
    let mut merged: Vec<(String, String)> = Vec::new();
    for (sp, text) in entries {
        if let Some(last) = merged.last_mut() {
            if last.0 == sp {
                last.1.push(' ');
                last.1.push_str(&text);
                continue;
            }
        }
        merged.push((sp, text));
    }

    for (speaker, text) in &merged {
        emit_transcript(app, transcript, speaker, text);
    }
    log::info!("[Monitor] Emitiu {} entradas de transcript", merged.len());

    // Step 4: Ask Claude to identify speakers if needed
    let has_unnamed = voice_bank.lock().ok()
        .map(|vb| vb.speakers().iter().any(|(_, name)| name.is_none()))
        .unwrap_or(false);

    if has_diar && has_unnamed && !participants_context.is_empty() {
        let voice_ctx = voice_bank.lock().ok().map(|vb| vb.build_context()).unwrap_or_default();
        let existing_map = voice_bank.lock().ok()
            .map(|vb| {
                let m: HashMap<String, String> = vb.speakers().iter()
                    .filter_map(|(k, v)| v.as_ref().map(|n| (k.clone(), n.clone())))
                    .collect();
                if m.is_empty() { String::new() } else { format!("\nMapeamento já identificado: {:?}\n", m) }
            })
            .unwrap_or_default();

        let recent: String = merged.iter().map(|(sp, txt)| format!("[{}] {}", sp, txt)).collect::<Vec<_>>().join("\n");
        let earlier = {
            let ts = match transcript.lock() { Ok(t) => t, Err(_) => return };
            let start = ts.len().saturating_sub(30);
            ts[start..].iter().map(|e| format!("[{}] {}", e.speaker, e.text)).collect::<Vec<_>>().join("\n")
        };
        let prompt = format!(
            "{participants_context}\n\n{voice_ctx}{existing_map}\
            Transcrição:\n{earlier}\n{recent}\n\n\
            Identifique cada Voz. JSON: {{\"Voz 1\": \"Nome\", \"Voz 2\": \"Nome\"}}"
        );
        log::info!("[SpeakerID] Pedindo identificação ao Claude...");
        if let Ok(Some(mapping)) = bedrock.identify_speakers(&prompt, app).await {
            log::info!("[SpeakerID] Claude respondeu: {}", mapping);
            if let Ok(parsed) = serde_json::from_str::<HashMap<String, String>>(&mapping) {
                if !parsed.is_empty() {
                    log::info!("[SpeakerID] Mapeamento: {:?}", parsed);
                    if let Ok(mut bank) = voice_bank.lock() { bank.set_name_map(parsed.clone()); }
                    let _ = app.emit("speaker_map", &parsed);
                }
            }
        }
    }

    // Step 5: Suggestions
    let context = build_context(transcript);
    if !context.is_empty() {
        match bedrock.suggest(&context, app).await {
            Ok(Some(r)) => { if let Ok(mut ss) = suggestions.lock() { ss.extend(r.suggestions); } }
            Ok(None) => {}
            Err(e) => log::error!("Bedrock suggest error: {e}"),
        }
    }
}

fn emit_transcript(app: &AppHandle, transcript: &Arc<Mutex<Vec<TranscriptEntry>>>, speaker: &str, text: &str) {
    let now = chrono::Utc::now().timestamp() as u64;
    let entry = TranscriptEntry { speaker: speaker.to_string(), text: text.to_string(), timestamp: now };
    let _ = app.emit("transcript", &entry);
    if let Ok(mut ts) = transcript.lock() { ts.push(entry); }
}

fn wav_to_pcm(wav_bytes: &[u8]) -> Option<Vec<i16>> {
    let cursor = std::io::Cursor::new(wav_bytes);
    let mut reader = hound::WavReader::new(cursor).ok()?;
    Some(reader.samples::<i16>().filter_map(|s| s.ok()).collect())
}

async fn process_groq_chunk(
    wav_bytes: Vec<u8>,
    speaker: &str,
    groq: &GroqClient,
    bedrock: &BedrockClient,
    app: &AppHandle,
    transcript: &Arc<Mutex<Vec<TranscriptEntry>>>,
    suggestions: &Arc<Mutex<Vec<String>>>,
) {
    let text = match groq.transcribe(wav_bytes).await {
        Ok(t) => t.trim().to_string(),
        Err(e) => {
            log::error!("Groq error [{}]: {}", speaker, e);
            emit_groq_error(app, &e);
            return;
        }
    };

    if text.is_empty() { return; }

    let now = chrono::Utc::now().timestamp() as u64;
    let entry = TranscriptEntry { speaker: speaker.to_string(), text: text.clone(), timestamp: now };
    let _ = app.emit("transcript", &entry);
    if let Ok(mut ts) = transcript.lock() { ts.push(entry); }

    let context = build_context(transcript);
    match bedrock.suggest(&context, app).await {
        Ok(Some(r)) => { if let Ok(mut ss) = suggestions.lock() { ss.extend(r.suggestions); } }
        Ok(None) => {}
        Err(e) => { log::error!("Bedrock error: {}", e); emit_bedrock_error(app, &e); }
    }
}

fn emit_groq_error(app: &AppHandle, err: &GroqError) {
    let payload = match err {
        GroqError::InvalidApiKey => serde_json::json!({"code": "groq_auth", "message": "API key do Groq inválida."}),
        GroqError::RateLimited { retry_after } => serde_json::json!({"code": "groq_rate_limit", "message": format!("Limite do Groq. Aguarde {}s.", retry_after.as_secs())}),
        GroqError::NetworkError(_) => serde_json::json!({"code": "network_error", "message": "Sem conexão."}),
        GroqError::ServerError(m) => serde_json::json!({"code": "groq_server", "message": m}),
    };
    let _ = app.emit("error", payload);
}

fn emit_bedrock_error(app: &AppHandle, err: &str) {
    let _ = app.emit("error", serde_json::json!({"code": "bedrock_error", "message": err}));
}

fn build_context(transcript: &Arc<Mutex<Vec<TranscriptEntry>>>) -> String {
    let ts = match transcript.lock() { Ok(t) => t, Err(_) => return String::new() };
    let start = ts.len().saturating_sub(MAX_CONTEXT_LINES);
    ts[start..].iter().map(|e| format!("[{}] {}", e.speaker, e.text)).collect::<Vec<_>>().join("\n")
}

#[tauri::command]
pub async fn stop_meeting(
    _app: AppHandle,
    state: State<'_, Mutex<AppState>>,
) -> Result<MeetingResult, String> {
    let (transcript_store, suggestions_store, bedrock) = {
        let mut s = state.lock().map_err(|e| e.to_string())?;

        if let Some(ref cap) = s.mic_capture { cap.stop(); }
        if let Some(ref cap) = s.monitor_capture { cap.stop(); }
        s.mic_capture = None;
        s.monitor_capture = None;
        s.start_time = None;
        s.diarization = None;
        if let Ok(mut vb) = s.voice_bank.lock() { *vb = VoiceBank::new(0.20); }

        (s.transcript.clone(), s.suggestions.clone(), s.bedrock.clone())
    };

    let transcript = { transcript_store.lock().map_err(|e| e.to_string())?.clone() };
    let suggestions = { suggestions_store.lock().map_err(|e| e.to_string())?.clone() };

    let full_transcript = transcript.iter()
        .map(|e| format!("[{}] {}", e.speaker, e.text))
        .collect::<Vec<_>>().join("\n");

    let summary = if let Some(bedrock) = bedrock {
        bedrock.generate_summary(&full_transcript, &suggestions).await
            .unwrap_or_else(|e| format!("Erro ao gerar resumo: {}", e))
    } else {
        "Bedrock não disponível.".to_string()
    };

    Ok(MeetingResult { transcript, suggestions, summary })
}

#[tauri::command]
pub async fn generate_summary(
    state: State<'_, Mutex<AppState>>,
    transcript: String,
    suggestions: Vec<String>,
) -> Result<String, String> {
    let bedrock = { state.lock().map_err(|e| e.to_string())?.bedrock.clone() };
    let bedrock = bedrock.ok_or("Bedrock não disponível")?;
    bedrock.generate_summary(&transcript, &suggestions).await
}
