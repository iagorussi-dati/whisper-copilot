---
name: orquestracao
description: Diretrizes de orquestração do sistema multi-agente.
---

# Diretrizes de Orquestração

## Estrutura de Pastas do Projeto

```
<raiz>/
├── frontend/          ← dev-front trabalha aqui
├── backend/           ← dev-back trabalha aqui
├── infra/             ← dev-infra trabalha aqui
├── docs/              ← gerado na finalização
├── specs/             ← Especificações (gerenciado pelo Analista/Designer)
│   └── <feature>/
│       ├── requirements.md
│       ├── questions.md
│       ├── assumptions.md
│       └── design.md
└── .kiro/
    ├── agents/
    ├── skills/
    │   └── _shared/
    │       └── analyze-dependencies.mjs  ← script de análise de grafo
    ├── steering/
    └── orchestration/
        ├── context.md
        └── tasks.json  ← inclui waves, caminho_critico, makespan
```

## Modelo de Agentes

Existem agentes pré-definidos por domínio. O Orquestrador NÃO cria agentes novos — ele dispara N instâncias do mesmo agente via subagents, uma por tarefa.

| Agente | Domínio | Pasta |
|---|---|---|
| dev-front | Frontend | frontend/ |
| dev-back | Backend | backend/ |
| dev-infra | Infraestrutura | infra/ |

## Waves de Execução

O Planejador gera waves usando o script `analyze-dependencies.mjs`. Cada wave é um grupo de tarefas que podem rodar em paralelo.

```
Wave 1: [T001, T003]  ← sem dependências, dispara tudo junto
Wave 2: [T002, T004]  ← depende da wave 1, dispara após wave 1 terminar
Wave 3: [T005]         ← depende da wave 2
```

O Orquestrador respeita a ordem das waves. Nunca dispara wave N+1 antes de N terminar.

## Isolamento por Pasta

Cada agente trabalha APENAS na sua pasta designada. Não há worktrees — todos operam na mesma branch, no mesmo diretório. O isolamento é garantido pela separação de pastas e pelas waves (tarefas paralelas nunca tocam os mesmos arquivos).

## Execução Paralela

O Orquestrador usa **subagents nativos do Kiro CLI** para disparar agentes em paralelo. Não usa tmux nem terminais externos.

## Comunicação

Os contratos entre módulos são definidos pelo Designer ANTES de disparar os agentes, no `context.md` e `agent-context-<nome>.md`. Agentes não precisam se comunicar em tempo real.

## Ciclo de Vida de uma Tarefa

```
nao_iniciada → em_progresso → finalizada
                    ↓
               bloqueada (se depende de outra via waves)
```

## Finalização

- Apenas o Orquestrador coordena a finalização, DEPOIS que TODAS as waves terminaram
- Testes devem passar após cada wave
- Documentação consolidada é gerada na `docs/` ao final
