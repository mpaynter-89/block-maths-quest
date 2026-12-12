# Block Maths Quest

A maths adventure game for young kids. Players answer adding, place value, times tables, money, time and fraction questions to mine blocks, craft tools and build.

The game is `public/index.html`. When it's served by the Node server with Postgres up, it opens on a "Who's playing?" screen: kids tap their name or type a new one (no passwords) and their progress saves to the database, so it follows them to any device. A copy is cached in the browser, and changes made while the server is unreachable are sent next time. Opened without the server (for example as a plain file), it saves in the browser only, as before.

The first new player created on a device takes over any progress saved there before usernames existed.

## API

| Method | Path | What |
|---|---|---|
| GET | `/api/health` | `{ok, db}` |
| GET | `/api/players` | players, most recent first: `username, name, xp, updated_at` |
| GET | `/api/players/:username` | `{username, state, updated_at}` or 404 |
| PUT | `/api/players/:username` | body `{"state": {...}}`, creates or overwrites |

Usernames are stored lowercase: letters, numbers, `-` and `_`, up to 20. `state` is the game's whole save object as JSON.

## Layout

```
public/index.html        the game
server/index.js          Express: serves public/, /api/health, mounts API routes
server/players.js        /api/players save and load
server/migrate.js        applies db/migrations/*.sql once each, in order
db/migrations/           001_app_meta.sql, 002_players.sql ... add 003_xxx.sql next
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
pct exec 140 -- /usr/local/sbin/bmq-deploy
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
