use reqwest::Client;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{AppHandle, Emitter};

const COPILOT_SYSTEM_PROMPT: &str = r#"Você é um copiloto de reuniões em tempo real.
"EU" é o usuário. Outros participantes são identificados por voz.

Você recebe transcrições incrementais da reunião.
Responda APENAS quando tiver algo útil para sugerir ao usuário.
Se não tiver nada relevante, responda exatamente: {}

Quando responder, use este JSON:
{"roles": {"Voz 1": "papel"}, "suggestions": ["sugestão"]}

REGRAS:
- Seja direto e objetivo
- Não repita sugestões anteriores
- Só sugira quando for realmente útil
- Baseie-se apenas no contexto recebido"#;

const SUMMARY_SYSTEM_PROMPT: &str = r#"Gere um resumo da reunião em Markdown com:
## Participantes
## Pontos discutidos
## Decisões tomadas
## Próximos passos
## Sugestões do copiloto que foram relevantes"#;

const SPEAKER_ID_SYSTEM: &str = r#"Você é um especialista em identificar participantes de reuniões a partir de transcrições.

Regras:
- Quando alguém cumprimenta dizendo um nome ("Oi Maria", "Olá João"), quem FALA está chamando a outra pessoa. Quem fala NÃO é a pessoa nomeada.
- Quem organiza/conduz a reunião geralmente fala primeiro e apresenta a pauta.
- Quem apresenta conteúdo técnico detalhado geralmente é o especialista/consultor.
- Quem faz perguntas ou confirma ("tá bom", "beleza", "sim") geralmente é o cliente/ouvinte.
- Se duas Vozes parecem ser a mesma pessoa, mapeie ambas pro mesmo nome.
- Responda APENAS com JSON válido, sem markdown, sem explicação."#;

#[derive(Deserialize)]
struct ProxyResponse {
    text: Option<String>,
    error: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct SuggestionResponse {
    #[serde(default)]
    pub roles: std::collections::HashMap<String, String>,
    #[serde(default)]
    pub suggestions: Vec<String>,
}

pub struct BedrockClient {
    http: Client,
    proxy_url: String,
    proxy_key: String,
    calling: Arc<AtomicBool>,
}

impl Clone for BedrockClient {
    fn clone(&self) -> Self {
        Self {
            http: self.http.clone(),
            proxy_url: self.proxy_url.clone(),
            proxy_key: self.proxy_key.clone(),
            calling: Arc::new(AtomicBool::new(false)),
        }
    }
}

impl BedrockClient {
    pub async fn new(_profile: &str, _region: &str, _model_id: &str) -> Result<Self, String> {
        let proxy_url = std::env::var("BEDROCK_PROXY_URL")
            .unwrap_or_else(|_| "https://i1pktfzmo0.execute-api.us-east-1.amazonaws.com/chat".into());
        let proxy_key = std::env::var("BEDROCK_PROXY_KEY")
            .unwrap_or_else(|_| "whisper-copilot-2026".into());

        Ok(Self {
            http: Client::new(),
            proxy_url,
            proxy_key,
            calling: Arc::new(AtomicBool::new(false)),
        })
    }

    async fn call(&self, system: &str, user_msg: &str, max_tokens: u32, temperature: f32) -> Result<String, String> {
        let body = serde_json::json!({
            "messages": [{"role": "user", "content": user_msg}],
            "system": system,
            "maxTokens": max_tokens,
            "temperature": temperature,
        });

        let resp: ProxyResponse = self.http
            .post(&self.proxy_url)
            .header("Authorization", format!("Bearer {}", self.proxy_key))
            .json(&body)
            .send().await.map_err(|e| e.to_string())?
            .json().await.map_err(|e| e.to_string())?;

        if let Some(err) = resp.error {
            return Err(err);
        }
        resp.text.ok_or_else(|| "Empty response".into())
    }

    pub async fn suggest(
        &self,
        context: &str,
        app: &AppHandle,
    ) -> Result<Option<SuggestionResponse>, String> {
        if context.is_empty() { return Ok(None); }
        if self.calling.swap(true, Ordering::SeqCst) {
            log::info!("[LLM] Já tem chamada em andamento, ignorando");
            return Ok(None);
        }

        let result = self.call(COPILOT_SYSTEM_PROMPT, context, 1024, 0.3).await;
        self.calling.store(false, Ordering::SeqCst);

        let text = result?;
        log::info!("[LLM] Resposta: {} chars", text.len());

        let clean = text.trim()
            .trim_start_matches("```json").trim_start_matches("```")
            .trim_end_matches("```").trim();

        match serde_json::from_str::<SuggestionResponse>(clean) {
            Ok(r) => {
                if !r.suggestions.is_empty() {
                    let _ = app.emit("suggestions", &r);
                }
                Ok(Some(r))
            }
            Err(_) => Ok(None),
        }
    }

    pub async fn identify_speakers(
        &self,
        prompt: &str,
        _app: &AppHandle,
    ) -> Result<Option<String>, String> {
        let text = self.call(SPEAKER_ID_SYSTEM, prompt, 256, 0.1).await?;

        let json_str = text.trim()
            .trim_start_matches("```json").trim_start_matches("```")
            .trim_end_matches("```").trim();

        if json_str.is_empty() { return Ok(None); }
        Ok(Some(json_str.to_string()))
    }

    pub async fn generate_summary(
        &self,
        full_transcript: &str,
        suggestions: &[String],
    ) -> Result<String, String> {
        let suggestions_text = if suggestions.is_empty() {
            "Nenhuma sugestão.".to_string()
        } else {
            suggestions.iter().enumerate()
                .map(|(i, s)| format!("{}. {}", i + 1, s))
                .collect::<Vec<_>>().join("\n")
        };

        let user_msg = format!(
            "## Transcrição:\n{}\n\n## Sugestões:\n{}",
            full_transcript, suggestions_text
        );

        self.call(SUMMARY_SYSTEM_PROMPT, &user_msg, 4096, 0.3).await
    }

    pub async fn validate(profile: &str, _region: &str) -> Result<String, String> {
        // No Windows version, just test the proxy
        let proxy_url = std::env::var("BEDROCK_PROXY_URL")
            .unwrap_or_else(|_| "https://i1pktfzmo0.execute-api.us-east-1.amazonaws.com/chat".into());
        let proxy_key = std::env::var("BEDROCK_PROXY_KEY")
            .unwrap_or_else(|_| "whisper-copilot-2026".into());

        let client = Client::new();
        let body = serde_json::json!({
            "messages": [{"role": "user", "content": "Responda apenas: OK"}],
            "maxTokens": 10,
        });

        let resp: ProxyResponse = client
            .post(&proxy_url)
            .header("Authorization", format!("Bearer {}", proxy_key))
            .json(&body)
            .send().await.map_err(|e| format!("Proxy error: {e}"))?
            .json().await.map_err(|e| e.to_string())?;

        if let Some(err) = resp.error {
            return Err(err);
        }
        Ok(format!("Proxy OK ({})", profile))
    }
}
