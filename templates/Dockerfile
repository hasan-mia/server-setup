# Save in your APP repo root as: Dockerfile
# Generic Node + pnpm multi-stage build. Adjust the CMD for your framework:
#   plain Node/Express/Nest : CMD ["node", "dist/index.js"]
#   Next.js (standalone)    : copy .next/standalone and run  node server.js
#   Next.js (normal)        : CMD ["pnpm", "start"]
# Requires "packageManager": "pnpm@x.y.z" in package.json.

# syntax=docker/dockerfile:1
ARG NODE_VERSION=24

FROM node:${NODE_VERSION}-alpine AS base
ENV PNPM_HOME=/pnpm
ENV PATH=$PNPM_HOME:$PATH
RUN npm install -g corepack && corepack enable
WORKDIR /app

# ---- install all deps (cached while lockfile is unchanged) ----
FROM base AS deps
COPY package.json pnpm-lock.yaml ./
RUN --mount=type=cache,id=pnpm,target=/pnpm/store \
    pnpm install --frozen-lockfile

# ---- build, then drop dev dependencies ----
FROM deps AS build
COPY . .
RUN pnpm run --if-present build
RUN --mount=type=cache,id=pnpm,target=/pnpm/store \
    pnpm prune --prod

# ---- small runtime image, non-root ----
FROM base AS runtime
ENV NODE_ENV=production
COPY --from=build --chown=node:node /app /app
USER node
EXPOSE 3000
CMD ["node", "dist/index.js"]
