# Whisper Copilot

Copiloto de reuniões em tempo real. Captura áudio do microfone e autofalante, transcreve, identifica quem está falando por voz, e gera sugestões inteligentes durante a reunião.

## O que faz

- **Transcrição em tempo real** do áudio do microfone (você) e autofalante (outros participantes)
- **Identifica quem está falando** por análise de voz (embeddings locais + IA)
- **Gera sugestões** durante a reunião baseadas no contexto da conversa
- **Resumo automático** em Markdown ao encerrar a reunião

## Como funciona

```
┌─────────────────────────────────────────────────────────────┐
│  MICROFONE (você)                                           │
│  Chunk 60s → Groq Whisper transcreve → [EU] "texto..."      │
└─────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────┐
│  AUTOFALANTE (outros participantes)                         │
│  Chunk 60s → Groq Whisper (verbose + timestamps)            │
│       ↓                                                     │
│  Cada segmento → Embedding de voz local (wespeaker)         │
│       ↓                                                     │
│  Banco de vozes (cosine similarity)                         │
│       ↓                                                     │
│  [Voz 1] "texto..." [Voz 2] "texto..."                     │
│       ↓                                                     │
│  Claude identifica: Voz 1 = Rafa, Voz 2 = Cris             │
│       ↓                                                     │
│  [Rafa] "texto..." [Cris] "texto..."                        │
└─────────────────────────────────────────────────────────────┘
```

## Stack

| Camada | Tecnologia |
|---|---|
| Desktop | Tauri v2 (Rust backend) |
| Frontend | React 19 + TypeScript + Tailwind CSS 4 |
| Transcrição | Groq Whisper API (whisper-large-v3-turbo) |
| Diarização | Embeddings de voz locais (wespeaker via native-pyannote-rs) |
| Sugestões IA | Claude Sonnet 4 via API Gateway (proxy pro AWS Bedrock) |
| Captura de áudio | cpal (WASAPI no Windows, PulseAudio/PipeWire no Linux) |

---

## Instalação (Windows)

### 1. Instalar pré-requisitos

#### Node.js 22+
```powershell
# Via winget
winget install OpenJS.NodeJS.LTS

# Depois instalar pnpm
npm install -g pnpm
```

#### Rust
```powershell
# Baixar e executar: https://rustup.rs/
# Ou via winget:
winget install Rustlang.Rustup
```

#### Visual Studio Build Tools (C++)
```powershell
winget install Microsoft.VisualStudio.2022.BuildTools
```
Depois abrir o **Visual Studio Installer** e instalar o workload **"Desktop development with C++"**.

#### LLVM/Clang (necessário para compilar native-pyannote-rs)
```powershell
winget install LLVM.LLVM
```
Depois adicionar ao PATH: `C:\Program Files\LLVM\bin`

Verificar que tudo está instalado:
```powershell
node --version    # v22+
pnpm --version    # 10+
rustc --version   # 1.75+
clang --version   # 15+
```

### 2. Clonar o repositório

```powershell
git clone https://github.com/iagorussi-dati/whisper-copilot.git
cd whisper-copilot
```

### 3. Instalar dependências do frontend

```powershell
pnpm install
```

### 4. Baixar modelos de embedding de voz

Os modelos `.bpk` (~34MB total) são necessários para identificação de speakers.

```powershell
# Criar pasta de modelos
mkdir src-tauri\models

# Baixar do repositório RustedBytes/pyannote-rs
cd %TEMP%
git clone --depth 1 https://github.com/RustedBytes/pyannote-rs.git
copy pyannote-rs\src\nn\segmentation\model.bpk %USERPROFILE%\caminho\para\whisper-copilot\src-tauri\models\segmentation.bpk
copy pyannote-rs\src\nn\speaker_identification\model.bpk %USERPROFILE%\caminho\para\whisper-copilot\src-tauri\models\embedding.bpk
cd %USERPROFILE%\caminho\para\whisper-copilot
```

Ou baixar manualmente:
1. Ir em https://github.com/RustedBytes/pyannote-rs
2. Baixar `src/nn/segmentation/model.bpk` → salvar como `src-tauri/models/segmentation.bpk`
3. Baixar `src/nn/speaker_identification/model.bpk` → salvar como `src-tauri/models/embedding.bpk`

### 5. Configurar o .env

O arquivo `.env` já vem pré-configurado. Se precisar alterar:

```env
GROQ_API_KEY=gsk_...          # Sua API key do Groq (https://console.groq.com/keys)
BEDROCK_PROXY_URL=https://...  # URL do proxy (já configurado)
BEDROCK_PROXY_KEY=...          # Chave do proxy (já configurado)
```

### 6. Executar

```powershell
set RUST_MIN_STACK=8388608
pnpm tauri dev
```

A primeira compilação demora ~5-10 minutos (compilando Rust + dependências). Depois é rápido.

---

## Instalação (Linux)

### Pré-requisitos

