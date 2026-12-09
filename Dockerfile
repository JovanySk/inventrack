# Imagen de produccion de InvenTrack (Astro SSR, adapter node standalone).
# Construir: docker build --build-arg APP_VERSION=$(git rev-parse --short HEAD) -t inventrack:local .
# Variables de entorno de produccion: ver docs/aws/PRODUCCION_APP.md

# Node 22 LTS (Node 20 ya no recibe parches de seguridad)
FROM node:22-alpine AS base
WORKDIR /app

# Dependencias completas (incluye las de desarrollo para el build)
FROM base AS deps
COPY package.json package-lock.json ./
RUN npm ci

# Build de Astro: genera dist/server y dist/client (public/ se copia a dist/client)
FROM base AS build
COPY --from=deps /app/node_modules ./node_modules
COPY . .
RUN npm run build

# Solo dependencias de produccion para la imagen final
FROM base AS prod-deps
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# Imagen final: sin codigo fuente ni dependencias de desarrollo
FROM base AS runtime
# Parches de seguridad de Alpine al construir (openssl, musl, etc.): el escaneo de ECR debe quedar limpio
RUN apk upgrade --no-cache

ARG APP_VERSION=dev
LABEL org.opencontainers.image.title="InvenTrack" \
      org.opencontainers.image.description="Sistema de gestion de inventario (Astro SSR + PostgreSQL)" \
      org.opencontainers.image.source="https://github.com/JovanySk/inventrack" \
      org.opencontainers.image.version="${APP_VERSION}"

ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=3000 \
    APP_VERSION=${APP_VERSION}

COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY package.json ./
# Scripts SQL para inicializar la base en RDS (init.sql, migraciones, demo)
COPY db ./db

# Los archivos quedan de root (solo lectura para la app); el proceso corre sin privilegios
USER node

EXPOSE 3000

# Usa el fetch nativo de Node para no instalar curl en la imagen
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:3000/api/health',{signal:AbortSignal.timeout(4000)}).then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node", "dist/server/entry.mjs"]
