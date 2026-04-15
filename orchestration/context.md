# Whisper Copilot — Spec Completo

## Visão Geral
Aplicativo desktop com Tauri v2 (Rust + React) que funciona como copiloto de reuniões em tempo real. Captura áudio do microfone e autofalante, transcreve via Groq Whisper API, e gera sugestões inteligentes via Amazon Bedrock (Claude) com streaming. Ao encerrar a reunião, gera um resumo completo em Markdown.

## Stack Técnica

| Camada | Tecnologia |
|--------|-----------|
| Desktop framework | Tauri v2 (Rust backend) |
| Frontend | React 19 + TypeScript + Tailwind CSS 4 |
| Captura de áudio | cpal 0.15 (Rust, cross-platform) + fallback parec |
| Transcrição | Groq Whisper API (whisper-large-v3-turbo) — HTTP REST |
| Sugestões IA | Amazon Bedrock Converse Stream API (Claude Sonnet 4) |
| Comunicação interna | Tauri commands (invoke) + Tauri events (emit/listen) |
| Configuração | JSON local via app_config_dir do Tauri |
| HTTP Client | reqwest 0.12 (Rust) |
| WAV encoding | hound 3.5 (Rust) |
| Serialização | serde + serde_json |
| Async runtime | tokio 1 |

## Integrações Externas

| Integração | Tipo | SDK/Lib | Variável de Ambiente |
|---|---|---|---|
| Groq Whisper | Transcrição | reqwest (HTTP) | GROQ_API_KEY |
| AWS Bedrock | Sugestões IA | aws-sdk-bedrockruntime | AWS_PROFILE |
| AWS STS | Validação creds | aws-sdk-sts | AWS_PROFILE |
| cpal | Áudio | cpal (crate) | — |

Detalhes completos em `orchestration/integrations.md`.

## Credenciais e Acesso
- `.env` deve ser preenchido antes de rodar (ver `orchestration/credentials.md`)
- AWS Profile: `poc_iago` (SSO via `aws sso login --sso-session IAM-Dati-Acc-iago`)
- Groq API Key: obter em https://console.groq.com/keys
- Todas as API keys devem estar no `.env`, NUNCA hardcoded

## Instruções para os Agents
Os agents de dev devem:
- Ler o .env com `std::env::var("VARIAVEL")` (Rust) ou `import.meta.env.VARIAVEL` (Vite/frontend)
- NUNCA hardcodar credenciais
- Referenciar `orchestration/integrations.md` quando precisar de detalhes de uma API
- Usar o AWS profile do .env quando interagir com Bedrock
- O `.env` já está preenchido na raiz do projeto com valores válidos

## Arquitetura

```
┌─────────────────────────────────────────────────────────┐
│                    TAURI APP                             │
│                                                         │
│  ┌─────────────────────────────────────────────────┐    │
│  │              FRONTEND (React)                    │    │
│  │                                                  │    │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────────┐   │    │
│  │  │ Setup    │  │ Meeting  │  │ Summary      │   │    │
│  │  │ Screen   │  │ Screen   │  │ Screen       │   │    │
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
```

## Fluxo de Dados

```
[Autofalante (loopback)] → cpal InputStream → buffer PCM → WAV (chunk_size s)
[Microfone]              → cpal InputStream → buffer PCM → WAV (chunk_size s)
                                                    ↓
                                          POST Groq Whisper API
                                          (intercalar mic/monitor pra respeitar rate limit)
                                                    ↓
                                          { speaker: "EU" | "OUTROS", text: "..." }
                                                    ↓
                                          Acumula no contexto (últimas 50 linhas)
                                                    ↓
                                          A cada fala nova → Bedrock converse_stream
                                          Claude decide se sugere ou não
                                                    ↓
                                          Se tiver sugestão → emit("llm_response") → frontend
```

## Telas

### 1. Tela de Configuração (Setup)

Tela inicial obrigatória. O usuário NÃO pode prosseguir sem tudo validado.

