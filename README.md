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
| `setup-wireguard.sh` | Optional WireGuard VPN for admin access; manage client peers and restrict `/admin` + `/api/admin` to VPN clients |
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

No `git clone` on the server? Copy the scripts from your PC instead
(run on your PC, not on the server):

```bash
scp -r server-setup deploy@SERVER_IP:~/       # whole folder
# or just one script:  scp setup-server.sh deploy@SERVER_IP:~/
```
FileZilla works too: protocol SFTP, port 22, user `deploy`. If you edit scripts on
Windows and see `$'\r': command not found`, run `sed -i 's/\r$//' *.sh`.

Pin the Node version (recommended, keep local, CI and server on the same major):
```bash
nvm install 26 && nvm alias default 26 && npm install -g pnpm pm2 && pm2 update
```

## 3b. Deploy your first app, end to end (pm2)

Example: app `myapp`, domain `example.com`, Postgres, listens on port 3000.

**1. Create the database** (on the server). The password is shown ONCE, save it:
```bash
sudo bash create-db.sh pg myapp myapp_user          # or: mysql
# prints:  DATABASE_URL=postgresql://myapp_user:<password>@127.0.0.1:5432/myapp
```

**2. Prepare your app repo** (on your PC, commit and push):
- `templates/ecosystem.config.js` -> repo root (set `name`, `script`, `PORT`)
- a `GET /health` endpoint returning 200
- `"packageManager": "pnpm@x.y.z"` in `package.json`
- `.env` must NOT be committed

**3. First start on the server** (as `deploy`, not root):
```bash
bash init-app.sh myapp git@github.com:YOU/myapp.git main
```
It prints a deploy key: add it in GitHub (repo -> Settings -> Deploy keys, read-only),
press Enter, then it clones to `~/apps/myapp`, creates `~/apps/myapp/.env`, and waits.
Edit the `.env` (`nano ~/apps/myapp/.env`):
```
NODE_ENV=production
PORT=3000
DATABASE_URL=postgresql://myapp_user:<password>@127.0.0.1:5432/myapp
REDIS_URL=redis://:<redis-password>@127.0.0.1:6379     # after harden-server.sh, see /root/.server-credentials
```
Press Enter: install, build, `pm2 start`, `pm2 save`. Check: `pm2 status` and
`curl http://127.0.0.1:3000/health`.

