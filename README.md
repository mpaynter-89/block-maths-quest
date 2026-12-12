# Block Maths Quest

A maths adventure game for young kids. Players answer adding, place value, times tables, money, time and fraction questions to mine blocks, craft tools and build.

Right now the whole game is `public/index.html` and progress saves in the browser (`localStorage`). The Node server and Postgres are in place so the game can grow into a proper webapp (accounts, synced progress, a parents' dashboard).

## Layout

```
public/index.html        the game
server/index.js          Express: serves public/, /api/health, add API routes here
server/migrate.js        applies db/migrations/*.sql once each, in order
db/migrations/           001_app_meta.sql ... add 002_xxx.sql for schema changes
deploy/create-ct.sh      builds the Proxmox LXC (run on the host)
compose.yaml, Dockerfile local dev only
```

## Run locally

With Docker:

```
cp .env.example .env     # set a password
docker compose up --build
```

Open http://localhost/. Or without Docker, point `DATABASE_URL` at any Postgres and run `npm ci && npm run migrate && npm run dev`.

## Production (Proxmox)

Runs in an unprivileged Debian 13 LXC: Node and Postgres from Debian's apt, the app as a systemd service on port 80. No Docker in the container, so Proxmox snapshots, vzdump and apt updates all work normally.

First time, on the Proxmox host as root:

```
CTID=140 bash create-ct.sh
```

It prints a deploy key. Add it under the repo's Settings > Deploy keys (read-only), then:

```
pct exec 140 -- bmq-deploy
```

Every later release is the same command. `bmq-deploy` pulls `main`, runs `npm ci`, applies migrations, restarts the service and checks `/api/health`. Pass a branch name to deploy something else: `bmq-deploy my-branch`.

Inside the container:

| What | Where |
|---|---|
| App code | `/opt/bmq` (user `bmq`) |
| Secrets | `/etc/bmq/env` (DB password lives only here) |
| Logs | `journalctl -u bmq -f` |
| DB dumps | `/var/backups/bmq`, nightly 02:40, kept 14 days |
| DB shell | `runuser -u postgres -- psql bmq` |
