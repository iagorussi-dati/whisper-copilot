#!/bin/bash
# validate-orchestrator.sh
# Valida que o orquestrador fez tudo que precisava antes da execução.

PROJECT_DIR="$1"

if [ -z "$PROJECT_DIR" ]; then
  echo "Uso: validate-orchestrator.sh <project-dir>"
  exit 1
fi

REPORT="$PROJECT_DIR/orchestration/validation.json"
echo '{"checks": [], "ready": true}' > "$REPORT"

add_check() {
  local name="$1" status="$2" message="$3"
  jq --arg n "$name" --arg s "$status" --arg m "$message" \
    '.checks += [{"name": $n, "status": $s, "message": $m}]' "$REPORT" > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
  [ "$status" = "fail" ] && jq '.ready = false' "$REPORT" > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
}

# --- setup.sh ---
if [ -f "$PROJECT_DIR/setup.sh" ]; then
  if grep -q '__' "$PROJECT_DIR/setup.sh"; then
    add_check "setup_sh" "fail" "setup.sh tem placeholders não substituídos"
  else
    add_check "setup_sh" "pass" "setup.sh ok"
  fi
else
  add_check "setup_sh" "fail" "setup.sh não encontrado"
fi

# --- run.sh ---
if [ -f "$PROJECT_DIR/run.sh" ]; then
  if grep -q '__' "$PROJECT_DIR/run.sh"; then
    add_check "run_sh" "fail" "run.sh tem placeholders não substituídos"
  else
    add_check "run_sh" "pass" "run.sh ok"
  fi
else
  add_check "run_sh" "fail" "run.sh não encontrado"
fi

# --- tasks.json ---
if [ -f "$PROJECT_DIR/orchestration/tasks.json" ]; then
  PANE_COUNT=$(jq '.panes | length' "$PROJECT_DIR/orchestration/tasks.json" 2>/dev/null || echo "0")
  add_check "tasks_json" "pass" "tasks.json ok ($PANE_COUNT panes)"
else
  add_check "tasks_json" "fail" "tasks.json não encontrado"
fi

# --- Dev agents ---
PANE_COUNT=${PANE_COUNT:-0}
MISSING_AGENTS=""
for i in $(seq 1 "$PANE_COUNT"); do
  [ ! -f "$PROJECT_DIR/.kiro/agents/pane-$i.json" ] && MISSING_AGENTS="$MISSING_AGENTS pane-$i"
done
if [ -z "$MISSING_AGENTS" ]; then
  add_check "dev_agents" "pass" "Todos os $PANE_COUNT dev agents gerados"
else
  add_check "dev_agents" "fail" "Agents faltando:$MISSING_AGENTS"
fi

# --- Reviewer agent ---
if [ -f "$PROJECT_DIR/.kiro/agents/reviewer.json" ]; then
  add_check "reviewer_agent" "pass" "reviewer.json ok"
else
  add_check "reviewer_agent" "fail" "reviewer.json não encontrado"
fi

# --- Tester agent (se setup.sh tem HAS_TESTER=true) ---
if grep -q 'HAS_TESTER=true' "$PROJECT_DIR/setup.sh" 2>/dev/null; then
  if [ -f "$PROJECT_DIR/.kiro/agents/tester.json" ]; then
    add_check "tester_agent" "pass" "tester.json ok"
  else
    add_check "tester_agent" "fail" "tester.json não encontrado (HAS_TESTER=true)"
  fi
fi

# --- Auditor agent (se setup.sh tem HAS_AUDITOR=true) ---
if grep -q 'HAS_AUDITOR=true' "$PROJECT_DIR/setup.sh" 2>/dev/null; then
  if [ -f "$PROJECT_DIR/.kiro/agents/auditor.json" ]; then
    add_check "auditor_agent" "pass" "auditor.json ok"
  else
    add_check "auditor_agent" "fail" "auditor.json não encontrado (HAS_AUDITOR=true)"
  fi
fi

# --- Prompts ---
MISSING_PROMPTS=""
[ ! -f "$PROJECT_DIR/.kiro/agents/prompts/dev.md" ] && MISSING_PROMPTS="$MISSING_PROMPTS dev.md"
[ ! -f "$PROJECT_DIR/.kiro/agents/prompts/reviewer.md" ] && MISSING_PROMPTS="$MISSING_PROMPTS reviewer.md"
if [ -z "$MISSING_PROMPTS" ]; then
  add_check "prompts" "pass" "Prompts base ok"
else
  add_check "prompts" "fail" "Prompts faltando:$MISSING_PROMPTS"
fi

# --- Skills ---
if [ -d "$PROJECT_DIR/.kiro/skills/_shared" ]; then
  add_check "skills" "pass" "Skills copiadas"
else
  add_check "skills" "fail" "Skills _shared não encontradas"
fi

# --- Deps ---
HAS_DEPS=true
for dir in "$PROJECT_DIR"/*/; do
  dirname=$(basename "$dir")
  [ "$dirname" = "orchestration" ] && continue
  [ "$dirname" = "e2e" ] && continue
  [ "$dirname" = "docs" ] && continue
  [ "$dirname" = ".kiro" ] && continue
  if [ -f "$dir/package.json" ] && [ ! -d "$dir/node_modules" ]; then
    HAS_DEPS=false
    add_check "deps_$dirname" "fail" "node_modules faltando em $dirname"
  fi
done
[ "$HAS_DEPS" = true ] && add_check "deps" "pass" "Dependências instaladas"

# --- Git ---
if [ -d "$PROJECT_DIR/.git" ]; then
  if git -C "$PROJECT_DIR" tag -l | grep -q 'estado-limpo'; then
    add_check "git" "pass" "Git init + tag estado-limpo ok"
  else
    add_check "git" "fail" "Tag estado-limpo não encontrada"
  fi
else
  add_check "git" "fail" "Git não inicializado"
fi

# --- Resultado ---
echo ""
echo "=== VALIDATION REPORT ==="
cat "$REPORT" | jq .
echo ""

READY=$(jq -r '.ready' "$REPORT")
if [ "$READY" = "true" ]; then
  echo "✅ Validação OK — projeto pronto pra execução"
else
  echo "❌ Validação FALHOU — corrigir antes de executar"
fi
