#!/usr/bin/env node
/**
 * validate-tasks.mjs — Validador de tasks.json para orquestração tmux
 *
 * Valida que o tasks.json está correto e compatível com run.sh/setup.sh.
 * O agente spec DEVE rodar isso após gerar o tasks.json e corrigir erros.
 *
 * Uso: node validate-tasks.mjs <caminho-para-tasks.json>
 * Exit code: 0 = OK, 1 = erros encontrados
 */

import { readFileSync } from "fs";
import { resolve } from "path";

const file = process.argv[2];
if (!file) {
  console.error("Uso: node validate-tasks.mjs <tasks.json>");
  process.exit(1);
}

let data;
try {
  data = JSON.parse(readFileSync(resolve(file), "utf-8"));
} catch (e) {
  console.error(`❌ JSON inválido: ${e.message}`);
  process.exit(1);
}

const errors = [];
const warnings = [];
const err = (v, msg) => errors.push(`❌ [V${v}] ${msg}`);
const warn = (v, msg) => warnings.push(`⚠️  [V${v}] ${msg}`);

// --- Estrutura básica ---
if (!data.projeto || typeof data.projeto !== "string") err(0, "Campo 'projeto' ausente ou inválido");
if (!data.panes || typeof data.panes !== "object") {
  err(0, "Campo 'panes' ausente");
  printResult();
  process.exit(1);
}
if (!Array.isArray(data.tarefas) || data.tarefas.length === 0) {
  err(0, "Campo 'tarefas' ausente ou vazio");
  printResult();
  process.exit(1);
}

const paneIds = Object.keys(data.panes);
const tarefas = data.tarefas;
const ids = tarefas.map((t) => t.id);
const idSet = new Set(ids);
const taskById = {};
for (const t of tarefas) taskById[t.id] = t;

// --- V1: IDs únicos e sequenciais ---
const dupes = ids.filter((id, i) => ids.indexOf(id) !== i);
if (dupes.length) err(1, `IDs duplicados: ${dupes.join(", ")}`);

const idPattern = /^T(\d{3,})$/;
for (const t of tarefas) {
  if (!idPattern.test(t.id)) err(1, `ID '${t.id}' não segue formato TXXX`);
}

const nums = ids.map((id) => parseInt(id.replace("T", ""), 10)).sort((a, b) => a - b);
for (let i = 0; i < nums.length; i++) {
  if (nums[i] !== i + 1) {
    err(1, `IDs não são sequenciais — esperado T${String(i + 1).padStart(3, "0")}, encontrado T${String(nums[i]).padStart(3, "0")}`);
    break;
  }
}

// --- V2: Panes válidos ---
for (const t of tarefas) {
  if (!paneIds.includes(String(t.pane))) err(2, `${t.id} referencia pane ${t.pane} que não existe em 'panes'`);
}

for (const p of paneIds) {
  const pane = data.panes[p];
  if (!pane.nome || typeof pane.nome !== "string") err(2, `Pane ${p}: campo 'nome' ausente`);
  if (!pane.dir || typeof pane.dir !== "string") err(2, `Pane ${p}: campo 'dir' ausente`);
}

// Checar que nenhum pane ficou sem tarefas
for (const p of paneIds) {
  const count = tarefas.filter((t) => String(t.pane) === p).length;
  if (count === 0) warn(2, `Pane ${p} (${data.panes[p].nome}) não tem nenhuma tarefa atribuída`);
}

// --- V3: Dependências existem ---
for (const t of tarefas) {
  if (!Array.isArray(t.deps)) {
    err(3, `${t.id}: 'deps' não é array`);
    continue;
  }
  for (const dep of t.deps) {
    if (!idSet.has(dep)) err(3, `${t.id} depende de '${dep}' que não existe`);
  }
}

// --- V4: Sem auto-dependência ---
for (const t of tarefas) {
  if (t.deps && t.deps.includes(t.id)) err(4, `${t.id} depende de si mesmo`);
}

// --- V5: Sem ciclos (Kahn's algorithm) ---
const inDegree = {};
const adj = {};
for (const t of tarefas) {
  inDegree[t.id] = 0;
  adj[t.id] = [];
}
for (const t of tarefas) {
  for (const dep of t.deps || []) {
    if (adj[dep]) {
      adj[dep].push(t.id);
      inDegree[t.id]++;
    }
  }
}

