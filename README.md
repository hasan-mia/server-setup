# server-setup

Pick-what-you-need setup scripts for an Ubuntu VPS (22.04 / 24.04): Node + pm2,
Docker, PostgreSQL, MySQL, Redis, Nginx + free SSL, backups, monitoring,
hardening, and GitHub Actions CI/CD for **either** pm2 **or** Docker.

Every script is independent. Run only the ones you need, in any project.
Read a script before running it on your server (they run as root).

> Tested on Ubuntu 22.04 / 24.04. Other distros are not supported.

## 1. Start here: what do you want to run?

| I want to... | Run these (in order) |
|---|---|
| Node app with **pm2** + Postgres + Nginx | `setup-server.sh --only swap,node,postgres,nginx,firewall` -> `create-db.sh` -> `init-app.sh` -> `add-site.sh` |
| Dockerized app + Nginx (DB in Docker or external) | `setup-server.sh --only swap,nginx,firewall` -> `docker/setup-docker.sh` -> `docker/init-docker-app.sh` -> `add-site.sh` |
| Dockerized app using **host** Postgres/Redis | same as above plus `--only ...,postgres,redis` |
| Just a hardened box with backups | `setup-server.sh --only swap,firewall` -> `harden-server.sh` -> `backup.sh install-cron` |
| Everything | `setup-server.sh --all` |

Then add `harden-server.sh`, `backup.sh install-cron`, `monitor.sh install-cron` for any of them.

## 2. Scripts

| Script | Purpose |
|---|---|
| `setup-server.sh` | Modular installer. `--only a,b` / `--skip a,b` / `--all` / `--list`, or an interactive menu. Components: `swap node postgres redis mysql nginx firewall`. DB memory tuning is derived from your RAM. |
| `docker/setup-docker.sh` | Docker Engine + Compose, log rotation, weekly prune, installs `docker-deploy` |
| `harden-server.sh` | SSH key-only, no root login, fail2ban, auto security updates, pm2 log rotation, Redis password |
| `create-db.sh` | Creates a Postgres/MySQL database + limited user with a random password |
| `add-site.sh` | Nginx reverse proxy + Let's Encrypt SSL for a domain (pm2 and Docker apps) |
| `backup.sh` | Daily DB backups, retention, optional offsite copy (rclone) |
| `monitor.sh` | Service/disk/RAM/URL checks, pm2 + Docker health, webhook alerts |
| `init-app.sh` | pm2 apps: deploy key, clone, `.env`, first start |
| `docker/init-docker-app.sh` | Docker apps: creates `~/apps/<name>` with `.env` |
| `docker/docker-deploy.sh` | Docker apps: pull, start, wait for healthy, auto rollback |

`templates/` holds files you copy into **your app repo**:
`deploy.yml` (pm2 CI/CD), `deploy-docker.yml` (Docker CI/CD), `ecosystem.config.js`,
`Dockerfile`, `docker-compose.yml`, `.dockerignore`.

## 3. Fresh server, step by step

```bash
# As root: create a non-root user with your SSH key
adduser deploy
usermod -aG sudo deploy
# from your PC:  ssh-copy-id deploy@SERVER_IP

ssh deploy@SERVER_IP
git clone https://github.com/<you>/server-setup.git && cd server-setup

sudo bash setup-server.sh          # menu: answer y/n per component
source ~/.bashrc

sudo bash harden-server.sh         # test SSH key login in a 2nd terminal first!
sudo bash backup.sh install-cron
sudo bash monitor.sh install-cron
```

## 4. CI/CD: pm2 or Docker (pick one per app)

Both use GitHub Actions + SSH, run lint/test first, health-check after deploy,
and roll back automatically if the new version is unhealthy.

| | pm2 | Docker |
|---|---|---|
| Server needs | `node` component | `docker/setup-docker.sh` |
| Build happens | on the server (after CI check) | on GitHub, image pushed to ghcr.io |
| Rollback to | previous git commit (rebuild) | previous image (instant) |
| Zero downtime | yes (pm2 cluster mode) | brief swap on `up -d` |
| Best for | one or two apps, low RAM, simplest | many apps, strict reproducibility |

### pm2

```bash
bash init-app.sh myapp git@github.com:YOU/myapp.git main     # on the server, as deploy
```
Copy `templates/deploy.yml` to `.github/workflows/deploy.yml` and
`templates/ecosystem.config.js` to the repo root. Edit `APP_DIR`, `PM2_NAME`, `HEALTH_URL`.

### Docker

```bash
sudo bash docker/setup-docker.sh       # once, then log out and in
bash docker/init-docker-app.sh myapp   # per app, as deploy
```
Copy `templates/Dockerfile`, `docker-compose.yml`, `.dockerignore` to the repo root and
`templates/deploy-docker.yml` to `.github/workflows/deploy.yml`. Edit `APP_DIR`, `HEALTH_URL`.

### GitHub secrets (both)

`SERVER_HOST`, `SERVER_USER` (the deploy user, not root), `SSH_PRIVATE_KEY`
(its public key must be in that user's `~/.ssh/authorized_keys`).
Use a **dedicated** deploy key, not your personal one.

More detail and gotchas: [docs/CICD.md](docs/CICD.md).

## 5. Config files (on the server, never in git)

- `/etc/server-backup.env`  : `RCLONE_REMOTE`, `RETENTION_DAYS`, `PING_URL`
- `/etc/server-monitor.env` : `ALERT_WEBHOOK_URL`, `CHECK_URLS`, `HEARTBEAT_URL`, `PM2_USER`
- `/root/.server-credentials` : Redis password (created by `harden-server.sh`)
- `~/apps/<name>/.env` : app runtime secrets (pm2 and Docker)

## 6. Safety notes

- `harden-server.sh` disables password and root SSH login. It refuses to run if
  your user has no SSH key, but always keep a second terminal open while testing.
- Databases listen on localhost only. Do not open 5432/3306/6379 in the firewall.
- Docker-published ports bypass UFW. Use `127.0.0.1:PORT:PORT` or `network_mode: host`.
- DB migrations are not automated or rolled back by the deploy templates.
- Never commit `.env` files, DB passwords, SSH keys or tokens.

## License

MIT, see [LICENSE](LICENSE). Provided as is, without warranty.
