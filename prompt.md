# Prompt — Copiloto de Reuniões em Tempo Real (Tauri)

## Objetivo

Criar um aplicativo desktop com **Tauri v2** (Rust + frontend web) que funciona como copiloto de reuniões em tempo real. O app captura áudio do microfone e do autofalante do sistema, transcreve via **Groq Whisper API**, e gera sugestões inteligentes via **Amazon Bedrock (Claude)** através de WebSocket.

## Stack Técnica

| Camada | Tecnologia |
|--------|-----------|
| Desktop framework | Tauri v2 (Rust backend) |
| Frontend | React + TypeScript + Tailwind CSS |
| Captura de áudio | `cpal` (Rust, cross-platform audio) |
| Transcrição | Groq Whisper API (`whisper-large-v3-turbo`) — HTTP REST |
| Sugestões IA | Amazon Bedrock Converse Stream API (Claude Sonnet 4) |
| Comunicação interna | Tauri commands (invoke) + Tauri events (emit/listen) |
| Configuração | JSON local via `tauri::api::path::app_config_dir` |

## Arquitetura

```
┌─────────────────────────────────────────────────────────┐
│                    TAURI APP                             │
│                                                         │
│  ┌─────────────────────────────────────────────────┐    │
│  │              FRONTEND (React)                    │    │
│  │                                                  │    │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────────┐   │    │
│  │  │ Setup    │  │ Meeting  │  │ Sugestões    │   │    │
│  │  │ Screen   │  │ Screen   │  │ Panel        │   │    │
│  │  └──────────┘  └──────────┘  └──────────────┘   │    │
│  │       ↕ invoke/events                            │    │
│  └─────────────────────────────────────────────────┘    │
│       ↕                                                  │
│  ┌─────────────────────────────────────────────────┐    │
│  │              BACKEND (Rust)                      │    │
│  │                                                  │    │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────────┐   │    │
│  │  │ Audio    │  │ Groq     │  │ Bedrock      │   │    │
│  │  │ Capture  │  │ Client   │  │ Client       │   │    │
│  │  │ (cpal)   │  │ (HTTP)   │  │ (converse    │   │    │
│  │  │          │  │          │  │  stream)     │   │    │
│  │  └──────────┘  └──────────┘  └──────────────┘   │    │
│  └─────────────────────────────────────────────────┘    │
└─────────────────────────────────────────────────────────┘
         ↕ HTTP                    ↕ HTTPS
   ┌───────────┐           ┌──────────────┐
   │ Groq API  │           │ AWS Bedrock  │
   │ Whisper   │           │ Claude       │
   └───────────┘           └──────────────┘
```

## Fluxo de Dados

```
[Autofalante (loopback)] → cpal InputStream → buffer PCM → WAV 3s
[Microfone]              → cpal InputStream → buffer PCM → WAV 3s
                                                    ↓
                                          POST https://api.groq.com/openai/v1/audio/transcriptions
                                          model: whisper-large-v3-turbo
                                          language: pt
                                          response_format: text
                                                    ↓
                                          { speaker: "EU" | "OUTROS", text: "..." }
                                                    ↓
                                          Acumula no contexto (últimas 50 linhas)
                                                    ↓
                                          A cada fala nova, chama Bedrock:
                                          converse_stream(modelId, system_prompt, contexto)
                                          Claude decide se sugere ou não
                                                    ↓
                                          Se tiver sugestão → emit("llm_response") → frontend
```

## Telas

### 1. Tela de Configuração (Setup)

Tela inicial obrigatória antes de iniciar a reunião. O usuário NÃO pode prosseguir sem tudo configurado e validado.

