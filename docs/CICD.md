# CI/CD guide

Two ways to deploy from GitHub Actions to your own VPS. Both are in `templates/`.

## How both work

```
git push main
   -> GitHub Actions: lint + test
   -> (Docker only) build image, push to ghcr.io
   -> SSH to server as the deploy user
   -> start new version, wait for health check
   -> unhealthy? roll back automatically, job fails
```

## One-time GitHub setup

1. Generate a dedicated key on your PC: `ssh-keygen -t ed25519 -f deploy_key -C github-actions`
2. Append `deploy_key.pub` to `~/.ssh/authorized_keys` of the deploy user on the server.
3. In the app repo: Settings -> Secrets and variables -> Actions:
   `SERVER_HOST`, `SERVER_USER`, `SSH_PRIVATE_KEY` (contents of `deploy_key`).
4. Delete the local private key file once stored.

## pm2 flow (templates/deploy.yml)

- Server: `init-app.sh` clones the repo with a per-app **read-only deploy key**, creates `.env`, first start.
- Each deploy: `git fetch` + `git reset --hard origin/main`, `pnpm install --frozen-lockfile`,
  build, `pm2 startOrReload ecosystem.config.js`, curl `HEALTH_URL`.
- Rollback: reset to the previous commit and redeploy it.
- Use `exec_mode: 'cluster'` in `ecosystem.config.js` for zero-downtime reloads.
- pm2 does not read `.env`; the template uses `node_args: '--env-file=.env'` (Node 20.6+).
- Not on pnpm? Replace `pnpm` with `npm ci` / `npm run build` in the workflow.

## Docker flow (templates/deploy-docker.yml)

- Image: `ghcr.io/<owner>/<repo>:<commit-sha>`, built with buildx + GitHub cache.
- The workflow logs the server into ghcr.io with the short-lived `GITHUB_TOKEN`, then logs out.
  No registry secret is stored on the server.
- `docker-deploy` runs `docker compose up -d --pull always --wait`, then curls `HEALTH_URL`.
  Previous image is saved in `~/apps/<name>/.image.prev` for manual rollback:
  `docker-deploy apps/myapp "$(cat ~/apps/myapp/.image.prev)"`.
- Private repo + private image: the package inherits repo visibility. Fine for this flow.

## Gotchas

- **Health endpoint**: add `GET /health` returning 200, or change `HEALTH_URL`
  (and the compose `healthcheck`).
- **Migrations**: not run automatically and never rolled back. Keep schema changes
  backward compatible (add columns first, remove later), or run migrations as a separate step.
- **Docker + UFW**: published ports bypass UFW. See `templates/docker-compose.yml`.
- **Concurrent deploys**: the workflow `concurrency` group and a server-side lock prevent overlap.
- **Host key**: the workflow uses `ssh-keyscan` on first contact. For stricter security,
  store the server's host key in a secret and write it to `known_hosts` instead.
- **Node version drift (pm2)**: the server uses whatever `nvm default` is. Pin with `.nvmrc`
  and `nvm install` in the deploy step if versions must match exactly.