**Seção: Dispositivos de Áudio**
- Dropdown "Microfone" — lista input devices via cpal
- Dropdown "Autofalante/Monitor" — lista output/monitor devices
- Botão "Testar Microfone" — grava 3s, mostra VU meter em tempo real, confirma sinal
- Botão "Testar Autofalante" — captura 3s do loopback, mostra VU meter, confirma sinal
- Indicador: ✅ verde se detectou áudio, ❌ vermelho se silêncio
- Se monitor não existir: instrução pra criar loopback via pactl

**Seção: Credenciais**
- Campo "Groq API Key" — input password com toggle mostrar/esconder
- Botão "Validar Groq" — chamada de teste, mostra ✅ ou erro
- Campo "AWS Profile" — input text (default: `poc_iago`)
- Campo "AWS Region" — input text (default: `us-east-1`)
- Botão "Validar AWS" — chama STS GetCallerIdentity, mostra ✅ ou erro

**Seção: Modelo**
- Dropdown "Modelo Whisper" — `whisper-large-v3-turbo` (recomendado), `whisper-large-v3`
- Dropdown "Modelo Claude" — default: `us.anthropic.claude-sonnet-4-20250514-v1:0`
- Campo "Idioma" — default: `pt`
- Slider "Chunk (segundos)" — 1-30, default: 5 (chunks maiores = menos chamadas API, melhor transcrição)

**Botão "Iniciar Reunião"** — só habilitado quando todos os checks ✅

**Persistência**: salvar config em JSON no app_config_dir.

### 2. Tela de Reunião (Meeting)

Layout compacto (~400x800px) dividido em 3 áreas:

**Header:**
- Indicador de gravação pulsante
- Timer da reunião (HH:MM:SS)
- VU meters em tempo real (mic + monitor)
- Status de cada fonte: ✅ ok / ⚠️ silêncio / ❌ erro
- Botão "Encerrar Reunião"