**Seção: Dispositivos de Áudio**
- Dropdown "Microfone" — lista todos os input devices via `cpal::available_hosts` + `host.input_devices()`
- Dropdown "Autofalante/Monitor" — lista todos os output devices (loopback/monitor)
- Botão "Testar Microfone" — grava 3s, mostra barra de nível de áudio em tempo real (VU meter), confirma se tem sinal
- Botão "Testar Autofalante" — captura 3s do loopback, mostra barra de nível, confirma se tem sinal
- Indicador visual: ✅ verde se detectou áudio, ❌ vermelho se silêncio total
- Se o monitor/loopback não existir, mostrar instrução: "Crie um loopback: `pactl load-module module-null-sink sink_name=meeting_capture`"

**Seção: Credenciais**
- Campo "Groq API Key" — input password com botão de mostrar/esconder
- Botão "Validar Groq" — faz uma chamada de teste (transcreve 1s de silêncio), mostra ✅ ou erro
- Campo "AWS Profile" — input text (default: `poc_iago`)
- Campo "AWS Region" — input text (default: `us-east-1`)
- Botão "Validar AWS" — chama `sts:GetCallerIdentity`, mostra ✅ ou erro com mensagem (ex: "SSO expirado, rode: aws sso login")

**Seção: Modelo**
- Dropdown "Modelo Whisper" — opções: `whisper-large-v3-turbo` (recomendado), `whisper-large-v3`
- Dropdown "Modelo Claude" — default: `us.anthropic.claude-sonnet-4-20250514-v1:0`
- Campo "Idioma" — default: `pt`
- Campo "Chunk (segundos)" — slider 1-10, default: 3

**Botão "Iniciar Reunião"** — só habilitado quando todos os checks estão ✅

**Persistência**: salvar configuração em JSON no `app_config_dir` pra não precisar configurar toda vez.

### 2. Tela de Reunião (Meeting)

Layout dividido em 3 áreas:

```
┌─────────────────────────────────────────────────────┐
│ ● Gravando  00:15:32   [Mic: ✅ ████░░]  [Mon: ✅ ██░░░░]  │
├─────────────────────────────────────────────────────┤
│                                                      │
│  TRANSCRIÇÃO                                         │
│  ─────────────                                       │
│  [EU] Pessoal, o cliente pediu pra antecipar...     │
│  [OUTROS] Acho que duas semanas é apertado          │
│  [EU] Entendo, qual seria o impacto?                │
│  [OUTROS] Precisamos renegociar o escopo            │
│                                                      │
├─────────────────────────────────────────────────────┤
│                                                      │
│  SUGESTÕES DO COPILOTO                               │
│  ─────────────────────                               │
│  → Pergunte sobre quais itens do escopo podem ser   │
│    removidos pra caber no prazo                      │
│  → Solicite estimativa de horas por módulo           │
│                                                      │
└─────────────────────────────────────────────────────┘
```

**Header:**
- Indicador de gravação (pulsante)
- Timer da reunião
- VU meters em tempo real do mic e monitor (barras de nível)
- Status de cada fonte: ✅ recebendo áudio / ⚠️ silêncio prolongado / ❌ erro

**Área de Transcrição:**
- Scroll automático pra baixo
- `[EU]` em verde, `[OUTROS]` em azul
- Timestamp discreto ao lado de cada fala
- Últimas 50 linhas visíveis, scroll pra ver anteriores

**Área de Sugestões:**
- Sugestões aparecem com animação suave
- Cada sugestão com ícone → e texto
- Sugestões anteriores ficam com opacidade reduzida
- Indicador "Claude analisando..." quando tá processando

### 3. Tratamento de Erros (em qualquer tela)

O app deve monitorar continuamente e mostrar alertas contextuais:

| Erro | Detecção | Mensagem pro usuário |
|------|----------|---------------------|
| Groq API key inválida | HTTP 401 | "API key do Groq inválida. Verifique em Configurações." |
| Groq rate limit | HTTP 429 | "Limite do Groq atingido. Aguarde X segundos." |
| AWS SSO expirado | `ExpiredTokenException` | "Sessão AWS expirada. Rode: `aws sso login --sso-session <session>`" |
| Bedrock throttling | `ThrottlingException` | "Muitas chamadas ao Claude. Aguardando..." |
| Mic sem sinal | Nível < threshold por 30s | "⚠️ Microfone sem sinal. Verifique o dispositivo." |
| Monitor sem sinal | Nível < threshold por 30s | "⚠️ Autofalante sem sinal. Verifique se o áudio está sendo redirecionado." |
| Mic desconectado | Device error do cpal | "❌ Microfone desconectado. Reconectando..." |
| Rede indisponível | Connection error | "❌ Sem conexão. Transcrição pausada." |

Erros devem aparecer como toast/banner no topo da tela, não bloquear a interface.

## API Groq — Especificação

```
POST https://api.groq.com/openai/v1/audio/transcriptions
Headers:
  Authorization: Bearer <GROQ_API_KEY>
  Content-Type: multipart/form-data
Body:
  file: audio.wav (PCM 16-bit, mono, 16kHz)
  model: "whisper-large-v3-turbo"
  language: "pt"
  response_format: "text"
Response: texto transcrito (string)
```

- Latência típica: ~0.5-1.5s pra chunk de 3s
- Free tier: 28800 segundos de áudio/dia (8h)
- Preço pago: $0.04/hora de áudio

## API Bedrock — Especificação

```
bedrock-runtime.converse_stream(
    modelId="us.anthropic.claude-sonnet-4-20250514-v1:0",
    system=[{"text": SYSTEM_PROMPT}],
    messages=[{"role": "user", "content": [{"text": contexto_acumulado}]}],
    inferenceConfig={"maxTokens": 1024, "temperature": 0.3}
)
```

**System Prompt:**
```
Você é um copiloto de reuniões em tempo real.
"EU" é o usuário. Outros participantes são identificados como "OUTROS".

Você recebe transcrições incrementais da reunião.
Responda APENAS quando tiver algo útil para sugerir ao usuário.
Se não tiver nada relevante, responda exatamente: {}

Quando responder, use este JSON:
{"roles": {"OUTROS": "papel"}, "suggestions": ["sugestão"]}

REGRAS:
- Seja direto e objetivo
- Não repita sugestões anteriores
- Só sugira quando for realmente útil
- Baseie-se apenas no contexto recebido
```

**Lógica de chamada:**
- A cada fala nova transcrita, enviar todo o contexto acumulado (últimas 50 linhas) pro Claude
- Se já tiver uma chamada em andamento, não fazer outra (evitar spam)
- Se Claude responder `{}`, não mostrar nada
- Se Claude responder com suggestions, mostrar no painel

**Resposta esperada:**
```json
{
  "roles": {"OUTROS": "Tech Lead"},
  "suggestions": [
    "Pergunte sobre o cronograma detalhado",
    "Solicite estimativa por módulo"
  ]
}
```

## Captura de Áudio — Especificação

Usar `cpal` (Rust) pra captura cross-platform.

**Microfone:**
- Input device selecionado pelo usuário
- Sample rate: 16kHz, mono, PCM 16-bit (ou converter de float32)
- Buffer de 3 segundos (configurável)
- Quando buffer enche → converter pra WAV → enviar pro Groq
- Speaker fixo: "EU"

**Monitor/Autofalante (loopback):**
- No Linux (PipeWire/PulseAudio): capturar de um source monitor (ex: `meeting_capture.monitor`)
- Alternativa: usar `cpal` com o device de loopback se disponível
- Fallback Linux: spawnar `parec --device=<source> --format=s16le --channels=1 --rate=16000` como processo filho e ler stdout
- Mesmo formato: 16kHz, mono, PCM 16-bit, chunks de 3s
- Speaker fixo: "OUTROS"

**VU Meter:**
- Calcular RMS do áudio em tempo real (a cada 100ms)
- Enviar nível pro frontend via Tauri event `audio_level`
- Frontend renderiza barra de nível animada

## Estrutura de Pastas

