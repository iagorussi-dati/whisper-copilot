#!/bin/bash
# setup.sh — Cria sessão tmux com panes de dev + reviewers + auditor + tester + documenter + monitor
# Gerado pelo Orchestrator. NÃO editar manualmente.
# O run.sh deve ser executado em um TERMINAL SEPARADO, fora do tmux.
set -euo pipefail

PROJECT_DIR="/home/iago/multi-agents-framework/projetos-teste/whisper-copilot"
TASKS_FILE="$PROJECT_DIR/orchestration/tasks.json"
SESSION="whisper-copilot"
INIT_TIMEOUT=120
NUM_REVIEWERS=2
HAS_AUDITOR=false    # true ou false
HAS_TESTER=true      # true ou false
HAS_DOCUMENTER=false  # true ou false
HAS_MONITOR=true    # true ou false

tmux kill-session -t "$SESSION" 2>/dev/null || true

PANE_COUNT=$(jq '.panes | length' "$TASKS_FILE")
EXTRA=0
[ "$HAS_AUDITOR" = true ] && EXTRA=$((EXTRA + 1))
[ "$HAS_TESTER" = true ] && EXTRA=$((EXTRA + 4))   # tester + tester-e2e + tester-visual + fixer   # tester + tester-e2e + tester-visual
[ "$HAS_DOCUMENTER" = true ] && EXTRA=$((EXTRA + 1))
[ "$HAS_MONITOR" = true ] && EXTRA=$((EXTRA + 1))
TOTAL_PANES=$((PANE_COUNT + NUM_REVIEWERS + EXTRA))
echo "=== Setup: $PANE_COUNT dev + $NUM_REVIEWERS reviewers + auditor=$HAS_AUDITOR + tester=$HAS_TESTER + documenter=$HAS_DOCUMENTER + monitor=$HAS_MONITOR ($TOTAL_PANES panes) ==="

# Criar sessão com o primeiro pane (pane 0)
tmux new-session -d -s "$SESSION" -x 350 -y 80

# Criar os panes restantes sequencialmente
for i in $(seq 1 $((TOTAL_PANES - 1))); do
  tmux split-window -t "$SESSION:0.0" 2>/dev/null || true
  tmux select-layout -t "$SESSION:0" tiled 2>/dev/null || true
done

# Layout final
tmux select-layout -t "$SESSION:0" tiled

# Verificar quantos panes foram criados
ACTUAL_PANES=$(tmux list-panes -t "$SESSION:0" | wc -l)
if [ "$ACTUAL_PANES" -ne "$TOTAL_PANES" ]; then
  echo "⚠️ ERRO: esperava $TOTAL_PANES panes, criou $ACTUAL_PANES"
  echo "   Verifique o tamanho do terminal (precisa de espaço suficiente)"
  exit 1
fi

# Logs
LOGDIR="$PROJECT_DIR/orchestration/logs"
mkdir -p "$LOGDIR"

# Dev panes (0..PANE_COUNT-1)
for i in $(seq 1 "$PANE_COUNT"); do
  NOME=$(jq -r ".panes.\"$i\".nome" "$TASKS_FILE")
  tmux send-keys -t "$SESSION:0.$((i-1))" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent pane-$i" Enter
  echo "  Pane $((i-1)) ($NOME): --agent pane-$i"
done

# Reviewers (PANE_COUNT..PANE_COUNT+NUM_REVIEWERS-1)
for r in $(seq 1 "$NUM_REVIEWERS"); do
  P=$((PANE_COUNT + r - 1))
  tmux send-keys -t "$SESSION:0.$P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent reviewer" Enter
  echo "  Pane $P (reviewer-$r): --agent reviewer"
done

# Panes especiais: auditor → tester → documenter → monitor
NEXT_P=$((PANE_COUNT + NUM_REVIEWERS))
if [ "$HAS_AUDITOR" = true ]; then
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent auditor" Enter
  echo "  Pane $NEXT_P (auditor): --agent auditor"
  NEXT_P=$((NEXT_P + 1))
fi
if [ "$HAS_TESTER" = true ]; then
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent tester" Enter
  echo "  Pane $NEXT_P (tester): --agent tester"
  NEXT_P=$((NEXT_P + 1))
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent tester-e2e" Enter
  echo "  Pane $NEXT_P (tester-e2e): --agent tester-e2e"
  NEXT_P=$((NEXT_P + 1))
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent tester-visual" Enter
  echo "  Pane $NEXT_P (tester-visual): --agent tester-visual"
  NEXT_P=$((NEXT_P + 1))
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent fixer" Enter
  echo "  Pane $NEXT_P (fixer): --agent fixer"
  NEXT_P=$((NEXT_P + 1))
fi
if [ "$HAS_DOCUMENTER" = true ]; then
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent documenter" Enter
  echo "  Pane $NEXT_P (documenter): --agent documenter"
  NEXT_P=$((NEXT_P + 1))
fi
if [ "$HAS_MONITOR" = true ]; then
  tmux send-keys -t "$SESSION:0.$NEXT_P" "cd $PROJECT_DIR && kiro-cli chat --trust-all-tools --legacy-ui --agent monitor" Enter
  echo "  Pane $NEXT_P (monitor): --agent monitor"
fi

# Ativar logs pra todos os panes
for i in $(seq 0 "$((TOTAL_PANES - 1))"); do
  tmux pipe-pane -t "$SESSION:0.$i" -o "cat >> $LOGDIR/pane-$i.log"
done
echo "  📝 Logs em $LOGDIR/"

echo ""
echo "Aguardando panes ficarem prontos..."
ELAPSED=0
declare -A READY
for i in $(seq 0 "$((TOTAL_PANES - 1))"); do READY[$i]=false; done

while [ $ELAPSED -lt $INIT_TIMEOUT ]; do
  ALL_READY=true
  for i in $(seq 0 "$((TOTAL_PANES - 1))"); do
    if [ "${READY[$i]}" = false ]; then
      if tmux capture-pane -t "$SESSION:0.$i" -p 2>/dev/null | grep -v '^$' | tail -1 | grep -q '!>'; then
        READY[$i]=true
        echo "  ✅ Pane $i pronto [${ELAPSED}s]"
      else
        ALL_READY=false
      fi
    fi
  done
  if [ "$ALL_READY" = true ]; then
    echo ""
    echo "=== Todos prontos! ==="
    echo "Ver:    tmux attach -t $SESSION"
    echo "Rodar:  bash $PROJECT_DIR/run.sh   (em outro terminal, FORA do tmux)"
    exit 0
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done

echo "⚠️ Timeout ($INIT_TIMEOUT s)"
exit 1