```bash
# Arch Linux
sudo pacman -S nodejs pnpm rust clang

# Ubuntu/Debian
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt install -y nodejs clang libwebkit2gtk-4.1-dev libappindicator3-dev
npm install -g pnpm
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

### Executar

```bash
git clone https://github.com/iagorussi-dati/whisper-copilot.git
cd whisper-copilot
pnpm install

# Baixar modelos
cd /tmp && git clone --depth 1 https://github.com/RustedBytes/pyannote-rs.git
cp /tmp/pyannote-rs/src/nn/segmentation/model.bpk src-tauri/models/segmentation.bpk
cp /tmp/pyannote-rs/src/nn/speaker_identification/model.bpk src-tauri/models/embedding.bpk

# Rodar
RUST_MIN_STACK=8388608 pnpm tauri dev
```

---

## Uso

### Tela de Setup

1. **Dispositivos de Áudio**: selecione o microfone (você) e o autofalante (outros participantes)
2. **Validar AWS**: clique para verificar a conexão com o proxy do Bedrock
3. **Participantes (opcional)**: adicione nome e descrição dos participantes para ajudar a IA a identificar quem é quem
4. **Iniciar Reunião**: começa a captura e transcrição

### Durante a reunião

- O transcript aparece em tempo real com identificação de speakers
- Sugestões da IA aparecem no painel inferior
- Pressione **Ctrl+Shift+S** para encerrar

### Após a reunião

- Um resumo em Markdown é gerado automaticamente
- Pode ser copiado ou salvo

---

## Áudio no Windows

O app usa **WASAPI** (via cpal) para captura de áudio:

- **Microfone**: funciona automaticamente com o dispositivo padrão
- **Autofalante (loopback)**: captura o áudio que sai do sistema

Se o loopback do autofalante não funcionar:

1. **Ativar Stereo Mix**: Configurações de Som → Dispositivos de gravação → Ativar "Stereo Mix"
2. **VB-Audio Virtual Cable** (gratuito): https://vb-audio.com/Cable/ — cria um dispositivo virtual de áudio
3. **Usar só microfone**: funciona sem diarização, tudo aparece como "OUTROS"

---

## Identificação de Speakers

O sistema identifica quem está falando em 3 etapas:

1. **Groq Whisper** transcreve o chunk com timestamps (`verbose_json`)
2. **Embedding local** (wespeaker, ~220ms/segmento) extrai um vetor de voz de cada segmento
3. **Banco de vozes** compara com vozes conhecidas via cosine similarity (threshold 0.20)
4. **Claude** identifica nomes quando vozes novas aparecem, usando o contexto dos participantes

### Participantes (opcional)

Na tela de Setup, você pode informar:
- **Seu nome** (microfone)
- **Participantes**: nome + descrição (ex: "João - arquiteto AWS")

Isso ajuda o Claude a identificar quem é quem mais rápido. Se não informar, o Claude deduz pelos conteúdos das falas.

---

## Custos

| API | Preço | Uso típico (4 vendedores, 4 reuniões/dia, 30min) |
|---|---|---|
| Groq Whisper | $0.04/hora | ~R$24/mês |
| Bedrock (Claude) | ~$3/1M tokens | ~R$29/mês |
| Embeddings | Grátis (local) | R$0 |
| **Total** | | **~R$53/mês** |

---

## Estrutura do projeto

```
whisper-copilot/
├── src/                          # Frontend React
│   ├── App.tsx                   # Router (Setup → Meeting → Summary)
│   ├── pages/
│   │   ├── Setup.tsx             # Configuração
│   │   ├── Meeting.tsx           # Reunião ao vivo
│   │   └── Summary.tsx           # Resumo
│   ├── components/               # UI components
│   ├── hooks/                    # React hooks
│   └── types/index.ts            # Tipos TypeScript
│
├── src-tauri/                    # Backend Rust
│   ├── src/
│   │   ├── lib.rs                # Entry point
│   │   ├── commands.rs           # Comandos Tauri
│   │   ├── audio/                # Captura de áudio (cpal)
│   │   ├── diarization/          # Embeddings + banco de vozes
│   │   ├── transcription/        # Cliente Groq Whisper
│   │   ├── llm/                  # Proxy HTTP pro Bedrock
│   │   └── config/               # Configuração persistente
│   └── models/                   # Modelos .bpk (não commitados)
│
└── .env                          # API keys
```

---

## Troubleshooting

### "clang not found" ao compilar
Instalar LLVM e adicionar ao PATH:
```powershell
winget install LLVM.LLVM
# Adicionar C:\Program Files\LLVM\bin ao PATH do sistema
```

### Stack overflow ao rodar
Sempre usar `RUST_MIN_STACK=8388608`:
```powershell
set RUST_MIN_STACK=8388608
pnpm tauri dev
```

### Autofalante não captura áudio
Ver seção "Áudio no Windows" acima.

### "dispatch failure" nos logs
A conexão com o proxy do Bedrock falhou. Verificar internet e o `.env`.

### Compilação lenta
A primeira compilação demora ~5-10 min. Depois é incremental (~10s).
Os crates de ML (burn, ndarray) são compilados com `opt-level=3` mesmo em dev mode para performance dos embeddings.
