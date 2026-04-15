#!/bin/bash
# run.sh v5 — Orquestrador: grafo + reviewers + auditor + tester (F1-F4) + ciclos + documenter
# Gerado pelo Orchestrator. NÃO editar manualmente.
# EXECUTAR EM TERMINAL SEPARADO, FORA DO TMUX.

PROJECT_DIR="/home/iago/multi-agents-framework/projetos-teste/whisper-copilot"
TASKS_FILE="$PROJECT_DIR/orchestration/tasks.json"
SESSION="whisper-copilot"
TIMEOUT=9999
POLL=3
LOG="$PROJECT_DIR/orchestration/run.log"
STATE_FILE="$PROJECT_DIR/orchestration/run-state.json"
NUM_REVIEWERS=2
HAS_AUDITOR=false
HAS_TESTER=true
HAS_DOCUMENTER=false
HAS_MONITOR=true
MIN_WAIT=8
DOCS_DIR="$PROJECT_DIR/docs-whisper-copilot"

AUDITOR_DONE=false
echo "" > "$LOG"
: > "$PROJECT_DIR/orchestration/test-manifest-partial.jsonl"

if ! tmux has-session -t "$SESSION" 2>/dev/null; then
  echo "❌ Sessão '$SESSION' não existe. Rode setup.sh primeiro." | tee -a "$LOG"; exit 1
fi

PANE_COUNT=$(jq '.panes | length' "$TASKS_FILE")
TASK_COUNT=$(jq '.tarefas | length' "$TASKS_FILE")

# Calcular panes especiais
NEXT_SPECIAL=$((PANE_COUNT + NUM_REVIEWERS))
AUDITOR_PANE=-1
TESTER_PANE=-1
DOCUMENTER_PANE=-1
if [ "$HAS_AUDITOR" = true ]; then
  AUDITOR_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
if [ "$HAS_TESTER" = true ]; then
  TESTER_PANE=$NEXT_SPECIAL
  TESTER_E2E_PANE=$((NEXT_SPECIAL + 1))
  TESTER_VISUAL_PANE=$((NEXT_SPECIAL + 2))
  FIXER_PANE=$((NEXT_SPECIAL + 3))
  NEXT_SPECIAL=$((NEXT_SPECIAL + 4))
fi
if [ "$HAS_DOCUMENTER" = true ]; then
  DOCUMENTER_PANE=$NEXT_SPECIAL
  NEXT_SPECIAL=$((NEXT_SPECIAL + 1))
fi
MONITOR_PANE=-1
if [ "$HAS_MONITOR" = true ]; then
  MONITOR_PANE=$NEXT_SPECIAL
fi

# Reviewer panes (0-based tmux index)
declare -A REV_PANE REV_CURRENT REV_DISPATCH
for r in $(seq 1 "$NUM_REVIEWERS"); do
  REV_PANE[$r]=$((PANE_COUNT + r - 1))
  REV_CURRENT[$r]=""
  REV_DISPATCH[$r]=0
done

# --- Carregar tarefas ---
declare -A T_PANE T_PROMPT T_STATUS T_DEPS T_START T_END T_DIR
declare -A P_CURRENT P_NOME P_QUEUE
IDS=()

for i in $(seq 0 $((TASK_COUNT - 1))); do
  ID=$(jq -r ".tarefas[$i].id" "$TASKS_FILE")
  IDS+=("$ID")
  T_PANE[$ID]=$(jq -r ".tarefas[$i].pane" "$TASKS_FILE")
  T_PROMPT[$ID]=$(jq -r ".tarefas[$i].prompt" "$TASKS_FILE")
  T_STATUS[$ID]="pending"
  T_DEPS[$ID]=$(jq -r ".tarefas[$i].deps[]?" "$TASKS_FILE" 2>/dev/null | tr '\n' ' ')
  T_START[$ID]=0
  T_END[$ID]=0
  p="${T_PANE[$ID]}"
  T_DIR[$ID]=$(jq -r ".panes.\"$p\".dir" "$TASKS_FILE")
done

for p in $(seq 1 "$PANE_COUNT"); do
  P_NOME[$p]=$(jq -r ".panes.\"$p\".nome" "$TASKS_FILE")
  P_CURRENT[$p]=""
  P_QUEUE[$p]=""
  for ID in "${IDS[@]}"; do
    [ "${T_PANE[$ID]}" = "$p" ] && P_QUEUE[$p]="${P_QUEUE[$p]} $ID"
  done
  P_QUEUE[$p]=$(echo "${P_QUEUE[$p]}" | xargs)
done

# --- Review state ---
REVIEW_QUEUE=()
REVIEW_DONE_LIST=()

# --- Tester state ---
TESTER_PHASE=0
TESTER_DISPATCH_TIME=0
TESTER_E2E_DISPATCH_TIME=0
TESTER_VISUAL_DISPATCH_TIME=0
TESTER_E2E_DONE=false
TESTER_VISUAL_DONE=false

# --- Fixer state ---
FIXER_QUEUE=()
FIXER_CURRENT=""
FIXER_DISPATCH_TIME=0
FIXER_DONE=false
FIXER_FIXED=()

# --- Auditor state ---
AUDITOR_DISPATCH_TIME=0
AUDITOR_PHASE=""
AUDITOR_QUEUE=()        # manifests pendentes de envio
AUDITOR_SENT=()         # manifests já enviados
AUDITOR_CURRENT=""      # manifest sendo processado agora
mkdir -p "$PROJECT_DIR/orchestration/manifests"
rm -f "$PROJECT_DIR/orchestration/manifests/"T*.json  # limpar manifests de execuções anteriores

# --- Fix cycle state ---
declare -A FIX_START
FIX_DONE_COUNT=0
FIX_TOTAL=0

# --- Documenter state ---
DOC_DEV_DONE=false
DOC_REVIEW_DONE=false
DOC_TESTER_DONE=false
DOC_GERAL_DONE=false
DOC_CURRENT=""
DOC_DISPATCH_TIME=0
DOC_CTX_DEV_QUEUE=()
DOC_CTX_DEV_CURRENT=""
DOC_CTX_DEV_DISPATCH=0
DOC_CTX_REVIEW_QUEUE=()
DOC_CTX_REVIEW_CURRENT=""
DOC_CTX_REVIEW_DISPATCH=0

has_prompt() {
  tmux capture-pane -t "$SESSION:0.$1" -p 2>/dev/null | grep -v '^$' | tail -5 | grep -q '!>'
}

