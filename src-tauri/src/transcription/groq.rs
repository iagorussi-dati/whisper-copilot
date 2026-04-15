use reqwest::Client;
use serde::{Deserialize, Serialize};
use std::fmt;
use std::sync::Mutex;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Deserialize)]
pub struct GroqSegment {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

#[derive(Deserialize)]
struct VerboseResponse {
    #[serde(default)]
    segments: Vec<GroqSegment>,
}

#[derive(Debug, Serialize)]
pub enum GroqError {
    InvalidApiKey,
    RateLimited { retry_after: Duration },
    ServerError(String),
    NetworkError(String),
}

impl fmt::Display for GroqError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidApiKey => write!(f, "API key do Groq inválida"),
            Self::RateLimited { retry_after } => {
                write!(f, "Rate limit atingido. Aguarde {}s", retry_after.as_secs())
            }
            Self::ServerError(msg) => write!(f, "Erro do servidor Groq: {msg}"),
            Self::NetworkError(msg) => write!(f, "Erro de rede: {msg}"),
        }
    }
}

impl std::error::Error for GroqError {}

const BASE_URL: &str = "https://api.groq.com/openai/v1";

struct RateLimitState {
    wait_until: Option<Instant>,
}

pub struct GroqClient {
    api_key: String,
    model: String,
    language: String,
    http_client: Client,
    rate_limit: Mutex<RateLimitState>,
}

impl GroqClient {
    pub fn new(api_key: String, model: Option<String>, language: Option<String>) -> Self {
        Self {
            api_key,
            model: model.unwrap_or_else(|| "whisper-large-v3-turbo".into()),
            language: language.unwrap_or_else(|| "pt".into()),
            http_client: Client::new(),
            rate_limit: Mutex::new(RateLimitState { wait_until: None }),
        }
    }

    pub async fn transcribe(&self, wav_bytes: Vec<u8>) -> Result<String, GroqError> {
        self.wait_for_rate_limit().await;

        let start = Instant::now();

        let part = reqwest::multipart::Part::bytes(wav_bytes)
            .file_name("audio.wav")
            .mime_str("audio/wav")
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;

        let form = reqwest::multipart::Form::new()
            .part("file", part)
            .text("model", self.model.clone())
            .text("language", self.language.clone())
            .text("response_format", "text");

        let response = self
            .http_client
            .post(format!("{}/audio/transcriptions", BASE_URL))
            .header("Authorization", format!("Bearer {}", self.api_key))
            .multipart(form)
            .send()
            .await
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;

        self.update_rate_limit(&response);

        let elapsed = start.elapsed();
        log::info!("Groq transcribe: {}ms, status={}", elapsed.as_millis(), response.status());

        self.handle_response(response).await
    }

    pub async fn transcribe_verbose(&self, wav_bytes: Vec<u8>) -> Result<Vec<GroqSegment>, GroqError> {
        self.wait_for_rate_limit().await;

        let part = reqwest::multipart::Part::bytes(wav_bytes)
            .file_name("audio.wav")
            .mime_str("audio/wav")
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;

        let form = reqwest::multipart::Form::new()
            .part("file", part)
            .text("model", self.model.clone())
            .text("language", self.language.clone())
            .text("response_format", "verbose_json")
            .text("timestamp_granularities[]", "segment");

        let response = self
            .http_client
            .post(format!("{}/audio/transcriptions", BASE_URL))
            .header("Authorization", format!("Bearer {}", self.api_key))
            .multipart(form)
            .send()
            .await
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;

        self.update_rate_limit(&response);

        if !response.status().is_success() {
            return Err(GroqError::ServerError(format!("HTTP {}", response.status())));
        }

        let verbose: VerboseResponse = response.json().await
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;
        Ok(verbose.segments)
    }

    pub async fn validate(api_key: &str) -> Result<bool, GroqError> {
        let resp = Client::new()
            .get(format!("{}/models", BASE_URL))
            .header("Authorization", format!("Bearer {}", api_key))
            .send()
            .await
            .map_err(|e| GroqError::NetworkError(e.to_string()))?;

        Ok(resp.status().is_success())
    }

    async fn wait_for_rate_limit(&self) {
        let wait = {
            let state = self.rate_limit.lock().unwrap();
            state.wait_until.and_then(|until| {
                let now = Instant::now();
                if until > now {
                    Some(until - now)
                } else {
                    None
                }
            })
        };

        if let Some(dur) = wait {
            log::warn!("Groq rate limit: waiting {}ms", dur.as_millis());
            tokio::time::sleep(dur).await;
        }
    }

    fn update_rate_limit(&self, response: &reqwest::Response) {
        let remaining = response
            .headers()
            .get("x-ratelimit-remaining-requests")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse::<u32>().ok());

        let reset = response
            .headers()
            .get("x-ratelimit-reset-requests")
            .and_then(|v| v.to_str().ok())
            .and_then(parse_duration_str);

        if let Ok(mut state) = self.rate_limit.lock() {
            if remaining == Some(0) {
                let wait_secs = reset.unwrap_or(3.0);
                state.wait_until = Some(Instant::now() + Duration::from_secs_f64(wait_secs));
                log::warn!("Groq rate limit exhausted, will wait {:.1}s", wait_secs);
            } else {
                state.wait_until = None;
            }
        }
    }

    async fn handle_response(&self, response: reqwest::Response) -> Result<String, GroqError> {
        let status = response.status();

        if status.is_success() {
            return response
                .text()
                .await
                .map_err(|e| GroqError::NetworkError(e.to_string()));
        }

        match status.as_u16() {
            401 => Err(GroqError::InvalidApiKey),
            429 => {
                let retry_secs = response
                    .headers()
                    .get("x-ratelimit-reset-requests")
                    .and_then(|v| v.to_str().ok())
                    .and_then(parse_duration_str)
                    .unwrap_or(3.0);

                if let Ok(mut state) = self.rate_limit.lock() {
                    state.wait_until =
                        Some(Instant::now() + Duration::from_secs_f64(retry_secs));
                }

                Err(GroqError::RateLimited {
                    retry_after: Duration::from_secs_f64(retry_secs),
                })
            }
            500..=599 => {
                let body = response.text().await.unwrap_or_default();
                Err(GroqError::ServerError(body))
            }
            _ => {
                let body = response.text().await.unwrap_or_default();
                Err(GroqError::ServerError(format!("HTTP {}: {}", status, body)))
            }
        }
    }
}

fn parse_duration_str(s: &str) -> Option<f64> {
    let s = s.trim();
    if let Some(rest) = s.strip_suffix('s') {
        if let Some(idx) = rest.find('m') {
            let mins: f64 = rest[..idx].parse().ok()?;
            let secs: f64 = rest[idx + 1..].parse().unwrap_or(0.0);
            return Some(mins * 60.0 + secs);
        }
        return rest.parse::<f64>().ok();
    }
    s.parse::<f64>().ok()
}
