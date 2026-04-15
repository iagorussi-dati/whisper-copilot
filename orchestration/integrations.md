# Integrações Externas

## 1. Groq Whisper API (Transcrição de Áudio)

### Endpoint
```
POST https://api.groq.com/openai/v1/audio/transcriptions
```

### Autenticação
- Header: `Authorization: Bearer <GROQ_API_KEY>`
- Variável de ambiente: `GROQ_API_KEY`

### Request
```
Content-Type: multipart/form-data

file: audio.wav (PCM 16-bit, mono, 16kHz)
model: "whisper-large-v3-turbo"
language: "pt"
response_format: "text"
```

### Response
```
Texto transcrito como string plain text
```

### Implementação em Rust
Usar `reqwest` com `multipart::Form`:
```rust
// Dependências no Cargo.toml:
// reqwest = { version = "0.12", features = ["multipart", "rustls-tls"] }

let form = reqwest::multipart::Form::new()
    .part("file", reqwest::multipart::Part::bytes(wav_bytes)
        .file_name("audio.wav")
        .mime_str("audio/wav")?)
    .text("model", "whisper-large-v3-turbo")
    .text("language", "pt")
    .text("response_format", "text");

let response = client
    .post("https://api.groq.com/openai/v1/audio/transcriptions")
    .header("Authorization", format!("Bearer {}", api_key))
    .multipart(form)
    .send()
    .await?;
```

### Rate Limits (Free Tier)
| Métrica | Limite |
|---|---|
| RPM (requests/min) | 20 |
| RPD (requests/dia) | 2.000 |
| Audio sec/hora | 7.200 |

⚠️ Com 2 fontes de áudio (mic + monitor) e chunks de 3s, são ~40 RPM necessários. O free tier (20 RPM) NÃO é suficiente pra 2 streams simultâneos. Estratégia: intercalar as fontes com offset de 1.5s entre elas, ou usar chunks de 5-6s.

### Erros Comuns
| HTTP Code | Significado | Tratamento |
|---|---|---|
| 401 | API key inválida | Mostrar erro na UI, pedir pra verificar key |
| 429 | Rate limit atingido | Ler header `x-ratelimit-reset-tokens`, aguardar e retry |
| 413 | Arquivo muito grande | Reduzir chunk size |
| 500+ | Erro do servidor | Retry com backoff exponencial (max 3 tentativas) |

### Headers úteis na resposta
```
x-ratelimit-limit-requests: 20
x-ratelimit-remaining-requests: 19
x-ratelimit-reset-requests: 3s
```

---

## 2. AWS Bedrock — Converse Stream API (Sugestões IA)

### SDK Rust
```toml
# Cargo.toml
[dependencies]
aws-config = { version = "1", features = ["behavior-version-latest"] }
aws-sdk-bedrockruntime = "1"
aws-sdk-sts = "1"  # Para validação de credenciais
tokio = { version = "1", features = ["full"] }
```

### Configuração do Client
```rust
use aws_config::BehaviorVersion;

// Carregar config do profile (lê AWS_PROFILE do env)
let config = aws_config::defaults(BehaviorVersion::latest())
    .profile_name(profile) // "poc_iago"
    .region(aws_config::Region::new(region)) // "us-east-1"
    .load()
    .await;

let client = aws_sdk_bedrockruntime::Client::new(&config);
```

### Método: converse_stream
```rust
use aws_sdk_bedrockruntime::types::{
    ContentBlock, ConversationRole, Message, SystemContentBlock,
    InferenceConfiguration, ConverseStreamOutput as ConverseStreamOutputType,
};

let response = client
    .converse_stream()
    .model_id("us.anthropic.claude-sonnet-4-20250514-v1:0")
    .system(SystemContentBlock::Text(system_prompt.into()))
    .messages(
        Message::builder()
            .role(ConversationRole::User)
            .content(ContentBlock::Text(context.into()))
            .build()
            .map_err(|e| e.to_string())?,
    )
    .inference_config(
        InferenceConfiguration::builder()
            .max_tokens(1024)
            .temperature(0.3)
            .build(),
    )
    .send()
    .await?;

// Processar stream
let mut stream = response.stream;
loop {
    match stream.recv().await {
        Ok(Some(event)) => {
            if let ConverseStreamOutputType::ContentBlockDelta(delta_event) = event {
                if let Some(delta) = delta_event.delta() {
                    if let Ok(text) = delta.as_text() {
                        // Acumular texto e emitir pro frontend
                    }
                }
            }
        }
        Ok(None) => break,
        Err(e) => { /* tratar erro */ }
    }
}
```

### Model ID
- Inference Profile: `us.anthropic.claude-sonnet-4-20250514-v1:0`
- Região: `us-east-1`
- Tipo: `INFERENCE_PROFILE` (roteia entre us-east-1, us-east-2, us-west-2)

### Validação de Credenciais (STS)
```rust
let sts_config = aws_config::defaults(BehaviorVersion::latest())
    .profile_name(profile)
    .region(aws_config::Region::new(region))
    .load()
    .await;
let sts_client = aws_sdk_sts::Client::new(&sts_config);
let identity = sts_client.get_caller_identity().send().await?;
// Se OK → credenciais válidas
// Se Err → SSO expirado ou profile inválido
```

