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
deploy/bmq-deploy        deploy script, installed into the container on each deploy
deploy/install-tools.sh  installs bmq-deploy and deploy/systemd/* units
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
CTID=140 IP=192.168.88.103/24 GW=192.168.88.1 bash create-ct.sh
```

Leave out `IP` and `GW` for DHCP, though the address can then change. CT 140 runs on a fixed 192.168.88.103 (IPv6 off), so the game is at http://192.168.88.103/.

It prints a deploy key. Add it under the repo's Settings > Deploy keys (read-only), then:

```
pct exec 140 -- bmq-deploy
```

### Deploying changes

After that first deploy, **merging to `main` is the deploy**. A timer in the container checks GitHub every 5 minutes and runs `bmq-deploy --if-changed` when there's a new commit. `bmq-deploy`:

1. fetches the branch and puts the code on the new commit
2. reinstalls its own script and the systemd units from `deploy/` (so changes to the deploy tooling ship like app code)
3. runs `npm ci`, applies new migrations, restarts the app and checks `/api/health`
4. if the health check fails, goes back to the commit that was running and stops auto-deploying that bad commit until a newer one lands

Rollback doesn't undo database migrations, so keep migrations additive: add tables and columns, don't drop or rename in the same release.

Handy commands on the Proxmox host:

| What | Command |
|---|---|
| Deploy now (no waiting) | `pct exec 140 -- bmq-deploy` |
| Try a branch | `pct exec 140 -- bmq-deploy my-branch` (auto-deploy then follows that branch) |
| Back to main | `pct exec 140 -- bmq-deploy main` |
| What auto-deploy did | `pct exec 140 -- journalctl -u bmq-autodeploy -n 30` |
| Next check | `pct exec 140 -- systemctl list-timers bmq-autodeploy.timer` |
| Pause auto-deploy | `pct exec 140 -- systemctl disable --now bmq-autodeploy.timer` |

Inside the container:

| What | Where |
|---|---|
| App code | `/opt/bmq` (user `bmq`) |
| Secrets | `/etc/bmq/env` (DB password lives only here) |
| Logs | `journalctl -u bmq -f` |
| DB dumps | `/var/backups/bmq`, nightly 02:40 Sydney time, kept 14 days |
| Deploy state | `/var/lib/bmq` (`branch` it follows, `bad` commit it won't retry) |
| DB shell | `runuser -u postgres -- psql bmq` |
