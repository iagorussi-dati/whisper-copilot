---
name: docker
description: Boas práticas Docker. Usar ao escrever Dockerfile ou docker-compose.yml.
---

# Boas Práticas Docker

## Dockerfile

```dockerfile
# ❌ Ruim
FROM node:latest
COPY . .
RUN npm install
CMD ["node", "index.js"]

# ✅ Bom — multi-stage, usuário não-root, cache de dependências
FROM node:20-alpine AS builder
WORKDIR /app
COPY package.json pnpm-lock.yaml ./
RUN corepack enable && pnpm install --frozen-lockfile
COPY . .
RUN pnpm build

FROM node:20-alpine
RUN addgroup -S app && adduser -S app -G app
WORKDIR /app
COPY --from=builder /app/dist ./dist
COPY --from=builder /app/node_modules ./node_modules
USER app
EXPOSE 3000
CMD ["node", "dist/index.js"]
```

## docker-compose.yml

- NÃO declare `version` (deprecated)
- Um serviço por responsabilidade
- Use `depends_on` com `condition: service_healthy`
- Defina health checks
- Use volumes nomeados para persistência

```yaml
services:
  api:
    build: ./backend
    ports:
      - "3000:3000"
    depends_on:
      db:
        condition: service_healthy
    environment:
      - DATABASE_URL=postgresql://user:pass@db:5432/app

  db:
    image: postgres:16-alpine
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready"]
      interval: 5s
      timeout: 3s
      retries: 5

volumes:
  pgdata:
```

## Regras

- Sempre use tags específicas (nunca `latest`)
- Multi-stage builds para imagens menores
- `.dockerignore` para excluir node_modules, .git, etc.
- Usuário não-root em produção
