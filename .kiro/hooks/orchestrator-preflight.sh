#!/bin/bash
# hooks/orchestrator-preflight.sh
# Roda ANTES do orquestrador agir. Gera preflight.json com status de cada check.

PROJECT_DIR="$1"

if [ -z "$PROJECT_DIR" ]; then
  echo "Uso: orchestrator-preflight.sh <project-dir>"
  exit 1
fi

ORCH_DIR="$PROJECT_DIR/orchestration"
REPORT="$ORCH_DIR/preflight.json"

mkdir -p "$ORCH_DIR"
echo '{"checks": [], "ready": true}' > "$REPORT"

add_check() {
  local name="$1"
  local status="$2"
  local message="$3"

  jq --arg n "$name" --arg s "$status" --arg m "$message" \
    '.checks += [{"name": $n, "status": $s, "message": $m}]' "$REPORT" > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"

  if [ "$status" = "fail" ]; then
    jq '.ready = false' "$REPORT" > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
  fi
}

# --- Check 1: Spec existe ---
if [ -f "$ORCH_DIR/context.md" ] && [ -f "$ORCH_DIR/tasks.json" ]; then
  add_check "spec_exists" "pass" "context.md e tasks.json encontrados"
else
  add_check "spec_exists" "fail" "Spec não encontrado. Execute o Spec primeiro."
fi

# --- Check 2: É Spec Pro? ---
IS_SPEC_PRO=false
if [ -f "$ORCH_DIR/integrations.md" ] && [ -f "$ORCH_DIR/.env.example" ] && [ -f "$ORCH_DIR/credentials.md" ]; then
  IS_SPEC_PRO=true
  add_check "spec_pro" "pass" "Projeto Spec Pro detectado (integrations.md, .env.example, credentials.md)"
else
  add_check "spec_pro" "pass" "Projeto padrão (não Spec Pro)"
fi

# --- Check 3: .env (só se Spec Pro) ---
if [ "$IS_SPEC_PRO" = true ]; then
  if [ -f "$PROJECT_DIR/.env" ]; then
    PLACEHOLDERS=$(grep -cE 'XXXX|your-.*-here|sk_test_X|PLACEHOLDER' "$PROJECT_DIR/.env" 2>/dev/null || true)
    PLACEHOLDERS=${PLACEHOLDERS:-0}
    if [ "$PLACEHOLDERS" -gt 0 ] 2>/dev/null; then
      add_check "env_file" "fail" ".env existe mas tem $PLACEHOLDERS placeholders não preenchidos"
    else
      add_check "env_file" "pass" ".env existe e preenchido"
    fi
  else
    add_check "env_file" "fail" ".env não encontrado. Copie de orchestration/.env.example e preencha."
  fi
fi

# --- Check 4: Dependências instaladas ---
HAS_DEPS=true
for dir in "$PROJECT_DIR"/*/; do
  if [ -f "$dir/package.json" ] && [ ! -d "$dir/node_modules" ]; then
    HAS_DEPS=false
    add_check "deps_installed" "fail" "node_modules faltando em $(basename "$dir")"
  fi
done
[ "$HAS_DEPS" = true ] && add_check "deps_installed" "pass" "Dependências instaladas"

# --- Check 5: tasks.json válido ---
if [ -f "$ORCH_DIR/tasks.json" ]; then
  if jq empty "$ORCH_DIR/tasks.json" 2>/dev/null; then
    TASK_COUNT=$(jq '.tarefas | length' "$ORCH_DIR/tasks.json" 2>/dev/null || echo "0")
    PANE_COUNT=$(jq '.panes | length' "$ORCH_DIR/tasks.json" 2>/dev/null || echo "0")
    add_check "tasks_valid" "pass" "tasks.json válido ($TASK_COUNT tarefas, $PANE_COUNT panes)"
  else
    add_check "tasks_valid" "fail" "tasks.json inválido (JSON malformado)"
  fi
fi

# --- Resultado ---
echo ""
echo "=== PREFLIGHT REPORT ==="
cat "$REPORT" | jq .
echo ""

READY=$(jq -r '.ready' "$REPORT")
if [ "$READY" = "true" ]; then
  echo "✅ Preflight OK — orquestrador pode prosseguir"
else
  echo "❌ Preflight FALHOU — resolver issues antes de continuar"
fi