**Área de Transcrição:**
- Scroll automático pra baixo
- `[EU]` em verde (#4ade80), `[OUTROS]` em azul (#60a5fa)
- Timestamp discreto ao lado de cada fala
- Últimas 50 linhas visíveis, scroll pra ver anteriores

**Área de Sugestões:**
- Sugestões com animação suave de entrada
- Cada sugestão com ícone → e texto
- Sugestões anteriores com opacidade reduzida
- Indicador "Claude analisando..." quando processando

### 3. Tela de Resumo (Summary) — Pós-reunião

Ao encerrar a reunião, o Claude gera um resumo completo via Bedrock:

**Conteúdo do resumo:**
- Resumo geral da reunião
- Participantes identificados e seus papéis
- Sugestões que foram feitas pelo copiloto
- Quais sugestões parecem ter sido seguidas (baseado no contexto)
- Perguntas/dúvidas que ficaram em aberto
- Próximos passos identificados

**Ações:**
- Botão "Salvar como .md" — exporta pra arquivo no diretório escolhido pelo usuário
- Botão "Nova Reunião" — volta pra Setup
- Preview do Markdown renderizado na tela

### 4. Tratamento de Erros

| Erro | Detecção | Mensagem |
|------|----------|----------|
| Groq key inválida | HTTP 401 | "API key do Groq inválida. Verifique em Configurações." |
| Groq rate limit | HTTP 429 | "Limite do Groq atingido. Aguarde X segundos." |
| AWS SSO expirado | ExpiredTokenException | "Sessão AWS expirada. Rode: `aws sso login --sso-session IAM-Dati-Acc-iago`" |
| Bedrock throttling | ThrottlingException | "Muitas chamadas ao Claude. Aguardando..." |
| Mic sem sinal | Nível < threshold 30s | "⚠️ Microfone sem sinal." |
| Monitor sem sinal | Nível < threshold 30s | "⚠️ Autofalante sem sinal." |
| Mic desconectado | Device error cpal | "❌ Microfone desconectado. Reconectando..." |
| Rede indisponível | Connection error | "❌ Sem conexão. Transcrição pausada." |

Erros como toast/banner no topo, não bloqueiam a interface.

## Design System

**Tema:** Dark mode minimalista
**Paleta:**
- Background: `#0f172a` (slate-900)
- Surface: `#1e293b` (slate-800)
- Border: `#334155` (slate-700)
- Text primary: `#f1f5f9` (slate-100)
- Text secondary: `#94a3b8` (slate-400)
- Accent EU: `#4ade80` (green-400)
- Accent OUTROS: `#60a5fa` (blue-400)
- Error: `#f87171` (red-400)
- Warning: `#fbbf24` (amber-400)
- Success: `#34d399` (emerald-400)
- Recording pulse: `#ef4444` (red-500)

**Janela:** ~400x800px, compacta lateral, pra ficar ao lado do app de videoconferência.

**Idioma da interface:** Português BR.

## Tauri Commands (Rust → Frontend)

```
list_audio_devices() → Vec<AudioDevice>
test_device(device_id, device_type) → f32 (nível médio)
validate_groq(api_key) → bool
validate_aws(profile, region) → String (account info)
save_config(config) → ()
load_config() → Option<AppConfig>
start_meeting(config) → ()
stop_meeting() → MeetingSummaryData
generate_summary(transcript, suggestions) → String (markdown)
```

## Tauri Events (Rust → Frontend)

```
audio_level → { source: "mic"|"monitor", level: f32 }
transcript → { speaker: "EU"|"OUTROS", text: String, timestamp: u64 }
llm_response → { roles: Map<String,String>, suggestions: Vec<String> }
error → { code: String, message: String, action: Option<String> }
status → { mic: "ok"|"silent"|"error", monitor: "ok"|"silent"|"error" }
```

## Atalhos de Teclado
- `Ctrl+Shift+M` — Mute/unmute microfone
- `Ctrl+Shift+S` — Start/Stop reunião

## Estrutura de Pastas

```
whisper-copilot/
├── src-tauri/
│   ├── Cargo.toml
│   ├── tauri.conf.json
│   ├── capabilities/
│   │   └── default.json
│   └── src/
│       ├── main.rs
│       ├── lib.rs
│       ├── audio/
│       │   ├── mod.rs
│       │   ├── capture.rs      # Captura mic + monitor via cpal
│       │   ├── devices.rs      # Listar e testar devices
│       │   └── wav.rs          # Encoder PCM → WAV via hound
│       ├── transcription/
│       │   ├── mod.rs
│       │   └── groq.rs         # Client HTTP pro Groq Whisper API
│       ├── llm/
│       │   ├── mod.rs
│       │   └── bedrock.rs      # Client Bedrock converse_stream
│       ├── config/
│       │   ├── mod.rs
│       │   └── settings.rs     # Persistência de configuração
│       ├── summary/
│       │   ├── mod.rs
│       │   └── generator.rs    # Gerar resumo da reunião via Claude
│       └── commands.rs          # Tauri commands (invoke handlers)
├── src/
│   ├── App.tsx
│   ├── main.tsx
│   ├── pages/
│   │   ├── Setup.tsx
│   │   ├── Meeting.tsx
│   │   └── Summary.tsx
│   ├── components/
│   │   ├── VuMeter.tsx
│   │   ├── TranscriptPanel.tsx
│   │   ├── SuggestionsPanel.tsx
│   │   ├── DeviceSelector.tsx
│   │   ├── StatusBar.tsx
│   │   ├── ErrorToast.tsx
│   │   └── RecordingIndicator.tsx
│   ├── hooks/
│   │   ├── useAudio.ts
│   │   ├── useLLM.ts
│   │   ├── useConfig.ts
│   │   └── useTimer.ts
│   ├── types/
│   │   └── index.ts
│   └── styles/
│       └── globals.css
├── index.html
├── package.json
├── tailwind.config.js
├── tsconfig.json
├── vite.config.ts
├── .env
└── orchestration/
    ├── context.md
    ├── tasks.json
    ├── integrations.md
    ├── .env.example
    └── credentials.md
```

## Requisitos Não-Funcionais

## Referência — Projeto whisper-transcribe-live (Python)

O projeto anterior (`../whisper-transcribe-live/`) implementou funcionalidade quase idêntica em Python com Groq Whisper API. Use como referência obrigatória:

### Padrões que DEVEM ser replicados no Rust:

1. **Captura de monitor via `parec`** (`app/capture.py` → `ParecCapture`):
   - Comando: `parec --device=<source> --format=float32le --channels=1 --rate=16000`
   - Lê stdout em thread separada, converte float32→int16 PCM, envia via queue
   - Chunks pequenos (100ms) que são acumulados pelo worker

2. **Captura de mic** (`app/capture.py` → `MicCapture`):
   - Callback-based via sounddevice, converte float32→int16, acumula em buffer
   - Envia chunks de 100ms via queue
   - No Rust: usar cpal com a mesma lógica

3. **Groq Whisper worker** (`app/groq_worker.py` → `GroqTranscriptionWorker`):
   - Acumula chunks PCM pequenos até ter `chunk_seconds` (3s) de áudio
   - Converte PCM int16 → WAV em memória (wave module)
   - Envia pro Groq via multipart: `client.audio.transcriptions.create(file=("audio.wav", wav))`
   - Threshold de silêncio: `np.abs(pcm.astype(np.float32)).mean() < 100` (escala int16)
   - Speaker fixo: "EU" pro mic, "OUTROS" pro monitor

4. **Bedrock converse_stream** (`app/server.py`):
   - Buffer de últimas 50 linhas de contexto
   - Flag `calling_llm` — se já tá chamando, ignora novas transcrições (não faz fila)
   - Processa stream event por event, acumula texto, parseia JSON
   - Trata `ExpiredTokenException` e `ThrottlingException`
   - Se resposta = `{}` → ignora (sem sugestão)

5. **Arquitetura client/server via WebSocket** — no projeto anterior, client captura áudio e transcreve, server recebe transcrições e chama Claude. No novo projeto Tauri, tudo roda no mesmo processo Rust (sem WebSocket).

6. **Chunk de 3s** — o projeto usou MIC_CHUNK_SECONDS=3 com Groq. Funciona bem.

### Diferenças do novo projeto:
- Tauri v2 (Rust) ao invés de Python
- Tudo no mesmo processo (sem WebSocket client/server)
- Frontend React ao invés de Rich TUI
- Resumo ao final da reunião (feature nova)
- Sem diarization — simplificado: mic=EU, monitor=OUTROS

## Requisitos Não-Funcionais
- App deve iniciar em < 3 segundos
- Transcrição deve aparecer em < 4 segundos após a fala (chunk + Groq latency)
- Interface não pode travar durante chamadas de API (tudo async)
- Consumo de RAM < 200MB
- Funcionar em Linux (Arch/Ubuntu) com PipeWire e PulseAudio
- Configuração persistida entre sessões
- Logs de erro salvos em app_log_dir

## System Prompt do Claude (Copiloto)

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

## System Prompt do Claude (Resumo)

```
Você é um assistente que gera resumos de reuniões.
Receba a transcrição completa e as sugestões que foram feitas durante a reunião.

Gere um resumo em Markdown com as seguintes seções:

# Resumo da Reunião

## Visão Geral
(2-3 frases resumindo o tema principal)

## Participantes
- EU: (papel identificado)
- OUTROS: (papel identificado, se possível)

## Pontos Principais
(lista dos tópicos discutidos)

## Sugestões do Copiloto
(lista das sugestões feitas e se parecem ter sido seguidas)

## Pendências e Dúvidas
(perguntas que ficaram sem resposta clara)

## Próximos Passos
(ações identificadas na conversa)

Seja objetivo e factual. Baseie-se apenas no conteúdo da transcrição.
```