const queue = [];
for (const id of ids) {
  if (inDegree[id] === 0) queue.push(id);
}

const sorted = [];
const inDegreeCopy = { ...inDegree };
const queueCopy = [...queue];
while (queueCopy.length) {
  const node = queueCopy.shift();
  sorted.push(node);
  for (const next of adj[node]) {
    inDegreeCopy[next]--;
    if (inDegreeCopy[next] === 0) queueCopy.push(next);
  }
}

if (sorted.length !== ids.length) {
  const stuck = ids.filter((id) => !sorted.includes(id));
  err(5, `Ciclo detectado! Tarefas envolvidas: ${stuck.join(", ")}`);

  // Identificar o ciclo
  const visited = new Set();
  const path = [];
  const findCycle = (node) => {
    if (path.includes(node)) return [...path.slice(path.indexOf(node)), node];
    if (visited.has(node)) return null;
    visited.add(node);
    path.push(node);
    for (const next of adj[node]) {
      const c = findCycle(next);
      if (c) return c;
    }
    path.pop();
    return null;
  };

  for (const s of stuck) {
    visited.clear();
    path.length = 0;
    const cycle = findCycle(s);
    if (cycle) {
      err(5, `Ciclo: ${cycle.join(" → ")}`);
      break;
    }
  }
}

// --- Calcular alcançabilidade transitiva (usado por V6, V7, V9) ---
const canReach = {};
for (const id of ids) canReach[id] = new Set();

for (let i = sorted.length - 1; i >= 0; i--) {
  const node = sorted[i];
  for (const next of adj[node]) {
    canReach[node].add(next);
    for (const r of canReach[next]) canReach[node].add(r);
  }
}

// --- Agrupar tarefas por pane ---
const paneOrder = {};
for (let i = 0; i < tarefas.length; i++) {
  const t = tarefas[i];
  const p = String(t.pane);
  if (!paneOrder[p]) paneOrder[p] = [];
  paneOrder[p].push({ id: t.id, index: i });
}

// --- V6: Ordem dentro do pane ---
for (const t of tarefas) {
  for (const dep of t.deps || []) {
    const depTask = taskById[dep];
    if (!depTask || String(depTask.pane) !== String(t.pane)) continue;
    const depIdx = tarefas.indexOf(depTask);
    const tIdx = tarefas.indexOf(t);
    if (depIdx > tIdx) {
      err(6, `${t.id} depende de ${dep} (mesmo pane ${t.pane}), mas ${dep} aparece DEPOIS na lista de tarefas`);
    }
  }
}

// --- V7: Sem tarefas paralelas no mesmo pane ---
// Duas tarefas no mesmo pane que ficam elegíveis ao mesmo tempo = warning
// (o run.sh lida com isso pegando a primeira, mas é ineficiente)
for (const pane of Object.keys(paneOrder)) {
  const tasks = paneOrder[pane];
  for (let i = 0; i < tasks.length; i++) {
    for (let j = i + 1; j < tasks.length; j++) {
      const a = tasks[i].id;
      const b = tasks[j].id;
      const aReachesB = canReach[a]?.has(b);
      const bReachesA = canReach[b]?.has(a);
      if (!aReachesB && !bReachesA) {
        warn(7, `${a} e ${b} (pane ${pane}) não têm dependência entre si — a segunda vai esperar a primeira terminar no pane. Considere adicionar dependência ou mover para outro pane`);
      }
    }
  }
}

// --- V8: Primeira tarefa de cada pane lê context.md ---
for (const pane of Object.keys(paneOrder)) {
  const first = paneOrder[pane][0];
  const t = taskById[first.id];
  if (!t.prompt.includes("context.md")) {
    err(8, `${t.id} é a primeira tarefa do pane ${pane} mas não referencia context.md no prompt`);
  }
}