```
whisper-copilot/
├── src-tauri/
│   ├── Cargo.toml
│   └── src/
│       ├── main.rs           # Entry point Tauri
│       ├── audio/
│       │   ├── mod.rs
│       │   ├── capture.rs    # Captura mic + monitor via cpal
│       │   └── devices.rs    # Listar e testar devices
│       ├── transcription/
│       │   ├── mod.rs
│       │   └── groq.rs       # Client HTTP pro Groq Whisper API
│       ├── llm/
│       │   ├── mod.rs
│       │   └── bedrock.rs    # Client Bedrock converse_stream
│       ├── config/
│       │   ├── mod.rs
│       │   └── settings.rs   # Persistência de configuração
│       └── commands.rs        # Tauri commands (invoke handlers)
├── src/
│   ├── App.tsx
│   ├── pages/
│   │   ├── Setup.tsx          # Tela de configuração
│   │   └── Meeting.tsx        # Tela de reunião
│   ├── components/
│   │   ├── VuMeter.tsx        # Barra de nível de áudio
│   │   ├── TranscriptPanel.tsx
│   │   ├── SuggestionsPanel.tsx
│   │   ├── DeviceSelector.tsx
│   │   └── StatusBar.tsx
│   ├── hooks/
│   │   ├── useAudio.ts        # Hook pra eventos de áudio
│   │   └── useLLM.ts          # Hook pra sugestões
│   └── styles/
│       └── globals.css        # Tailwind
├── package.json
├── tailwind.config.js
├── tsconfig.json
└── README.md
```

## Tauri Commands (Rust → Frontend)

```rust
// Listar devices de áudio
#[tauri::command]
fn list_audio_devices() -> Result<Vec<AudioDevice>, String>

// Testar device (grava 3s, retorna nível médio)
#[tauri::command]
async fn test_device(device_id: String, device_type: String) -> Result<f32, String>

// Validar Groq API key
#[tauri::command]
async fn validate_groq(api_key: String) -> Result<bool, String>

// Validar AWS credentials
#[tauri::command]
async fn validate_aws(profile: String, region: String) -> Result<String, String>

// Salvar configuração
#[tauri::command]
fn save_config(config: AppConfig) -> Result<(), String>

// Carregar configuração
#[tauri::command]
fn load_config() -> Result<Option<AppConfig>, String>

// Iniciar captura + transcrição
#[tauri::command]
async fn start_meeting(config: MeetingConfig) -> Result<(), String>

// Parar reunião
#[tauri::command]
fn stop_meeting() -> Result<(), String>
```

## Tauri Events (Rust → Frontend)

```typescript
// Nível de áudio em tempo real
listen("audio_level", { source: "mic" | "monitor", level: number })

// Nova transcrição
listen("transcript", { speaker: "EU" | "OUTROS", text: string, timestamp: number })

// Sugestão do Claude
listen("llm_response", { roles: Record<string, string>, suggestions: string[] })

// Erro
listen("error", { code: string, message: string, action?: string })

// Status
listen("status", { mic: "ok" | "silent" | "error", monitor: "ok" | "silent" | "error" })
```

## Credenciais AWS

- Profile: `poc_iago`
- Autenticação: AWS SSO
- Login: `aws sso login --sso-session IAM-Dati-Acc-iago`
- Região: `us-east-1`
- Modelo: `us.anthropic.claude-sonnet-4-20250514-v1:0`
- O app deve usar o AWS SDK for Rust (`aws-sdk-bedrockruntime`) com o profile configurado

## Requisitos Não-Funcionais

- App deve iniciar em < 3 segundos
- Transcrição deve aparecer em < 4 segundos após a fala (3s chunk + ~1s Groq)
- Interface não pode travar durante chamadas de API (tudo async)
- Consumo de RAM < 200MB
- Funcionar em Linux (Arch/Ubuntu) com PipeWire e PulseAudio
- Configuração persistida entre sessões
- Logs de erro salvos em arquivo pra debug