tmux_pane() {
  echo $(($1 - 1))
}

deps_ok() {
  local dep
  for dep in ${T_DEPS[$1]}; do
    [ "${T_STATUS[$dep]}" != "done" ] && return 1
  done
  return 0
}

safe_send() {
  local pane=$1 text=$2
  tmux send-keys -t "$SESSION:0.$pane" "$text" Enter
  sleep 0.5
  tmux send-keys -t "$SESSION:0.$pane" Enter
  sleep 2
  tmux send-keys -t "$SESSION:0.$pane" Enter
}

write_state() {
  local now=$(date +%s)
  local elapsed=$((now - T0))
  local tasks_json="["
  local first=true
  for ID in "${IDS[@]}"; do
    $first || tasks_json+=","
    first=false
    local running_secs=0
    if [ "${T_STATUS[$ID]}" = "running" ] && [ "${T_START[$ID]}" -gt 0 ]; then
      running_secs=$((now - ${T_START[$ID]}))
    elif [ "${T_STATUS[$ID]}" = "done" ] && [ "${T_START[$ID]}" -gt 0 ]; then
      running_secs=$(( ${T_END[$ID]} - ${T_START[$ID]} ))
    fi
    tasks_json+="{\"id\":\"$ID\",\"pane\":${T_PANE[$ID]},\"status\":\"${T_STATUS[$ID]}\",\"secs\":$running_secs}"
  done
  tasks_json+="]"

  local panes_json="["
  first=true
  for p in $(seq 1 "$PANE_COUNT"); do
    $first || panes_json+=","
    first=false
    local hp=false
    tp=$(tmux_pane "$p")
    has_prompt "$tp" && hp=true
    panes_json+="{\"pane\":$p,\"nome\":\"${P_NOME[$p]}\",\"current\":\"${P_CURRENT[$p]}\",\"has_prompt\":$hp}"
  done
  panes_json+="]"

  local revs_json="["
  first=true
  for r in $(seq 1 "$NUM_REVIEWERS"); do
    $first || revs_json+=","
    first=false
    local rhp=false
    has_prompt "${REV_PANE[$r]}" && rhp=true
    revs_json+="{\"r\":$r,\"current\":\"${REV_CURRENT[$r]}\",\"has_prompt\":$rhp}"
  done
  revs_json+="]"

  cat > "$STATE_FILE" <<STATEEOF
{"ts":$now,"elapsed":$elapsed,"tasks":$tasks_json,"panes":$panes_json,"reviewers":$revs_json,"review_queue":${#REVIEW_QUEUE[@]},"tester_phase":$TESTER_PHASE,"finished":false}
STATEEOF
}

show() {
  local elapsed=$1 done_n=0 run_n=0 rev_q=${#REVIEW_QUEUE[@]} rev_done=${#REVIEW_DONE_LIST[@]}
  for ID in "${IDS[@]}"; do
    [ "${T_STATUS[$ID]}" = "done" ] && done_n=$((done_n + 1))
    [[ "${T_STATUS[$ID]}" == "running" || "${T_STATUS[$ID]}" == "dispatched" ]] && run_n=$((run_n + 1))
  done

  printf "\033c"
  echo "╔══════════════════════════════════════════════════════════════════╗"
  printf "║  🔄 Orquestrador v6 (%d rev)  ⏱ %-5s                          ║\n" "$NUM_REVIEWERS" "${elapsed}s"
  printf "║  Dev: ✅ %d/%d  ⏳ %d  Review: ✅ %d 📝 %d fila  Tester: F%d    ║\n" "$done_n" "$TASK_COUNT" "$run_n" "$rev_done" "$rev_q" "$TESTER_PHASE"
  echo "╚══════════════════════════════════════════════════════════════════╝"
  echo ""

  echo "── DEV ──────────────────────────────────────────"
  for p in $(seq 1 "$PANE_COUNT"); do
    local curr="${P_CURRENT[$p]}"
    if [ -n "$curr" ]; then
      local start_ref=${T_START[$curr]:-${FIX_START[$p]:-0}}
      local dur=$(( start_ref > 0 ? $(date +%s) - start_ref : 0 ))
      printf "  Pane %d [%-8s] ⏳ %s (%ds)\n" "$p" "${P_NOME[$p]}" "$curr" "$dur"
    else
      printf "  Pane %d [%-8s] 💤\n" "$p" "${P_NOME[$p]}"
    fi
    for ID in ${P_QUEUE[$p]}; do
      local st="${T_STATUS[$ID]}"
      if [ "$st" = "done" ]; then
        printf "    ✅ %s %ds\n" "$ID" "$(( ${T_END[$ID]} - ${T_START[$ID]} ))"
      elif [ "$st" = "running" ]; then
        printf "    ⏳ %s %ds\n" "$ID" "$(( $(date +%s) - ${T_START[$ID]} ))"
      elif [ "$st" = "dispatched" ]; then
        printf "    🚀 %s\n" "$ID"
      elif deps_ok "$ID"; then
        printf "    🟡 %s\n" "$ID"
      else
        printf "    ⬜ %s ← %s\n" "$ID" "${T_DEPS[$ID]}"
      fi
    done
  done

  echo ""
  echo "── REVIEWERS ($NUM_REVIEWERS) ───────────────────────────"
  for r in $(seq 1 "$NUM_REVIEWERS"); do
    if [ -n "${REV_CURRENT[$r]}" ]; then
      local w=$(( $(date +%s) - ${REV_DISPATCH[$r]} ))
      printf "  R%d: ⏳ %s (%ds)\n" "$r" "${REV_CURRENT[$r]}" "$w"
    else
      printf "  R%d: 💤\n" "$r"
    fi
  done
  if [ ${#REVIEW_QUEUE[@]} -gt 0 ]; then
    printf "  Fila: %s\n" "${REVIEW_QUEUE[*]}"
  fi
  if [ ${#REVIEW_DONE_LIST[@]} -gt 0 ]; then
    printf "  Feitas: %s\n" "${REVIEW_DONE_LIST[*]}"
  fi

  if [ "$HAS_AUDITOR" = true ]; then
    echo ""
    echo "── AUDITOR ──────────────────────────────────────"
    sent_n=${#AUDITOR_SENT[@]}
    queue_n=${#AUDITOR_QUEUE[@]}
    if [ "$AUDITOR_DONE" = true ]; then
      echo "  ✅ Concluído ($sent_n manifests processados)"
    elif [ "${AUDITOR_PHASE:-}" = "verifying" ]; then
      echo "  ⏳ Verificando manifests finais..."
    elif [ -n "$AUDITOR_CURRENT" ]; then
      a_secs=$(( NOW - AUDITOR_DISPATCH_TIME ))
      echo "  ⏳ Processando ${AUDITOR_CURRENT} (${a_secs}s) — fila: $queue_n restantes — feitos: $sent_n"
    elif [ "$sent_n" -gt 0 ] || [ "$queue_n" -gt 0 ]; then
      echo "  ⏳ Aguardando próximo manifest — feitos: $sent_n fila: $queue_n"
    else
      echo "  💤 Aguardando primeiro manifest dos reviewers"
    fi
  fi

  if [ "$HAS_TESTER" = true ]; then
    echo ""
    echo "── TESTER ───────────────────────────────────────"
    case $TESTER_PHASE in
      0) echo "  💤 Aguardando auditor/reviews" ;;
      1)
        t_secs=$(( NOW - TESTER_DISPATCH_TIME ))
        echo "  ⏳ [tester] FASE 1 — integridade TypeScript (${t_secs}s)"
        ;;
      2)
        t_secs=$(( NOW - TESTER_DISPATCH_TIME ))
        echo "  ⏳ [tester] FASE 2 — testes de API curl (${t_secs}s)"
        ;;
      34)
        e2e_status="⏳"; vis_status="⏳"
        e2e_secs=$(( NOW - TESTER_E2E_DISPATCH_TIME ))
        vis_secs=$(( NOW - TESTER_VISUAL_DISPATCH_TIME ))
        [ "$TESTER_E2E_DONE" = true ] && e2e_status="✅" && e2e_secs=0
        [ "$TESTER_VISUAL_DONE" = true ] && vis_status="✅" && vis_secs=0
        echo "  ${e2e_status} [tester-e2e]    FASE 3 — E2E Playwright$([ "$TESTER_E2E_DONE" = false ] && echo " (${e2e_secs}s)")"
        echo "  ${vis_status} [tester-visual] FASE 4 — screenshots$([ "$TESTER_VISUAL_DONE" = false ] && echo " (${vis_secs}s)")"
        ;;
      5) echo "  ✅ Concluído" ;;
    esac
  fi

  if [ "$HAS_TESTER" = true ] && [ "$FIXER_DONE" = false ] && [ "$TESTER_PHASE" -eq 5 ]; then
    echo ""
    echo "── FIXER ────────────────────────────────────────"
    fixed_n=${#FIXER_FIXED[@]}
    queue_n=${#FIXER_QUEUE[@]}
    if [ "$FIXER_DONE" = true ]; then
      echo "  ✅ Concluído ($fixed_n issues corrigidos)"
    elif [ -n "$FIXER_CURRENT" ]; then
      f_secs=$(( NOW - FIXER_DISPATCH_TIME ))
      echo "  ⏳ Corrigindo $FIXER_CURRENT (${f_secs}s) — fila: $queue_n — feitos: $fixed_n"
    elif [ "$queue_n" -gt 0 ]; then
      echo "  ⏳ Aguardando — fila: $queue_n — feitos: $fixed_n"
    else
      echo "  💤 Aguardando issues do tester"
    fi
  fi

    if [ "$HAS_DOCUMENTER" = true ]; then
    echo ""
    echo "── DOCUMENTER ───────────────────────────────────"
    if [ -n "$DOC_CURRENT" ]; then
      echo "  📝 Documentando: $DOC_CURRENT"
    elif [ -n "$DOC_CTX_DEV_CURRENT" ]; then
      echo "  📖 Lendo código dev: $DOC_CTX_DEV_CURRENT"
    elif [ -n "$DOC_CTX_REVIEW_CURRENT" ]; then
      echo "  📖 Lendo review: $DOC_CTX_REVIEW_CURRENT"
    else
      echo "  💤 Idle"
    fi
    if [ ${#DOC_CTX_DEV_QUEUE[@]} -gt 0 ]; then
      printf "  📋 Fila dev: %s\n" "${DOC_CTX_DEV_QUEUE[*]}"
    fi
    printf "  Dev:"
    [ "$DOC_DEV_DONE" = true ] && printf " ✅ dev.md" || printf " aguardando"
    echo ""
    printf "  Reviews:"
    [ "$DOC_REVIEW_DONE" = true ] && printf " ✅ reviews.md" || printf " aguardando"
    echo ""
    printf "  Tester:"
    [ "$DOC_TESTER_DONE" = true ] && printf " ✅ testes.md" || printf " aguardando"
    echo ""
    printf "  Geral:"
    [ "$DOC_GERAL_DONE" = true ] && printf " ✅ README.md" || printf " aguardando"
    echo ""
  fi
}

echo "=== Orquestrador v5: $TASK_COUNT tarefas, $PANE_COUNT dev + $NUM_REVIEWERS reviewers, auditor=$HAS_AUDITOR, fixer=true ===" | tee -a "$LOG"
T0=$(date +%s)

# Disparar monitor automaticamente
if [ "$HAS_MONITOR" = true ] && [ "$MONITOR_PANE" -ge 0 ]; then
  sleep 3
  safe_send "$MONITOR_PANE" "Monitore o projeto em $PROJECT_DIR. Sessão tmux: $SESSION. $PANE_COUNT dev panes, $NUM_REVIEWERS reviewers, tester=$HAS_TESTER, documenter=$HAS_DOCUMENTER. Leia orchestration/tasks.json e orchestration/run-state.json. Comece o ciclo de monitoramento agora e NÃO pare até finished=true."
  echo "[0s] 👁️ Monitor disparado (pane $MONITOR_PANE)" | tee -a "$LOG"
fi

while true; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - T0))
  [ $ELAPSED -ge $TIMEOUT ] && echo "⚠️ TIMEOUT" | tee -a "$LOG" && break

  # --- Checar dev panes ---
  for p in $(seq 1 "$PANE_COUNT"); do
    CURR="${P_CURRENT[$p]}"
    [ -z "$CURR" ] && continue
    tp=$(tmux_pane "$p")
    if [ "${T_STATUS[$CURR]}" = "dispatched" ]; then
      if ! has_prompt "$tp"; then
        T_STATUS[$CURR]="running"
        echo "[${ELAPSED}s] 🔄 $CURR processando (pane $p)" | tee -a "$LOG"
      fi
    elif [ "${T_STATUS[$CURR]}" = "running" ]; then
      if has_prompt "$tp"; then
        T_STATUS[$CURR]="done"
        T_END[$CURR]=$NOW
        P_CURRENT[$p]=""
        dur=$(( ${T_END[$CURR]} - ${T_START[$CURR]} ))
        echo "[${ELAPSED}s] ✅ $CURR concluída (pane $p, ${dur}s)" | tee -a "$LOG"
        REVIEW_QUEUE+=("$CURR")
        [ "$HAS_DOCUMENTER" = true ] && DOC_CTX_DEV_QUEUE+=("$CURR")
      fi
    fi
  done

  # --- Disparar tarefas de dev ---
  for ID in "${IDS[@]}"; do
    if [ "${T_STATUS[$ID]}" = "pending" ]; then
      p="${T_PANE[$ID]}"
      if [ -z "${P_CURRENT[$p]}" ] && deps_ok "$ID"; then
        T_STATUS[$ID]="dispatched"
        T_START[$ID]=$NOW
        P_CURRENT[$p]="$ID"
        tp=$(tmux_pane "$p")
        safe_send "$tp" "${T_PROMPT[$ID]}"
        echo "[${ELAPSED}s] ✉ $ID → pane $p (${P_NOME[$p]})" | tee -a "$LOG"
      fi
    fi
  done

  # --- Checar reviewers ---
  for r in $(seq 1 "$NUM_REVIEWERS"); do
    if [ -n "${REV_CURRENT[$r]}" ]; then
      pane=${REV_PANE[$r]}
      waited=$(( NOW - ${REV_DISPATCH[$r]} ))
      if [ "$waited" -ge "$MIN_WAIT" ] && has_prompt "$pane"; then
        echo "[${ELAPSED}s] 📝 Review ${REV_CURRENT[$r]} concluída (R$r)" | tee -a "$LOG"
        REVIEW_DONE_LIST+=("${REV_CURRENT[$r]}")
        [ "$HAS_DOCUMENTER" = true ] && DOC_CTX_REVIEW_QUEUE+=("${REV_CURRENT[$r]}")
        REV_CURRENT[$r]=""
      fi
    fi
  done

  # Despachar reviews
  for r in $(seq 1 "$NUM_REVIEWERS"); do
    if [ -z "${REV_CURRENT[$r]}" ] && [ ${#REVIEW_QUEUE[@]} -gt 0 ]; then
      NEXT="${REVIEW_QUEUE[0]}"
      REVIEW_QUEUE=("${REVIEW_QUEUE[@]:1}")
      REV_CURRENT[$r]="$NEXT"
      REV_DISPATCH[$r]=$NOW
      pane=${REV_PANE[$r]}
      prompt="Review incremental da tarefa $NEXT. Revise os arquivos criados/modificados por esta tarefa: ${T_PROMPT[$NEXT]}. Corrija lint, formatação, tipagem fraca, nomes pouco claros. NÃO altere assinaturas de exports. APENAS execute, ZERO texto, sem resumo."
      safe_send "$pane" "$prompt"
      echo "[${ELAPSED}s] 📝 Review $NEXT → R$r" | tee -a "$LOG"
    fi
  done

  # --- Contar ---
  DONE_N=0
  for ID in "${IDS[@]}"; do [ "${T_STATUS[$ID]}" = "done" ] && DONE_N=$((DONE_N + 1)); done

  ALL_REVIEWS_DONE=true
  [ ${#REVIEW_QUEUE[@]} -gt 0 ] && ALL_REVIEWS_DONE=false
  for r in $(seq 1 "$NUM_REVIEWERS"); do
    [ -n "${REV_CURRENT[$r]}" ] && ALL_REVIEWS_DONE=false
  done

  # --- Auditor com fila (processa um manifest por vez conforme chegam) ---
  if [ "$HAS_AUDITOR" = true ] && [ "$AUDITOR_DONE" = false ]; then

    # Detectar novos manifests e adicionar à fila (excluindo current, sent e queued)
    for mf in "$PROJECT_DIR/orchestration/manifests/"T*.json; do
      [ -f "$mf" ] || continue
      task_id=$(basename "$mf" .json)
      already=false
      # Checar se é o atual
      [ "$task_id" = "$AUDITOR_CURRENT" ] && already=true
      # Checar se já foi enviado
      for sent in "${AUDITOR_SENT[@]:-}"; do [ "$sent" = "$task_id" ] && already=true && break; done
      # Checar se já está na fila
      for queued in "${AUDITOR_QUEUE[@]:-}"; do [ "$queued" = "$task_id" ] && already=true && break; done
      [ "$already" = false ] && AUDITOR_QUEUE+=("$task_id")
    done

    # Se auditor está livre e tem fila, despachar próximo manifest
    if [ -z "$AUDITOR_CURRENT" ] && [ "${AUDITOR_PHASE:-}" != "verifying" ] && [ "${#AUDITOR_QUEUE[@]}" -gt 0 ]; then
      AUDITOR_CURRENT="${AUDITOR_QUEUE[0]}"
      AUDITOR_QUEUE=("${AUDITOR_QUEUE[@]:1}")
      AUDITOR_DISPATCH_TIME=$NOW
      AUDITOR_PHASE="processing"
      mf_content=$(cat "$PROJECT_DIR/orchestration/manifests/${AUDITOR_CURRENT}.json" 2>/dev/null)
      total_sent=$(( ${#AUDITOR_SENT[@]} + 1 ))
      safe_send "$AUDITOR_PANE" "[MANIFEST ${AUDITOR_CURRENT}] Incorpore os dados abaixo no orchestration/test-manifest-visual.json (crie se não existir). Agrupe por rota, adicione elementos/interações/seletores. Dados: ${mf_content}. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 🔍 Auditor processando ${AUDITOR_CURRENT} ($total_sent/${TASK_COUNT})" | tee -a "$LOG"
    fi

    # Checar se auditor terminou o manifest atual
    if [ -n "$AUDITOR_CURRENT" ] && [ "${AUDITOR_PHASE:-}" = "processing" ]; then
      a_waited=$(( NOW - AUDITOR_DISPATCH_TIME ))
      if [ "$a_waited" -ge "$MIN_WAIT" ] && has_prompt "$AUDITOR_PANE"; then
        AUDITOR_SENT+=("$AUDITOR_CURRENT")
        echo "[${ELAPSED}s] 🔍 Auditor concluiu ${AUDITOR_CURRENT} (${#AUDITOR_SENT[@]}/${TASK_COUNT})" | tee -a "$LOG"
        AUDITOR_CURRENT=""
        AUDITOR_PHASE=""
      fi
    fi

    # [VERIFICAR] só quando: DEV terminou + reviews terminaram + fila vazia + auditor livre + tem manifests
    if [ "$DONE_N" -eq "$TASK_COUNT" ] \
      && [ "$ALL_REVIEWS_DONE" = true ] \
      && [ "${#AUDITOR_QUEUE[@]}" -eq 0 ] \
      && [ -z "$AUDITOR_CURRENT" ] \
      && [ "${AUDITOR_PHASE:-}" = "" ] \
      && [ "${#AUDITOR_SENT[@]}" -gt 0 ]; then
      AUDITOR_PHASE="verifying"
      AUDITOR_DISPATCH_TIME=$NOW
      safe_send "$AUDITOR_PANE" "[VERIFICAR] Todos os manifests foram incorporados (${#AUDITOR_SENT[@]} tasks). Verifique se orchestration/test-manifest-visual.json e test-manifest-code.json estão válidos e completos. Se ok, escreva orchestration/manifests/audit-done.json com {\"status\":\"ok\",\"count\":${#AUDITOR_SENT[@]}}. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 🔍 Auditor verificando (${#AUDITOR_SENT[@]} manifests processados)" | tee -a "$LOG"
    fi

    # Quando [VERIFICAR] terminar
    if [ "${AUDITOR_PHASE:-}" = "verifying" ]; then
      a_waited=$(( NOW - AUDITOR_DISPATCH_TIME ))
      if [ "$a_waited" -ge "$MIN_WAIT" ] && has_prompt "$AUDITOR_PANE"; then
        AUDITOR_DONE=true
        echo "[${ELAPSED}s] 🔍 Auditor concluído (${#AUDITOR_SENT[@]} manifests processados)" | tee -a "$LOG"
      fi
    fi
  fi
  # Se não tem auditor, marca como done pra não bloquear tester
  [ "$HAS_AUDITOR" = false ] && AUDITOR_DONE=true

  # --- Tester fases (ativa quando reviews + auditor terminaram) ---
  if [ "$HAS_TESTER" = true ]; then
    # FASE 1 — Integridade (só no ciclo 1)
    if [ "$DONE_N" -eq "$TASK_COUNT" ] && [ "$ALL_REVIEWS_DONE" = true ] && [ "$AUDITOR_DONE" = true ] && [ "$TESTER_PHASE" -eq 0 ]; then
      # FASE 1 sempre roda
        TESTER_PHASE=1
        TESTER_DISPATCH_TIME=$NOW
        safe_send "$TESTER_PANE" "[FASE-1] Leia os arquivos em $PROJECT_DIR/backend/src/ e $PROJECT_DIR/frontend/src/ pra entender o projeto. Depois rode 'cd $PROJECT_DIR/backend && npx tsc --noEmit' e 'cd $PROJECT_DIR/frontend && npx tsc --noEmit'. Verifique imports cruzados, rotas registradas no index.ts, endpoints do frontend vs backend. Se encontrar erros, corrija. APENAS execute, ZERO texto."
        echo "[${ELAPSED}s] 🧪 FASE 1 iniciada " | tee -a "$LOG"
    fi

    # Transições FASE 1 → 2 → (3 e 4 em paralelo)
    if [ "$TESTER_PHASE" -ge 1 ] && [ "$TESTER_PHASE" -le 2 ]; then
      t_waited=$(( NOW - TESTER_DISPATCH_TIME ))
      if [ "$t_waited" -ge "$MIN_WAIT" ] && has_prompt "$TESTER_PANE"; then
        echo "[${ELAPSED}s] 🧪 FASE $TESTER_PHASE concluída " | tee -a "$LOG"

        if [ "$TESTER_PHASE" -eq 1 ]; then
          TESTER_PHASE=2
          TESTER_DISPATCH_TIME=$NOW
          safe_send "$TESTER_PANE" "[FASE-2] Testes de API. Suba backend e frontend EXATAMENTE assim: 'tmux new-session -d -s servers' depois 'tmux send-keys -t servers:0 \"cd $PROJECT_DIR/backend && npx tsx src/index.ts\" Enter' depois 'tmux split-window -v -t servers:0' depois 'tmux send-keys -t servers:0.1 \"cd $PROJECT_DIR/frontend && npx vite --port 3000\" Enter'. Aguarde 5s. Teste TODOS os endpoints do orchestration/context.md com curl. PROIBIDO rodar tmux kill-server ou tmux kill-session sem -t servers. APENAS execute, ZERO texto."
          echo "[${ELAPSED}s] 🧪 FASE 2 iniciada" | tee -a "$LOG"

        elif [ "$TESTER_PHASE" -eq 2 ]; then
          # Disparar FASE 3 (tester-e2e) e FASE 4 (tester-visual) em paralelo
          TESTER_PHASE=34
          TESTER_E2E_DISPATCH_TIME=$NOW
          TESTER_VISUAL_DISPATCH_TIME=$NOW
          TESTER_E2E_DONE=false
          TESTER_VISUAL_DONE=false

          safe_send "$TESTER_E2E_PANE" "[FASE-3] Testes E2E com Playwright. Servidores já rodando em tmux session 'servers'. Crie testes em e2e/tests/ cobrindo navegação, CRUD de tarefas/projetos/categorias. Rode com 'cd $PROJECT_DIR/e2e && npx playwright test --project=chromium'. Se falhar, corrija. NÃO mate os servidores. APENAS execute, ZERO texto."
          safe_send "$TESTER_VISUAL_PANE" "[FASE-4] Análise visual. Servidores rodando em tmux session 'servers'. Leia orchestration/test-manifest-visual.json. Pra CADA elemento e CADA viewport: navegue, espere wait_ms, tire screenshot em orchestration/screenshots/. Depois leia CADA screenshot. Analise: elementos não renderizados, cores erradas, textos cortados, layouts quebrados. Gere orchestration/issues-visual.json e orchestration/issues-visual.md. Formato: {\"total\":N,\"critical\":N,\"medium\":N,\"low\":N,\"issues\":[{\"id\":\"ISS-001\",\"severity\":\"critical|medium|low\",\"domain\":\"frontend\",\"file\":\"...\",\"description\":\"...\",\"fix_hint\":\"...\",\"screenshot\":\"...\"}]}. NÃO mate os servidores. APENAS execute, ZERO texto."
          echo "[${ELAPSED}s] 🧪 FASE 3 (e2e) + FASE 4 (visual) iniciadas em paralelo" | tee -a "$LOG"
        fi
      fi
    fi

    # Monitorar FASE 3 e 4 paralelas
    if [ "$TESTER_PHASE" -eq 34 ]; then
      # Checar tester-e2e
      if [ "$TESTER_E2E_DONE" = false ]; then
        e2e_waited=$(( NOW - TESTER_E2E_DISPATCH_TIME ))
        if [ "$e2e_waited" -ge "$MIN_WAIT" ] && has_prompt "$TESTER_E2E_PANE"; then
          TESTER_E2E_DONE=true
          echo "[${ELAPSED}s] 🧪 FASE 3 (e2e) concluída" | tee -a "$LOG"
        fi
      fi
      # Checar tester-visual
      if [ "$TESTER_VISUAL_DONE" = false ]; then
        vis_waited=$(( NOW - TESTER_VISUAL_DISPATCH_TIME ))
        if [ "$vis_waited" -ge "$MIN_WAIT" ] && has_prompt "$TESTER_VISUAL_PANE"; then
          TESTER_VISUAL_DONE=true
          echo "[${ELAPSED}s] 🧪 FASE 4 (visual) concluída" | tee -a "$LOG"
        fi
      fi
      # Quando ambos terminarem, consolidar issues e decidir próximo passo
      if [ "$TESTER_E2E_DONE" = true ] && [ "$TESTER_VISUAL_DONE" = true ]; then
        # Matar servidores
        tmux kill-session -t servers 2>/dev/null || true
        # Consolidar issues-visual.json → issues.json
        if [ -f "$PROJECT_DIR/orchestration/issues-visual.json" ]; then
          cp "$PROJECT_DIR/orchestration/issues-visual.json" "$PROJECT_DIR/orchestration/issues.json"
          cp "$PROJECT_DIR/orchestration/issues-visual.md" "$PROJECT_DIR/orchestration/issues.md" 2>/dev/null || true
        fi
        FIXABLE=0
        if [ -f "$PROJECT_DIR/orchestration/issues.json" ]; then
          FIXABLE=$(jq -r '(.critical // 0) + (.medium // 0)' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null || echo "0")
          TOTAL_ISSUES=$(jq -r '.total // 0' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null || echo "0")
          echo "[${ELAPSED}s] 📋 Issues: $TOTAL_ISSUES total ($FIXABLE critical+medium)" | tee -a "$LOG"
        fi
        TESTER_PHASE=5
        echo "[${ELAPSED}s] 🧪 Tester CONCLUÍDO" | tee -a "$LOG"
        if [ "$FIXABLE" -gt 0 ]; then
          # Carregar issues na fila do fixer
          ISSUE_COUNT=$(jq -r '.issues | length' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null || echo "0")
          for idx in $(seq 0 $((ISSUE_COUNT - 1))); do
            iss_id=$(jq -r ".issues[$idx].id" "$PROJECT_DIR/orchestration/issues.json")
            FIXER_QUEUE+=("$iss_id")
          done
          echo "[${ELAPSED}s] 🔧 Fixer: $ISSUE_COUNT issues na fila" | tee -a "$LOG"
        else
          echo "[${ELAPSED}s] ✅ 0 issues — fixer não necessário" | tee -a "$LOG"
          FIXER_DONE=true
        fi
      fi
    fi
  fi

  # --- Fixer sequencial (despacha uma issue por vez) ---
  if [ "$HAS_TESTER" = true ] && [ "$TESTER_PHASE" -eq 5 ] && [ "$FIXER_DONE" = false ]; then

    # Se fixer está livre e tem fila, despachar próxima issue
    if [ -z "$FIXER_CURRENT" ] && [ "${#FIXER_QUEUE[@]}" -gt 0 ]; then
      FIXER_CURRENT="${FIXER_QUEUE[0]}"
      FIXER_QUEUE=("${FIXER_QUEUE[@]:1}")
      FIXER_DISPATCH_TIME=$NOW

      # Montar contexto das issues já corrigidas
      FIXED_CTX=""
      for fixed in "${FIXER_FIXED[@]:-}"; do
        [ -n "$fixed" ] && FIXED_CTX="$FIXED_CTX $fixed já foi corrigido."
      done

      # Ler dados da issue
      ISS_DESC=$(jq -r --arg id "$FIXER_CURRENT" '.issues[] | select(.id == $id) | .description' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null)
      ISS_FILE=$(jq -r --arg id "$FIXER_CURRENT" '.issues[] | select(.id == $id) | .file' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null)
      ISS_HINT=$(jq -r --arg id "$FIXER_CURRENT" '.issues[] | select(.id == $id) | .fix_hint' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null)
      ISS_SEV=$(jq -r --arg id "$FIXER_CURRENT" '.issues[] | select(.id == $id) | .severity' "$PROJECT_DIR/orchestration/issues.json" 2>/dev/null)

      fixed_n=${#FIXER_FIXED[@]}
      total_issues=$(( fixed_n + ${#FIXER_QUEUE[@]} + 1 ))

      safe_send "$FIXER_PANE" "[FIX $FIXER_CURRENT] ($ISS_SEV) Arquivo: $ISS_FILE. Problema: $ISS_DESC. Hint: $ISS_HINT.${FIXED_CTX} Corrija o problema. Depois rode: cd $PROJECT_DIR && npx tsc --noEmit 2>&1 | head -10. Depois suba servidor: tmux new-session -d -s fixserver && tmux send-keys -t fixserver "cd $PROJECT_DIR && npx next dev" Enter. Aguarde 15s. Tire screenshot com Playwright da página afetada e salve em orchestration/screenshots/fix-${FIXER_CURRENT}.png. Depois: tmux kill-session -t fixserver. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 🔧 Fixer: $FIXER_CURRENT ($((fixed_n + 1))/$total_issues) — $ISS_SEV — $ISS_FILE" | tee -a "$LOG"
    fi

    # Checar se fixer terminou a issue atual
    if [ -n "$FIXER_CURRENT" ]; then
      f_waited=$(( NOW - FIXER_DISPATCH_TIME ))
      if [ "$f_waited" -ge "$MIN_WAIT" ] && has_prompt "$FIXER_PANE"; then
        FIXER_FIXED+=("$FIXER_CURRENT")
        echo "[${ELAPSED}s] 🔧 Fixer: $FIXER_CURRENT corrigido (${#FIXER_FIXED[@]} feitos)" | tee -a "$LOG"
        FIXER_CURRENT=""
      fi
    fi

    # Quando fila vazia e fixer livre → concluído
    if [ "${#FIXER_QUEUE[@]}" -eq 0 ] && [ -z "$FIXER_CURRENT" ] && [ "${#FIXER_FIXED[@]}" -gt 0 ]; then
      FIXER_DONE=true
      echo "[${ELAPSED}s] 🔧 Fixer CONCLUÍDO (${#FIXER_FIXED[@]} issues corrigidos)" | tee -a "$LOG"
    fi
  fi
  # Se não tem tester ou não tem issues, fixer já está done
  [ "$HAS_TESTER" = false ] && FIXER_DONE=true

  # --- Documenter ---
  if [ "$HAS_DOCUMENTER" = true ]; then
    # Contexto dev (fila)
    if [ -n "$DOC_CTX_DEV_CURRENT" ] && [ -z "$DOC_CURRENT" ]; then
      dcd_waited=$(( NOW - DOC_CTX_DEV_DISPATCH ))
      if [ "$dcd_waited" -ge "$MIN_WAIT" ] && has_prompt "$DOCUMENTER_PANE"; then
        echo "[${ELAPSED}s] 📄 Contexto dev $DOC_CTX_DEV_CURRENT lido" | tee -a "$LOG"
        DOC_CTX_DEV_CURRENT=""
      fi
    fi
    if [ -z "$DOC_CTX_DEV_CURRENT" ] && [ -z "$DOC_CURRENT" ] && [ -z "$DOC_CTX_REVIEW_CURRENT" ] && [ ${#DOC_CTX_DEV_QUEUE[@]} -gt 0 ] && [ "$DOC_DEV_DONE" = false ]; then
      NEXT_DC="${DOC_CTX_DEV_QUEUE[0]}"
      DOC_CTX_DEV_QUEUE=("${DOC_CTX_DEV_QUEUE[@]:1}")
      DOC_CTX_DEV_CURRENT="$NEXT_DC"
      DOC_CTX_DEV_DISPATCH=$NOW
      dir="${T_DIR[$NEXT_DC]}"
      safe_send "$DOCUMENTER_PANE" "[CONTEXTO-DEV] Tarefa $NEXT_DC concluída (pane ${T_PANE[$NEXT_DC]}, dir: $dir, $(( ${T_END[$NEXT_DC]} - ${T_START[$NEXT_DC]} ))s). Abra e leia TODOS os arquivos em $PROJECT_DIR/$dir/src/ que foram criados por esta tarefa. Use a ferramenta de leitura. Diga apenas ok ao terminar."
      echo "[${ELAPSED}s] 📄 Contexto dev $NEXT_DC → documenter" | tee -a "$LOG"
    fi

    # DOC-DEV
    if [ "$DONE_N" -eq "$TASK_COUNT" ] && [ "$DOC_DEV_DONE" = false ] && [ -z "$DOC_CURRENT" ] && [ -z "$DOC_CTX_DEV_CURRENT" ] && [ -z "$DOC_CTX_REVIEW_CURRENT" ] && [ ${#DOC_CTX_DEV_QUEUE[@]} -eq 0 ]; then
      DOC_CURRENT="dev"
      DOC_DISPATCH_TIME=$NOW
      safe_send "$DOCUMENTER_PANE" "[DOC-DEV] Projeto em $PROJECT_DIR. Crie o arquivo $DOCS_DIR/dev.md com fs_write. Conteúdo: cabeçalho (projeto, stack, data), uma seção por pane (tarefas, arquivos criados, tempo, decisões técnicas), resumo final (tempo total, arquivos, linhas). Leia orchestration/run.log e os arquivos de código. OBRIGATÓRIO criar o arquivo com fs_write. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 📄 DOC-DEV iniciado" | tee -a "$LOG"
    fi

    # Contexto review (fila)
    if [ -n "$DOC_CTX_REVIEW_CURRENT" ] && [ -z "$DOC_CURRENT" ]; then
      dcr_waited=$(( NOW - DOC_CTX_REVIEW_DISPATCH ))
      if [ "$dcr_waited" -ge "$MIN_WAIT" ] && has_prompt "$DOCUMENTER_PANE"; then
        echo "[${ELAPSED}s] 📄 Contexto review $DOC_CTX_REVIEW_CURRENT lido" | tee -a "$LOG"
        DOC_CTX_REVIEW_CURRENT=""
      fi
    fi
    if [ -z "$DOC_CTX_REVIEW_CURRENT" ] && [ -z "$DOC_CTX_DEV_CURRENT" ] && [ -z "$DOC_CURRENT" ] && [ ${#DOC_CTX_REVIEW_QUEUE[@]} -gt 0 ] && [ "$DOC_REVIEW_DONE" = false ]; then
      NEXT_DR="${DOC_CTX_REVIEW_QUEUE[0]}"
      DOC_CTX_REVIEW_QUEUE=("${DOC_CTX_REVIEW_QUEUE[@]:1}")
      DOC_CTX_REVIEW_CURRENT="$NEXT_DR"
      DOC_CTX_REVIEW_DISPATCH=$NOW
      safe_send "$DOCUMENTER_PANE" "[CONTEXTO-REVIEW] Review da tarefa $NEXT_DR concluída por um reviewer. Abra e leia os arquivos que foram modificados pela tarefa $NEXT_DR em $PROJECT_DIR/. Use a ferramenta de leitura. Identifique mudanças. Diga apenas ok ao terminar."
      echo "[${ELAPSED}s] 📄 Contexto review $NEXT_DR → documenter" | tee -a "$LOG"
    fi

    # DOC-REVIEW
    if [ "$ALL_REVIEWS_DONE" = true ] && [ "$DOC_REVIEW_DONE" = false ] && [ "$DOC_DEV_DONE" = true ] && [ -z "$DOC_CURRENT" ] && [ -z "$DOC_CTX_REVIEW_CURRENT" ] && [ -z "$DOC_CTX_DEV_CURRENT" ] && [ ${#DOC_CTX_REVIEW_QUEUE[@]} -eq 0 ] && [ ${#DOC_CTX_DEV_QUEUE[@]} -eq 0 ]; then
      DOC_CURRENT="review"
      DOC_DISPATCH_TIME=$NOW
      safe_send "$DOCUMENTER_PANE" "[DOC-REVIEW] Projeto em $PROJECT_DIR. Leia os arquivos de código pra ver o estado atual após as reviews. Compare com o que você já conhece dos contextos. Crie o arquivo $DOCS_DIR/reviews.md com fs_write. Conteúdo: uma seção por reviewer (tarefas revisadas, problemas encontrados, correções), resumo final. OBRIGATÓRIO criar o arquivo com fs_write. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 📄 DOC-REVIEW iniciado" | tee -a "$LOG"
    fi

    # DOC-TESTER
    if [ "$HAS_TESTER" = true ] && [ "$DOC_REVIEW_DONE" = true ] && [ "$TESTER_PHASE" -eq 5 ] && [ "$DOC_TESTER_DONE" = false ] && [ -z "$DOC_CURRENT" ]; then
      DOC_CURRENT="tester"
      DOC_DISPATCH_TIME=$NOW
      bash "$PROJECT_DIR/clean-logs.sh" > /dev/null 2>&1
      safe_send "$DOCUMENTER_PANE" "[DOC-TESTER] Projeto em $PROJECT_DIR. Crie o arquivo $DOCS_DIR/testes.md com fs_write. Leia orchestration/logs/clean/pane-$TESTER_PANE.log (log do tester) e e2e/tests/ (testes criados). Documente: fase 1 (integridade), fase 2 (API), fase 3 (E2E). OBRIGATÓRIO criar o arquivo com fs_write. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 📄 DOC-TESTER iniciado" | tee -a "$LOG"
    fi

    # DOC-GERAL
    if [ "$DOC_TESTER_DONE" = true ] && [ "$DOC_GERAL_DONE" = false ] && [ -z "$DOC_CURRENT" ]; then
      DOC_CURRENT="geral"
      DOC_DISPATCH_TIME=$NOW
      safe_send "$DOCUMENTER_PANE" "[DOC-GERAL] Projeto em $PROJECT_DIR. Leia $DOCS_DIR/dev.md, $DOCS_DIR/reviews.md e $DOCS_DIR/testes.md. Crie o arquivo $DOCS_DIR/README.md com fs_write. Conteúdo: visão geral do projeto, stack, arquitetura, métricas, qualidade do código, conclusão. OBRIGATÓRIO criar o arquivo com fs_write. APENAS execute, ZERO texto."
      echo "[${ELAPSED}s] 📄 DOC-GERAL iniciado" | tee -a "$LOG"
    fi

    # DOC-REVIEW (sem tester — pula direto pra DOC-GERAL)
    if [ "$HAS_TESTER" = false ] && [ "$DOC_REVIEW_DONE" = true ] && [ "$DOC_TESTER_DONE" = false ] && [ -z "$DOC_CURRENT" ]; then
      DOC_TESTER_DONE=true  # skip
    fi

    # Checar conclusão do documenter
    if [ -n "$DOC_CURRENT" ]; then
      doc_waited=$(( NOW - DOC_DISPATCH_TIME ))
      if [ "$doc_waited" -ge "$MIN_WAIT" ] && has_prompt "$DOCUMENTER_PANE"; then
        echo "[${ELAPSED}s] 📄 DOC-$DOC_CURRENT concluído" | tee -a "$LOG"
        case "$DOC_CURRENT" in
          dev) DOC_DEV_DONE=true ;;
          review) DOC_REVIEW_DONE=true ;;
          tester) DOC_TESTER_DONE=true ;;
          geral) DOC_GERAL_DONE=true ;;
        esac
        DOC_CURRENT=""
      fi
    fi
  fi

  # --- Condição de término ---
  FINISHED=false
  if [ "$DONE_N" -eq "$TASK_COUNT" ] && [ "$ALL_REVIEWS_DONE" = true ] ; then
    if [ "$HAS_TESTER" = true ] && [ "$HAS_DOCUMENTER" = true ]; then
      [ "$TESTER_PHASE" -eq 5 ] && [ "$FIXER_DONE" = true ] && [ "$DOC_GERAL_DONE" = true ] && FINISHED=true
    elif [ "$HAS_TESTER" = true ]; then
      [ "$TESTER_PHASE" -eq 5 ] && FINISHED=true
    elif [ "$HAS_DOCUMENTER" = true ]; then
      [ "$DOC_GERAL_DONE" = true ] && FINISHED=true
    else
      FINISHED=true
    fi
  fi
  [ "$FINISHED" = true ] && break

  show "$ELAPSED"
  write_state
  sleep $POLL
done

TOTAL=$(($(date +%s) - T0))
echo "{\"ts\":$(date +%s),\"elapsed\":$TOTAL,\"finished\":true}" > "$STATE_FILE"
echo "" | tee -a "$LOG"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" | tee -a "$LOG"
echo "  ✅ CONCLUÍDO em ${TOTAL}s ($((TOTAL/60))m$((TOTAL%60))s)" | tee -a "$LOG"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" | tee -a "$LOG"

echo "" | tee -a "$LOG"
echo "=== Tempo por tarefa ===" | tee -a "$LOG"
for ID in "${IDS[@]}"; do
  [ "${T_START[$ID]}" -gt 0 ] && [ "${T_END[$ID]}" -gt 0 ] && \
    echo "  $ID (pane ${T_PANE[$ID]}): $(( ${T_END[$ID]} - ${T_START[$ID]} ))s" | tee -a "$LOG"
done

echo "" | tee -a "$LOG"
BC=$(find "$PROJECT_DIR/backend/src" -type f 2>/dev/null | wc -l)
FC=$(find "$PROJECT_DIR/frontend/src" -type f 2>/dev/null | wc -l)
if [ "$BC" -eq 0 ] && [ "$FC" -eq 0 ]; then
  FC=$(find "$PROJECT_DIR/app" "$PROJECT_DIR/components" "$PROJECT_DIR/lib" -type f 2>/dev/null | wc -l)
  echo "Arquivos: Next.js=$FC Total=$FC" | tee -a "$LOG"
else
  echo "Arquivos: Backend=$BC Frontend=$FC Total=$((BC+FC))" | tee -a "$LOG"
fi

# Dashboard final — fica na tela até Ctrl+C
while true; do
  show "$TOTAL"
  printf "\n╔══════════════════════════════════════════════════════════════════╗\n"
  printf "║  ✅ CONCLUÍDO em %ds (%dm%ds)  —  Ctrl+C pra sair              ║\n" "$TOTAL" "$((TOTAL/60))" "$((TOTAL%60))"
  printf "╚══════════════════════════════════════════════════════════════════╝\n"
  sleep 5
done