**4. Database migrations** are not run by the deploy templates. Run them yourself the
first time, e.g. `cd ~/apps/myapp && pnpm prisma migrate deploy` (or your tool's equivalent).

**5. Domain + SSL.** First point the DNS **A record** (`@` and `www`) to the server IP and
wait until it resolves (`dig +short example.com`). Then:
```bash
sudo bash add-site.sh example.com 3000 --www
```
Open `https://example.com`.

**6. Auto-deploy on every push.** Copy `templates/deploy.yml` to
`.github/workflows/deploy.yml` in the app repo, set `APP_DIR: apps/myapp`,
`PM2_NAME: myapp`, `HEALTH_URL`. Add GitHub secrets `SERVER_HOST`, `SERVER_USER=deploy`,
`SSH_PRIVATE_KEY` (see section 4). Push to `main` and watch the Actions tab.

**Docker instead of pm2:** same steps 1, 2 (+ `Dockerfile`, `docker-compose.yml`), 5, 6, but
use `sudo bash docker/setup-docker.sh` once and `bash docker/init-docker-app.sh myapp`
in place of step 3 (put the same `.env` in `~/apps/myapp/.env`), and
`templates/deploy-docker.yml` in step 6.

## 3c. Look at your database from your PC (no phpMyAdmin needed)

Databases listen on localhost only. Use a desktop client (DBeaver, HeidiSQL, TablePlus)
with an SSH tunnel, nothing extra is opened on the server:

- Host `127.0.0.1`, port `3306` (MySQL) or `5432` (Postgres), user/password from `create-db.sh`
- SSH tab: host = server IP, port 22, user `deploy`, authentication = your private key
  (e.g. `~/.ssh/id_ed25519`, never the `.pub` file)

Or a plain tunnel: `ssh -N -L 3307:127.0.0.1:3306 deploy@SERVER_IP`, then connect to `127.0.0.1:3307`.

## 3d. WireGuard VPN for admin routes (optional)

Use this when `/admin` and `/api/admin` should be reachable only from approved VPN clients.
It routes traffic to the server's VPN address (`10.8.0.1`); it is not a full-device VPN.
Run the server commands as root or with `sudo`:

**1. Install the WireGuard server** (on the VPS):
```bash
sudo bash setup-wireguard.sh install
```
Save the printed **server public key**. The script uses UDP port `51820` by default and
opens it in UFW when UFW is installed. If your VPS provider has a cloud firewall/security
group, allow inbound UDP `51820` there too.

**2. Add your PC as an admin client.** In the WireGuard app on your PC, create a new empty
tunnel so it generates a key pair. Keep its `PrivateKey` on the PC; copy the `PublicKey`
into this command on the server:
```bash
sudo bash setup-wireguard.sh add laptop <CLIENT_PUBLIC_KEY>
```
The command prints the client's VPN address and the server endpoint. Fill in the client
tunnel with the generated client private key and these values:
```ini
[Interface]
PrivateKey = <CLIENT_PRIVATE_KEY>
Address = <CLIENT_VPN_IP>/32

[Peer]
PublicKey = <SERVER_PUBLIC_KEY>
Endpoint = <SERVER_PUBLIC_IP>:51820
AllowedIPs = 10.8.0.1/32
PersistentKeepalive = 25
```
Replace placeholders with the values from the WireGuard app, the `add` output, and the
`install` output. Activate the tunnel. `AllowedIPs` sends only traffic for the server's
VPN address through WireGuard.

**3. Map the site domain to the VPN address on that PC** so the browser reaches Nginx
through the tunnel. Add this line to the PC's hosts file, using your real domain:
```text
10.8.0.1  example.com
```
Then restrict admin routes on the server. Use the app port passed to `add-site.sh`:
```bash
sudo bash setup-wireguard.sh lock example.com 3000
```
The public site remains available; requests to `/admin` and `/api/admin` are allowed only
from the VPN subnet. Check peers with `sudo bash setup-wireguard.sh list` and connection
handshakes with `sudo wg show`.

To revoke one PC, run `sudo bash setup-wireguard.sh remove laptop`. To make the admin routes
public again, run `sudo bash setup-wireguard.sh unlock example.com`. If you rerun
`add-site.sh` for this domain, run `lock` again afterward because `add-site.sh` rewrites
the Nginx site config.

Optional environment overrides: `WG_PORT=51821` changes the server UDP port when installing;
pass the same port in the client `Endpoint`. `SERVER_IP=x.x.x.x` can be set on the `add`
command if the server's public IP cannot be detected automatically.

## 3e. Domain and email (Microsoft 365, Google Workspace, ...)

Keep email with your mail provider, do not run a mail server on the VPS. When moving a
website, change only the **A records** (`@`, `www`). Never touch `MX`, SPF/DKIM `TXT`/`CNAME`
and `autodiscover` records. If you change nameservers, copy every record first.
For mail sent by your app (contact forms, password reset) use a transactional email service
(Resend, Brevo, Amazon SES, Postmark) and merge its SPF into your single existing SPF record.
Microsoft 365 is disabling SMTP password (Basic) auth by default from end of December 2026.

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

## 7. Troubleshooting

| Problem | Fix |
|---|---|
| `Permission denied` on SSH for every user | Check the IP first (a one-digit typo hits another machine). Use the IP shown in your provider panel. |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Normal after a reinstall: `ssh-keygen -R SERVER_IP`, then connect again. Only for a server you reinstalled yourself. |
| Can't log in as root after hardening | Expected: use `deploy` with your key. Root and password login are disabled. |
| `ssh-copy-id: No identities found` | You ran it on the server. Run it on your PC. |
| `nvm: command not found` / `pm2: command not found` in a script | `source ~/.bashrc`, or log in again. |
| `502 Bad Gateway` | App is not running or the port differs: `pm2 status`, `pm2 logs myapp`, check `PORT` vs the port given to `add-site.sh`. |
| certbot fails | DNS A record does not point to this server yet (`dig +short example.com`), or port 80 is blocked. |
| Deploy rolled back | Read the GitHub Actions log and `pm2 logs`. Usual causes: missing `/health`, bad `.env`, failed build. |
| `$'\r': command not found` | Windows line endings: `sed -i 's/\r$//' *.sh` |
| Locked out by fail2ban | Wait for the ban to expire (1h), or use your provider's web console: `fail2ban-client set sshd unbanip YOUR_IP` |

## License

MIT, see [LICENSE](LICENSE). Provided as is, without warranty.