// --- V9: Consistência cross-pane ---
// Se uma tarefa tem dep de outro pane, ok. Mas se NÃO tem dep e o prompt
// referencia explicitamente um arquivo com caminho que outra tarefa de outro pane cria,
// isso é um problema real.
// Abordagem: checar apenas deps declaradas vs pane de origem
for (const t of tarefas) {
  for (const dep of t.deps || []) {
    const depTask = taskById[dep];
    if (!depTask) continue;
    // Cross-pane dep é válida, apenas verificar que faz sentido
    if (String(depTask.pane) !== String(t.pane)) {
      // OK — dependência cross-pane explícita, é o que queremos
    }
  }
}

// Checar o inverso: prompt menciona "que o outro agente criou" ou "que já existe" sem dep cross-pane
const crossHints = [
  /que o outro agente criou/i,
  /que já est[aá] em/i,
  /já estão em/i,
  /que foram criados? por/i,
];

for (const t of tarefas) {
  for (const hint of crossHints) {
    if (!hint.test(t.prompt)) continue;
    // Prompt sugere dependência de outro pane — checar se tem pelo menos uma dep cross-pane
    const hasCrossDep = (t.deps || []).some((dep) => {
      const dt = taskById[dep];
      return dt && String(dt.pane) !== String(t.pane);
    });
    if (!hasCrossDep) {
      warn(9, `${t.id} (pane ${t.pane}) prompt sugere uso de artefato de outro pane ("${hint.source.slice(0, 30)}...") mas não tem dependência cross-pane`);
    }
  }
}

// --- V10: Prompt não vazio e tamanho razoável ---
for (const t of tarefas) {
  if (!t.prompt || typeof t.prompt !== "string") {
    err(10, `${t.id}: prompt ausente`);
  } else if (t.prompt.length < 50) {
    warn(10, `${t.id}: prompt muito curto (${t.prompt.length} chars)`);
  }
}

// --- Resultado ---
printResult();
process.exit(errors.length > 0 ? 1 : 0);

function printResult() {
  console.log("");
  console.log("╔══════════════════════════════════════════════════════════════╗");
  console.log("║  🔍 Validador de tasks.json — Orquestração tmux            ║");
  console.log("╚══════════════════════════════════════════════════════════════╝");
  console.log("");
  console.log(`📁 Arquivo: ${file}`);
  console.log(`📋 Projeto: ${data?.projeto || "?"}`);
  console.log(`🔢 Tarefas: ${tarefas?.length || 0}`);
  console.log(`📺 Panes: ${paneIds?.length || 0}`);
  console.log("");

  if (sorted.length === ids.length) {
    console.log(`📊 Ordem topológica: ${sorted.join(" → ")}`);

    // Calcular waves
    const wave = {};
    for (const id of sorted) {
      const depWaves = (taskById[id]?.deps || []).map((d) => wave[d] || 0);
      wave[id] = depWaves.length ? Math.max(...depWaves) + 1 : 1;
    }
    const maxWave = Math.max(...Object.values(wave));
    console.log(`🌊 Waves: ${maxWave}`);
    for (let w = 1; w <= maxWave; w++) {
      const inWave = Object.entries(wave)
        .filter(([, v]) => v === w)
        .map(([k]) => k);
      console.log(`   Wave ${w}: [${inWave.join(", ")}]`);
    }
    console.log("");

    console.log("📺 Distribuição por pane:");
    for (const p of paneIds) {
      const tasks = paneOrder[p]?.map((x) => x.id) || [];
      console.log(`   Pane ${p} (${data.panes[p].nome}): ${tasks.join(" → ")} (${tasks.length} tarefas)`);
    }
    console.log("");
  }

  if (errors.length === 0 && warnings.length === 0) {
    console.log("✅ Todas as validações passaram! Pronto para execução.");
    console.log("");
    return;
  }

  if (warnings.length) {
    console.log(`⚠️  ${warnings.length} aviso(s):`);
    for (const w of warnings) console.log(`   ${w}`);
    console.log("");
  }

  if (errors.length) {
    console.log(`❌ ${errors.length} erro(s) — CORRIGIR antes de executar:`);
    for (const e of errors) console.log(`   ${e}`);
    console.log("");
  } else {
    console.log("✅ Sem erros. Avisos são opcionais mas recomendados de resolver.");
    console.log("");
  }
}
