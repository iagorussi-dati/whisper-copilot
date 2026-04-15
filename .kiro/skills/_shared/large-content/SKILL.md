---
name: large-content
description: Regras obrigatórias para gerar arquivos com muito conteúdo textual (seeds, fixtures, dados mock, documentação longa). Usar sempre que o arquivo tiver mais de ~200 linhas.
---

# Large Content — Regras para Arquivos Grandes

## Quando se aplica

- Arquivos de seed/fixtures com muitos registros de dados
- Qualquer arquivo com mais de ~200 linhas de conteúdo textual
- Dados mock com textos longos (questões, descrições, artigos)
- Documentação longa gerada por código

## Regras OBRIGATÓRIAS

1. **NUNCA gere o arquivo inteiro de uma vez** — quebre em partes
2. **Use fs_write create** para a estrutura base + primeiros registros (~10-15)
3. **Use fs_write append** para adicionar registros incrementalmente
4. **Máximo ~10-15 registros por chamada de tool**
5. **NUNCA use execute_bash com heredoc para conteúdo grande** — o heredoc tem limite de tamanho e causa erro de validação de tool
6. **Se o conteúdo total for > 500 linhas**, divida em múltiplos arquivos e importe no principal

## Exemplo — Seed com muitos registros

```typescript
// 1. Criar estrutura base + primeiros registros
// fs_write create → seed.ts
import { db } from './connection';

export const questions = [
  { id: 1, text: "...", options: [...], answer: 0 },
  // ... primeiros 10-15 registros
];

// 2. Adicionar mais registros
// fs_write append → seed.ts (mais 10-15 por vez)

// 3. Fechar o arquivo
// fs_write append → seed.ts (função de seed + export)
```

## Arquivos JSON grandes (> 20 linhas)

NUNCA gere um JSON inteiro numa única operação de escrita. Faça assim:
1. Crie o arquivo com a estrutura vazia: `{ "routes": [], "components": [] }`
2. Use `str_replace` pra adicionar itens ao array, UM GRUPO POR VEZ (máx 8 itens)
3. Valide o JSON após cada escrita com: `python3 -c "import json; json.load(open('arquivo.json'))"`
4. Se der erro de parse, corrija antes de continuar

## Se travar

Se uma chamada de tool falhar com erro de validação ao tentar escrever conteúdo grande:
1. NÃO tente de novo com o mesmo conteúdo
2. Reduza o tamanho pela metade
3. Use múltiplas chamadas menores
