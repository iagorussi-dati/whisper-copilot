#!/bin/bash
# Hook: userPromptSubmit para o Orchestrator agent
# Roda preflight automaticamente se detectar projeto, e injeta checklist.

# Tentar detectar o projeto (procurar orchestration/tasks.json no cwd ou subpastas)
PROJECT_DIR=""
for dir in */orchestration/tasks.json; do
  [ -f "$dir" ] && PROJECT_DIR="$(dirname "$(dirname "$dir")")" && break
done

# Se encontrou projeto, rodar preflight
if [ -n "$PROJECT_DIR" ] && [ -f "$PROJECT_DIR/orchestration/tasks.json" ]; then
  PREFLIGHT_SCRIPT="$HOME/multi-agents-framework/.kiro/hooks/orchestrator-preflight.sh"
  if [ -f "$PREFLIGHT_SCRIPT" ]; then
    bash "$PREFLIGHT_SCRIPT" "$PROJECT_DIR" > /dev/null 2>&1
  fi
fi

cat <<'EOF'
⚠️ CHECKLIST OBRIGATÓRIA — Execute na ordem. NÃO avance sem completar cada item.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

GATE 0 — VALIDAÇÃO (ANTES de qualquer pergunta ao usuário):
□ 0.1 Verificar pré-requisitos (node, pnpm, tmux, jq, kiro-cli)
□ 0.2 Verificar spec (context.md + tasks.json existem)
□ 0.3 Ler context.md e tasks.json — identificar tipo, stack, escopo
□ 0.4 Ler preflight.json se existir — se ready=false, resolver primeiro
□ 0.5 Se Spec Pro detectado → VALIDAR INTEGRAÇÕES (NÃO PULAR):
  □ 0.5.1 Verificar .env (existe? tem placeholders?)
  □ 0.5.2 Instalar libs de integração (pnpm add <libs do integrations.md>)
  □ 0.5.3 Testar APIs externas com health check
  □ 0.5.4 Apresentar resultado ✅/❌ ao usuário
  □ 0.5.5 Se algo falhou → PARAR e pedir correção ao usuário

🚫 NÃO PERGUNTE CONFIGURAÇÃO DE AGENTS ATÉ COMPLETAR GATE 0

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

GATE 1 — CONFIGURAÇÃO (após Gate 0 completo):
□ 1.1 Quantos dev panes?
□ 1.2 Quantos reviewers? (recomendação: ceil(dev_panes / 2), máximo 3)
□ 1.3 Tester? Quais testes?
□ 1.4 Auditor? (recomendado: sim pra Spec Pro, não pra spec simples)
□ 1.5 Fixer? (recomendado: sim — corrige issues do tester automaticamente)
□ 1.6 Documenter?
□ 1.7 Confirmar plano final com o usuário

🚫 NÃO EXECUTE NADA ATÉ O USUÁRIO CONFIRMAR

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

GATE 2 — EXECUÇÃO (após confirmação):
□ 2.1 Criar estrutura de pastas
□ 2.2 Copiar prompts, skills, hooks
□ 2.3 Gerar agents dinâmicos (pane-N, reviewer, tester, auditor, documenter)
□ 2.4 Copiar e configurar setup.sh, run.sh, clean-logs.sh (substituir placeholders)
□ 2.5 Git init + commit estado-limpo
□ 2.6 Rodar validate-orchestrator.sh
□ 2.7 Informar ao usuário como executar

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

⚠️ MODELO DOS AGENTS: Todos DEVEM usar "claude-opus-4-0-20250609"
⚠️ SETUP.SH: use templates/setup.sh. HAS_MONITOR=true SEMPRE.
⚠️ SKILLS: skill://.kiro/skills/<categoria>/*/SKILL.md. _shared em TODOS.
⚠️ AGENTS NÃO TÊM HOOKS — apenas o monitor tem hook.

⚠️ SEM DADOS MOCKADOS — Se o projeto usa API externa:
- Verificar API key no .env ANTES de tudo
- Se não tiver → PARAR, ensinar o usuário a obter, aguardar
- Testar com curl → só prosseguir com 200
- NUNCA deixar os devs trabalharem com dados falsos
EOF
