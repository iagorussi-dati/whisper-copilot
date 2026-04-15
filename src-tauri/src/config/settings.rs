use serde::{Deserialize, Serialize};
use std::env;
use std::fs;
use tauri::{AppHandle, Manager};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Participant {
    pub name: String,
    #[serde(default)]
    pub role: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppConfig {
    #[serde(default = "default_transcription_provider")]
    pub transcription_provider: String,
    #[serde(default = "default_diarization_provider")]
    pub diarization_provider: String,
    #[serde(default = "default_groq_api_key")]
    pub groq_api_key: String,
    #[serde(default = "default_deepgram_api_key")]
    pub deepgram_api_key: String,
    #[serde(default = "default_assemblyai_api_key")]
    pub assemblyai_api_key: String,
    #[serde(default = "default_aws_profile")]
    pub aws_profile: String,
    #[serde(default = "default_aws_region")]
    pub aws_region: String,
    #[serde(default = "default_bedrock_model_id", alias = "claudeModel")]
    pub bedrock_model_id: String,
    #[serde(default = "default_whisper_model")]
    pub whisper_model: String,
    #[serde(default = "default_language")]
    pub language: String,
    #[serde(default = "default_chunk_seconds")]
    pub chunk_seconds: u8,
    #[serde(default = "default_diarization_threshold")]
    pub diarization_threshold: f32,
    pub mic_device_id: Option<String>,
    pub monitor_device_id: Option<String>,
    #[serde(default)]
    pub my_name: String,
    #[serde(default)]
    pub participants: Vec<Participant>,
}

fn env_or(key: &str, fallback: &str) -> String {
    env::var(key).unwrap_or_else(|_| fallback.to_string())
}

fn default_transcription_provider() -> String { "groq".to_string() }
fn default_diarization_provider() -> String { "local".to_string() }
fn default_aws_profile() -> String { env_or("AWS_PROFILE", "poc_iago") }
fn default_aws_region() -> String { env_or("AWS_REGION", "us-east-1") }
fn default_bedrock_model_id() -> String { env_or("BEDROCK_MODEL_ID", "us.anthropic.claude-sonnet-4-20250514-v1:0") }
fn default_groq_api_key() -> String { env::var("GROQ_API_KEY").unwrap_or_default() }
fn default_deepgram_api_key() -> String { env::var("DEEPGRAM_API_KEY").unwrap_or_default() }
fn default_assemblyai_api_key() -> String { env::var("ASSEMBLYAI_API_KEY").unwrap_or_default() }
fn default_whisper_model() -> String { env_or("GROQ_WHISPER_MODEL", "whisper-large-v3-turbo") }
fn default_language() -> String { "pt".to_string() }
fn default_chunk_seconds() -> u8 { 3 }
fn default_diarization_threshold() -> f32 { 0.5 }

impl Default for AppConfig {
    fn default() -> Self {
        Self {
            transcription_provider: default_transcription_provider(),
            diarization_provider: default_diarization_provider(),
            groq_api_key: default_groq_api_key(),
            deepgram_api_key: default_deepgram_api_key(),
            assemblyai_api_key: default_assemblyai_api_key(),
            aws_profile: default_aws_profile(),
            aws_region: default_aws_region(),
            bedrock_model_id: default_bedrock_model_id(),
            whisper_model: default_whisper_model(),
            language: default_language(),
            chunk_seconds: default_chunk_seconds(),
            diarization_threshold: default_diarization_threshold(),
            mic_device_id: None,
            monitor_device_id: None,
            my_name: String::new(),
            participants: Vec::new(),
        }
    }
}

fn config_path(app: &AppHandle) -> Result<std::path::PathBuf, String> {
    let dir = app.path().app_config_dir().map_err(|e| e.to_string())?;
    Ok(dir.join("settings.json"))
}

pub fn load_config(app: &AppHandle) -> Result<Option<AppConfig>, String> {
    let path = config_path(app)?;
    if !path.exists() { return Ok(None); }
    let data = fs::read_to_string(&path).map_err(|e| e.to_string())?;
    let config: AppConfig = serde_json::from_str(&data).map_err(|e| e.to_string())?;
    Ok(Some(config))
}

pub fn save_config(app: &AppHandle, config: &AppConfig) -> Result<(), String> {
    let path = config_path(app)?;
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let data = serde_json::to_string_pretty(config).map_err(|e| e.to_string())?;
    fs::write(&path, data).map_err(|e| e.to_string())?;
    Ok(())
}
