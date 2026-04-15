# Whisper Copilot — Análise de Custos e Benchmark de Diarização

## Arquitetura do Fluxo

```
Monitor (autofalante) captura chunk de 60s
    ├── Pyannote AI: diariza (quem fala quando)     ~3-5s
    └── Groq Whisper: transcreve inteiro             ~1s  (paralelo)
    ↓
Embedding local (native-pyannote-rs/speechbrain): identifica voz  ~0.8s/speaker
    ↓
Banco de vozes: reconhece speaker conhecido ou detecta novo
    ↓
Claude/Bedrock: identifica nomes (1x nos primeiros chunks)  ~2s
    ↓
Emite transcript: [Rafa] "texto...", [Conti] "texto..."
```

## Benchmark Real (testado com áudio de 4 min, 3 speakers)

| Etapa | Tempo | Detalhe |
|---|---|---|
| Pyannote AI (diarização) | ~3-5s/chunk | 1 job por chunk de 60s |
| Groq Whisper (transcrição) | ~1s/chunk | 1 request, roda em paralelo com Pyannote |
| Embedding local (por speaker) | ~0.8s/speaker | ~2 speakers/chunk = ~1.6s |
| Match banco de vozes | <1ms | Cosine similarity |
| Claude identifica nomes | ~2s | Só nos primeiros 1-2 chunks |
| **Total por chunk** | **~5-6s** | Wall-clock (Pyannote é o gargalo) |

### Resultados da diarização (4 chunks de 60s):
- Chunk 0: Voz 1 (Rafa) NOVA, Voz 2 (Cris) NOVA
- Chunk 1: Voz 3 (Conti) NOVA ⚡, Voz 1 (Rafa) RECONHECIDA (sim=0.41)
- Chunk 2: Voz 3 (Conti) RECONHECIDA (sim=0.65)
- Chunk 3: Voz 3 (Conti) RECONHECIDA (sim=0.60)
- Claude identificou: Voz 1→Rafa, Voz 2→Cris, Voz 3→Conti ✅

---

## Preços das APIs (Abril 2026)

### Groq — Whisper Large v3 Turbo
| Item | Valor |
|---|---|
| Preço | **$0.04/hora** de áudio transcrito |
| Free tier | 7.200s de áudio/dia (2h/dia), 2.000 req/dia |
| Rate limit | 20 req/min (free), escalável no paid |

### Pyannote AI — Diarização (Precision-2)
| Item | Valor |
|---|---|
| Preço | **€0.14/hora** de áudio (~$0.15/hora) |
| Free trial | **150 horas** total (1 mês, sem cartão) |
| Developer plan | €19/mês (125h/mês incluídas) |
| Starter plan | €99/mês (825h/mês incluídas) |
| Mínimo por request | 20 segundos |
| Rate limit | 1 concurrent (free/dev), 3 concurrent (starter) |

### AWS Bedrock — Claude Sonnet 4
| Item | Valor |
|---|---|
| Input | **$3.00/1M tokens** |
| Output | **$15.00/1M tokens** |
| Uso no app | Sugestões em tempo real + identificação de speakers |

---

## Cenários de Uso — 10 Vendedores

### Cenário 1: Realista (uso moderado)
- 10 vendedores
- 3 reuniões/dia por vendedor
- 30 min por reunião em média
- 22 dias úteis/mês

| Métrica | Cálculo | Total/mês |
|---|---|---|
| Reuniões/mês | 10 × 3 × 22 | 660 reuniões |
| Horas de áudio/mês | 660 × 0.5h | **330 horas** |
| Chunks de 60s/mês | 330 × 60 | 19.800 chunks |

| API | Cálculo | Custo/mês |
|---|---|---|
| Groq Whisper | 330h × $0.04/h | **$13.20** |
| Pyannote AI | 330h × €0.14/h | **€46.20 (~$50)** |
| Bedrock (sugestões) | ~660 chamadas × ~2K tokens | ~$4-8 |
| Bedrock (speaker ID) | ~660 chamadas × ~1K tokens | ~$2-3 |
| **TOTAL** | | **~$70/mês** |

Cabe no plano **Developer** do Pyannote (€19/mês, 125h) se reduzir pra ~6h/dia total.
Ou no **Starter** (€99/mês, 825h) com folga.

### Cenário 2: Uso intenso
- 10 vendedores
- 6 reuniões/dia por vendedor
- 45 min por reunião
- 22 dias úteis/mês

| Métrica | Cálculo | Total/mês |
|---|---|---|
| Reuniões/mês | 10 × 6 × 22 | 1.320 reuniões |
| Horas de áudio/mês | 1.320 × 0.75h | **990 horas** |

| API | Cálculo | Custo/mês |
|---|---|---|
| Groq Whisper | 990h × $0.04/h | **$39.60** |
| Pyannote AI | 990h × €0.14/h | **€138.60 (~$150)** |
| Bedrock | ~1.320 chamadas | ~$10-15 |
| **TOTAL** | | **~$205/mês** |

Precisa do plano **Starter** (€99/mês, 825h incluídas + €0.12/h excedente).
Custo Pyannote real: €99 + (165h × €0.12) = €99 + €19.80 = **€118.80**.

### Cenário 3: Máximo (10 vendedores, 3h/dia cada)
- 10 vendedores × 3h/dia × 22 dias = **660 horas/mês**

| API | Custo/mês |
|---|---|
| Groq Whisper | $26.40 |
| Pyannote AI (Starter) | €99 (825h incluídas, sobra) |
| Bedrock | ~$10 |
| **TOTAL** | **~$145/mês** |

---

## Comparação: Com vs Sem Diarização

| | Sem diarização | Com Pyannote AI | Com local only |
|---|---|---|---|
| Custo/mês (cenário 1) | ~$20 | ~$70 | ~$20 |
| Identifica speakers | ❌ Tudo "OUTROS" | ✅ Por nome | ⚠️ "Pessoa 1, 2" |
| Latência por chunk | ~1s | ~5-6s | ~10s |
| Qualidade | Básica | Excelente | Boa |
| Consistência entre chunks | N/A | ✅ Via embeddings | ⚠️ Variável |

## Free Tier — Quanto dura?

| API | Free tier | Duração (cenário 1) |
|---|---|---|
| Groq | 2h/dia de áudio | Cobre ~1.3h/dia (10 vendedores × 30min ÷ 10... não, é por conta) |
| Pyannote | 150h total (1 mês) | ~10 dias de uso no cenário 1 |
| Bedrock | Pay-as-you-go | Sem free tier, mas ~$10/mês é barato |

**Nota sobre Groq free tier**: O limite é por API key, não por vendedor. Com 10 vendedores simultâneos, cada um usando ~1.5h/dia, o total seria 15h/dia — estoura o free tier (2h/dia). Precisaria do paid tier ou 1 key por vendedor.

---

## Recomendação

Para começar (POC/teste):
- **Groq free** + **Pyannote trial (150h)** + **Bedrock pay-as-you-go** = **~$0/mês** por 10-15 dias

Para produção (cenário 1 — 330h/mês):
- **Groq paid**: ~$13/mês
- **Pyannote Starter**: €99/mês (825h, sobra bastante)
- **Bedrock**: ~$10/mês
- **Total: ~€120/mês (~$130/mês)**

Para produção com economia:
- Usar **diarização local** (grátis) em vez do Pyannote AI
- Aceitar latência maior (~10s vs ~5s por chunk)
- **Total: ~$25/mês** (só Groq + Bedrock)
