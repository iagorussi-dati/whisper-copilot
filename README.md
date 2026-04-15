# Whisper Copilot (Windows)

Copiloto de reuniões em tempo real para Windows. Captura áudio do microfone e autofalante, transcreve via Groq Whisper, identifica speakers por voz, e gera sugestões com IA.

## Pré-requisitos

- [Node.js 22+](https://nodejs.org/) com pnpm (`npm install -g pnpm`)
- [Rust](https://rustup.rs/) (edição 2021)
- [Visual Studio Build Tools](https://visualstudio.microsoft.com/visual-cpp-build-tools/) (C++ workload)
- clang (via `winget install LLVM.LLVM` ou [LLVM releases](https://releases.llvm.org/))

## Setup rápido

```powershell
# 1. Instalar dependências
pnpm install

# 2. Baixar modelos de embedding (primeira vez)
cd src-tauri/models
# Baixar de: https://github.com/RustedBytes/pyannote-rs
# Precisa de: embedding.bpk (~28MB) e segmentation.bpk (~6MB)

# 3. Configurar .env
# Editar .env com sua GROQ_API_KEY

# 4. Rodar
set RUST_MIN_STACK=8388608
pnpm tauri dev
```

## Configuração (.env)

```
GROQ_API_KEY=gsk_...
BEDROCK_PROXY_URL=https://i1pktfzmo0.execute-api.us-east-1.amazonaws.com/chat
BEDROCK_PROXY_KEY=whisper-copilot-2026
```

## Áudio no Windows

O app usa WASAPI (via cpal) para captura de áudio:
- **Microfone**: dispositivo de input padrão
- **Autofalante (loopback)**: captura o áudio que sai do sistema via WASAPI loopback

Se o loopback não funcionar automaticamente:
1. Abrir "Configurações de Som" do Windows
2. Ativar "Stereo Mix" nos dispositivos de gravação
3. Ou instalar [VB-Audio Virtual Cable](https://vb-audio.com/Cable/) (gratuito)

## Arquitetura

```
Microfone → Chunk 60s → Groq Whisper → [EU] "texto..."
Autofalante → Chunk 60s → Groq verbose → Embeddings locais → Banco de vozes → [Pessoa X] "texto..."
                                                                                    ↓
                                                                              Claude identifica nomes
```

O Bedrock/Claude é acessado via API Gateway HTTP (sem necessidade de AWS CLI/SSO).
