#!/bin/bash
# test-run-logic.sh — Testa a lógica do run.sh v5 sem tmux
# Verifica: placeholders, parsing de issues.json, cálculo de panes, ciclos

set -euo pipefail

PASS=0
FAIL=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  ✅ $name"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $name (esperado: '$expected', obtido: '$actual')"
    FAIL=$((FAIL + 1))
  fi
}

TEMPLATES="$(cd "$(dirname "$0")/../../.." && pwd)/templates"
TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

echo "=== Teste 1: Placeholders do setup.sh ==="
cp "$TEMPLATES/setup.sh" "$TMPDIR/setup.sh"
PLACEHOLDERS=$(grep -o '__[A-Z_]*__' "$TMPDIR/setup.sh" | sort -u | tr '\n' ' ')
check "HAS_AUDITOR presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'HAS_AUDITOR' && echo true || echo false)"
check "HAS_TESTER presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'HAS_TESTER' && echo true || echo false)"
check "HAS_MONITOR presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'HAS_MONITOR' && echo true || echo false)"
check "NUM_REVIEWERS presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'NUM_REVIEWERS' && echo true || echo false)"

echo ""
echo "=== Teste 2: Placeholders do run.sh ==="
cp "$TEMPLATES/run.sh" "$TMPDIR/run.sh"
PLACEHOLDERS=$(grep -o '__[A-Z_]*__' "$TMPDIR/run.sh" | sort -u | tr '\n' ' ')
check "HAS_AUDITOR presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'HAS_AUDITOR' && echo true || echo false)"
check "MAX_CYCLES presente" "true" "$(echo "$PLACEHOLDERS" | grep -q 'MAX_CYCLES' && echo true || echo false)"

echo ""
echo "=== Teste 3: Substituição de placeholders ==="
sed -i "s|__PROJECT_DIR__|/tmp/test-project|g" "$TMPDIR/run.sh"
sed -i "s|__SESSION__|test-session|g" "$TMPDIR/run.sh"
sed -i "s|__NUM_REVIEWERS__|2|g" "$TMPDIR/run.sh"
sed -i "s|__HAS_AUDITOR__|true|g" "$TMPDIR/run.sh"
sed -i "s|__HAS_TESTER__|true|g" "$TMPDIR/run.sh"
sed -i "s|__HAS_DOCUMENTER__|false|g" "$TMPDIR/run.sh"
sed -i "s|__HAS_MONITOR__|true|g" "$TMPDIR/run.sh"
sed -i "s|__MAX_CYCLES__|2|g" "$TMPDIR/run.sh"
sed -i "s|__DOCS_DIR__|docs-test|g" "$TMPDIR/run.sh"

REMAINING=$(grep -c '__[A-Z_]*__' "$TMPDIR/run.sh" || true)
check "0 placeholders restantes" "0" "$REMAINING"

echo ""
echo "=== Teste 4: Sintaxe bash após substituição ==="
bash -n "$TMPDIR/run.sh" 2>/dev/null && check "Sintaxe válida" "true" "true" || check "Sintaxe válida" "true" "false"

echo ""
echo "=== Teste 5: Parsing de issues.json ==="
mkdir -p "$TMPDIR/orchestration"
cat > "$TMPDIR/orchestration/issues.json" <<'ISSUES'
{
  "cycle": 1,
  "total": 3,
  "critical": 1,
  "medium": 1,
  "low": 1,
  "issues": [
    {"id": "ISS-001", "severity": "critical", "domain": "frontend", "file": "src/components/Globe.tsx", "description": "Globo não renderiza", "fix_hint": "onGlobeReady não dispara", "screenshot": "home-globe.png"},
    {"id": "ISS-002", "severity": "medium", "domain": "backend", "file": "src/routes/matches.ts", "description": "Endpoint retorna 500", "fix_hint": "falta try/catch", "screenshot": ""},
    {"id": "ISS-003", "severity": "low", "domain": "frontend", "file": "src/utils.ts", "description": "Bandeira faltando", "fix_hint": "getFlagEmoji", "screenshot": ""}
  ]
}
ISSUES

CRITICAL=$(jq -r '.critical // 0' "$TMPDIR/orchestration/issues.json")
check "Critical count" "1" "$CRITICAL"

TOTAL=$(jq -r '.total // 0' "$TMPDIR/orchestration/issues.json")
check "Total count" "3" "$TOTAL"

# Simular agrupamento por domínio (como o run.sh faz)
FRONTEND_ISSUES=$(jq -r '[.issues[] | select(.domain == "frontend")] | length' "$TMPDIR/orchestration/issues.json")
check "Frontend issues" "2" "$FRONTEND_ISSUES"

