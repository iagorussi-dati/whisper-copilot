---
name: produto
description: Diretrizes gerais do produto e do sistema multi-agente.
---

# Diretrizes do Produto

## Sistema Multi-Agente

Este projeto utiliza um sistema de orquestração multi-agente com 2 agentes principais:

1. O **Spec** coleta requisitos, gera specs, design técnico, contratos entre módulos, context.md e tasks.json
2. O **Orquestrador** verifica pré-requisitos, pergunta ao usuário a configuração de agents, cria estrutura, instala dependências, gera agents dinâmicos por pane e dispara via tmux

Agentes de execução (gerados pelo Orquestrador):
- `pane-N` — agents dinâmicos com skills por domínio (backend, frontend, infra), um por pane tmux
- `reviewer` — code reviewer incremental (N instâncias, configurável pelo usuário)
- `auditor` — consolida manifests dos reviewers em test-manifest pro tester (opcional)
- `tester` — testa em 4 fases: integridade, API, E2E, screenshots visuais (opcional)
- `tester-e2e` — FASE 3 E2E em paralelo com tester-visual
- `tester-visual` — FASE 4 screenshots + análise visual → gera issues
- `fixer` — corrige issues do tester-visual sequencialmente, com screenshot de confirmação
- `documenter` — gera documentação técnica de cada fase (opcional)
- `monitor` — supervisiona todos os panes em loop, detecta travamentos, intervém

O `context.md` é o ponto de comunicação compartilhado.
O `tasks.json` é a fonte de verdade para tarefas e grafo de dependências.
O `validate-tasks.mjs` valida o grafo antes da execução.

## Fluxo

```
Usuário → Spec → Questions → Usuário responde → context.md + tasks.json (validado)
       → Orquestrador → Verifica pré-requisitos → Pergunta config ao usuário
       → Estrutura + Deps + Agents + Scripts → Disparo tmux por grafo
       → Dev panes executam tarefas → Reviewers revisam em paralelo
       → Auditor consolida manifests → test-manifest-visual.json
       → Documenter gera dev.md + reviews.md
       → Tester fase 1 (integridade) → fase 2 (API) → fase 3 (E2E) + fase 4 (screenshots) em paralelo
       → Fixer corrige issues sequencialmente
       → Documenter gera testes.md + README.md → Concluído
```

## Regras Globais

- Todo código segue Clean Code (skill obrigatória)
- Todo commit segue Conventional Commits (skill obrigatória)
- Cada agente trabalha APENAS na sua pasta designada
- Segurança é skill obrigatória