### Erros Comuns
| Erro | Causa | Tratamento |
|---|---|---|
| `ExpiredTokenException` | SSO expirado | Mostrar: "Rode: `aws sso login --sso-session IAM-Dati-Acc-iago`" |
| `ThrottlingException` | Muitas chamadas | Backoff exponencial, mostrar "Aguardando..." |
| `ModelTimeoutException` | Modelo lento | Retry 1x, depois mostrar erro |
| `ModelNotReadyException` | Modelo indisponível | Retry com delay de 5s |
| `ValidationException` | Payload inválido | Log do erro, verificar formato |
| `AccessDeniedException` | Sem permissão pro modelo | Verificar IAM policies |

### Rate Limits Bedrock
Dependem da conta/região. Monitorar via headers e tratar `ThrottlingException`.

---

## 3. cpal (Captura de Áudio — Rust)

### Dependência
```toml
# Cargo.toml
[dependencies]
cpal = "0.15"
```

### Listar Devices
```rust
use cpal::traits::{DeviceTrait, HostTrait};

let host = cpal::default_host();

// Input devices (microfones)
let input_devices: Vec<_> = host.input_devices()?.collect();

// Output devices (para encontrar monitors/loopback)
// No Linux com PipeWire/PulseAudio, monitors aparecem como input devices
let all_devices: Vec<_> = host.devices()?.collect();
```

### Capturar Áudio
```rust
let config = cpal::StreamConfig {
    channels: 1,        // mono
    sample_rate: cpal::SampleRate(16000), // 16kHz
    buffer_size: cpal::BufferSize::Default,
};

let stream = device.build_input_stream(
    &config,
    move |data: &[f32], _: &cpal::InputCallbackInfo| {
        // Converter f32 → i16 (PCM 16-bit)
        // Acumular no buffer
        // Quando buffer = chunk_size → gerar WAV → enviar pro Groq
    },
    move |err| { /* tratar erro */ },
    None, // timeout
)?;
stream.play()?;
```

### Loopback no Linux
`cpal` lista monitors do PipeWire/PulseAudio como input devices normais. Se o monitor não aparecer:

**Fallback via `parec`:**
```rust
use std::process::{Command, Stdio};

let child = Command::new("parec")
    .args(["--device=<source>.monitor", "--format=s16le", "--channels=1", "--rate=16000"])
    .stdout(Stdio::piped())
    .spawn()?;
// Ler stdout como stream de bytes PCM s16le
```

### Gerar WAV a partir de PCM
```toml
# Cargo.toml
[dependencies]
hound = "3.5"
```

```rust
let spec = hound::WavSpec {
    channels: 1,
    sample_rate: 16000,
    bits_per_sample: 16,
    sample_format: hound::SampleFormat::Int,
};
let mut cursor = std::io::Cursor::new(Vec::new());
let mut writer = hound::WavWriter::new(&mut cursor, spec)?;
for sample in &pcm_buffer {
    writer.write_sample(*sample)?;
}
writer.finalize()?;
let wav_bytes = cursor.into_inner();
```

### VU Meter (Nível de Áudio)
```rust
// Calcular RMS a cada 100ms
fn calculate_rms(samples: &[f32]) -> f32 {
    let sum: f32 = samples.iter().map(|s| s * s).sum();
    (sum / samples.len() as f32).sqrt()
}
// Emitir via Tauri event: app.emit("audio_level", payload)
```

---

## 4. Tauri v2 (Framework Desktop)

### Dependências Frontend
```json
{
  "@tauri-apps/api": "^2",
  "@tauri-apps/plugin-shell": "^2"
}
```

### Comunicação Frontend ↔ Backend

**Invoke (request-response):**
```typescript
import { invoke } from "@tauri-apps/api/core";

// Chamar comando Rust
const devices = await invoke<AudioDevice[]>("list_audio_devices");
```

**Events (one-way, streaming):**
```typescript
import { listen } from "@tauri-apps/api/event";

// Ouvir eventos do Rust
const unlisten = await listen<TranscriptPayload>("transcript", (event) => {
    console.log(event.payload);
});
```

**Emitir do Rust:**
```rust
use tauri::Emitter;

app.emit("transcript", TranscriptPayload {
    speaker: "EU".to_string(),
    text: transcribed_text,
    timestamp: now,
})?;
```

### Persistência de Config
```rust
use tauri::Manager;

let config_dir = app.path().app_config_dir()?;
// Salvar/carregar JSON em config_dir/settings.json
```

### Logs
```rust
let log_dir = app.path().app_log_dir()?;
// Salvar logs em log_dir/whisper-copilot.log
```

---

## 5. Bibliotecas Auxiliares Rust

### reqwest (HTTP Client)
```toml
reqwest = { version = "0.12", features = ["multipart", "rustls-tls", "json"] }
```
Usado para chamadas HTTP ao Groq API.

### serde / serde_json (Serialização)
```toml
serde = { version = "1", features = ["derive"] }
serde_json = "1"
```
Usado para serializar/deserializar configs, payloads de eventos, respostas do Claude.

### chrono (Timestamps)
```toml
chrono = { version = "0.4", features = ["serde"] }
```
Usado para timestamps nas transcrições e timer da reunião.

### tokio (Async Runtime)
```toml
tokio = { version = "1", features = ["full"] }
```
Runtime async obrigatório pro Tauri + AWS SDK + reqwest.