BACKEND_ISSUES=$(jq -r '[.issues[] | select(.domain == "backend")] | length' "$TMPDIR/orchestration/issues.json")
check "Backend issues" "1" "$BACKEND_ISSUES"

# Simular geração de prompt de fix
FRONTEND_FIX=$(jq -r '[.issues[] | select(.domain == "frontend") | "- \(.id): \(.description) (\(.file)) — hint: \(.fix_hint)"] | join("\n")' "$TMPDIR/orchestration/issues.json")
check "Fix prompt gerado" "true" "$([ -n "$FRONTEND_FIX" ] && echo true || echo false)"
echo "    Prompt: $FRONTEND_FIX"

echo ""
echo "=== Teste 6: Cálculo de panes especiais ==="
# Simular o cálculo do run.sh
PANE_COUNT=3
NUM_REVIEWERS=2
HAS_AUDITOR=true
HAS_TESTER=true
HAS_DOCUMENTER=false
HAS_MONITOR=true

NEXT_SPECIAL=$((PANE_COUNT + NUM_REVIEWERS))
AUDITOR_PANE=-1
TESTER_PANE=-1
DOCUMENTER_PANE=-1
MONITOR_PANE=-1

if [ "$HAS_AUDITOR" = true ]; then
  AUDITOR_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
if [ "$HAS_TESTER" = true ]; then
  TESTER_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
if [ "$HAS_DOCUMENTER" = true ]; then
  DOCUMENTER_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
if [ "$HAS_MONITOR" = true ]; then
  MONITOR_PANE=$NEXT_SPECIAL
fi

check "Auditor pane" "5" "$AUDITOR_PANE"
check "Tester pane" "6" "$TESTER_PANE"
check "Documenter pane" "-1" "$DOCUMENTER_PANE"
check "Monitor pane" "7" "$MONITOR_PANE"

echo ""
echo "=== Teste 7: Sem auditor (spec simples) ==="
HAS_AUDITOR=false
MAX_CYCLES=1
NEXT_SPECIAL=$((PANE_COUNT + NUM_REVIEWERS))
AUDITOR_PANE=-1
TESTER_PANE=-1

if [ "$HAS_AUDITOR" = true ]; then
  AUDITOR_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
if [ "$HAS_TESTER" = true ]; then
  TESTER_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi

check "Auditor pane (desabilitado)" "-1" "$AUDITOR_PANE"
check "Tester pane (sem auditor)" "5" "$TESTER_PANE"

echo ""
echo "=== Teste 8: Setup.sh com auditor ==="
cp "$TEMPLATES/setup.sh" "$TMPDIR/setup-test.sh"
sed -i "s|__HAS_AUDITOR__|true|g" "$TMPDIR/setup-test.sh"
sed -i "s|__HAS_TESTER__|true|g" "$TMPDIR/setup-test.sh"
sed -i "s|__HAS_DOCUMENTER__|false|g" "$TMPDIR/setup-test.sh"
sed -i "s|__HAS_MONITOR__|true|g" "$TMPDIR/setup-test.sh"
sed -i "s|__NUM_REVIEWERS__|2|g" "$TMPDIR/setup-test.sh"
sed -i "s|__PROJECT_DIR__|/tmp/test|g" "$TMPDIR/setup-test.sh"
sed -i "s|__SESSION__|test|g" "$TMPDIR/setup-test.sh"
bash -n "$TMPDIR/setup-test.sh" 2>/dev/null && check "Setup.sh sintaxe (com auditor)" "true" "true" || check "Setup.sh sintaxe (com auditor)" "true" "false"

# Verificar que o auditor aparece antes do tester no script
AUDITOR_LINE=$(grep -n 'agent auditor' "$TMPDIR/setup-test.sh" | head -1 | cut -d: -f1)
TESTER_LINE=$(grep -n 'agent tester' "$TMPDIR/setup-test.sh" | head -1 | cut -d: -f1)
if [ -n "$AUDITOR_LINE" ] && [ -n "$TESTER_LINE" ] && [ "$AUDITOR_LINE" -lt "$TESTER_LINE" ]; then
  check "Auditor antes do tester no setup.sh" "true" "true"
else
  check "Auditor antes do tester no setup.sh" "true" "false"
fi

echo ""
echo "=== Teste 9: issues.json vazio (0 issues) ==="
cat > "$TMPDIR/orchestration/issues-empty.json" <<'ISSUES'
{"cycle": 1, "total": 0, "critical": 0, "medium": 0, "low": 0, "issues": []}
ISSUES
CRITICAL=$(jq -r '.critical // 0' "$TMPDIR/orchestration/issues-empty.json")
check "0 critical → sem ciclo de fix" "0" "$CRITICAL"

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Resultado: $PASS passed, $FAIL failed"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
