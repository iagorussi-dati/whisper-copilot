# Configuração de Credenciais

## Antes de rodar o projeto

### 1. Copiar .env
```bash
cp orchestration/.env.example .env
```

### 2. Groq API Key
1. Acesse https://console.groq.com/keys
2. Crie uma nova API key
3. Cole no `.env` como `GROQ_API_KEY=gsk_...`

**Testar:**
```bash
curl -s -o /dev/null -w "%{http_code}" \
  -H "Authorization: Bearer $GROQ_API_KEY" \
  https://api.groq.com/openai/v1/models
# Esperado: 200
```

### 3. AWS Profile (SSO)
O projeto usa o profile `poc_iago` com AWS SSO.

**Configuração já existente em `~/.aws/config`:**
```ini
[profile poc_iago]
role_arn=arn:aws:iam::783030521861:role/Dati-acc-access
source_profile=IAM-Dati-Acc-iago.russi-924357458451
region = us-east-1
```

**Login SSO (quando expirar):**
```bash
aws sso login --sso-session IAM-Dati-Acc-iago
```

**Verificar se está válido:**
```bash
aws sts get-caller-identity --profile poc_iago
# Esperado: JSON com Account, UserId, Arn
```

**Se der erro `ExpiredTokenException`:**
```bash
aws sso login --sso-session IAM-Dati-Acc-iago
# Depois tente novamente:
aws sts get-caller-identity --profile poc_iago
```

### 4. Testar Bedrock
```bash
aws bedrock-runtime converse \
  --profile poc_iago \
  --region us-east-1 \
  --model-id us.anthropic.claude-sonnet-4-20250514-v1:0 \
  --messages '[{"content":[{"text":"Responda: OK"}],"role":"user"}]' \
  --inference-config '{"maxTokens":10}'
# Esperado: JSON com output.message.content[0].text = "OK"
```

### 5. Áudio (Linux)
O app precisa de acesso ao microfone e a um monitor/loopback de áudio.

**Verificar se PipeWire está rodando:**
```bash
pw-cli info 0
# Ou: pactl info
```

**Se precisar criar loopback manualmente:**
```bash
pactl load-module module-null-sink sink_name=meeting_capture sink_properties=device.description="Meeting_Capture"
# Depois redirecione o áudio do app de videoconferência pra esse sink
```

**Listar sources disponíveis:**
```bash
pactl list sources short
# Procure por algo como: meeting_capture.monitor
```

---

## O que os agents precisam saber

Os agents de dev devem:
- Ler variáveis do `.env` no Rust via `std::env::var("VARIAVEL")` ou `dotenvy::dotenv()`
- NUNCA hardcodar credenciais no código
- Referenciar `orchestration/integrations.md` quando precisar de detalhes de uma API
- Usar o AWS profile do `.env` (`AWS_PROFILE`) quando interagir com Bedrock
- O `.env` já está preenchido na raiz do projeto com valores válidos
