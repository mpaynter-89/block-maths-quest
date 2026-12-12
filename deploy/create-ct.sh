#!/usr/bin/env bash
# Run on the Proxmox host as root. Creates an unprivileged Debian 13 LXC and
# sets it up to run Block Maths Quest (Node + Postgres, no Docker).
#
#   CTID=140 bash create-ct.sh
#
# Optional overrides: CTID HOSTNAME STORAGE BRIDGE CORES MEMORY DISK REPO
set -euo pipefail

CTID=${CTID:-140}
HOSTNAME=${HOSTNAME_CT:-bmq}
BRIDGE=${BRIDGE:-vmbr0}
CORES=${CORES:-2}
MEMORY=${MEMORY:-1024}
DISK=${DISK:-8}
REPO=${REPO:-git@github.com:mpaynter-89/block-maths-quest.git}
# Default to the same storage as the existing hmdm container (130)
STORAGE=${STORAGE:-$(pct config 130 2>/dev/null | sed -n 's/^rootfs: \([^:]*\):.*/\1/p')}
STORAGE=${STORAGE:-local-lvm}

if pct status "$CTID" &>/dev/null || qm status "$CTID" &>/dev/null; then
  echo "ID $CTID is already in use. Pick another: CTID=141 bash $0" >&2; exit 1
fi

# Match the host's CPU: pveam lists both amd64 and arm64 templates, and an
# arm64 one on an x86 host fails to start with "Exec format error".
ARCH=$(dpkg --print-architecture)

echo "==> Finding the latest Debian 13 template for $ARCH"
pveam update >/dev/null
TEMPLATE=$(pveam available --section system | awk -v a="_${ARCH}." '/debian-13-standard/ && index($2, a) {print $2}' | sort -V | tail -1)
[ -n "$TEMPLATE" ] || { echo "No debian-13-standard $ARCH template found" >&2; exit 1; }
pveam list local | grep -q "$TEMPLATE" || pveam download local "$TEMPLATE"

echo "==> Creating CT $CTID ($HOSTNAME) on $STORAGE"
pct create "$CTID" "local:vztmpl/$TEMPLATE" \
  --hostname "$HOSTNAME" --arch "$ARCH" --unprivileged 1 --features nesting=1 \
  --cores "$CORES" --memory "$MEMORY" --swap 512 \
  --rootfs "$STORAGE:$DISK" \
  --net0 "name=eth0,bridge=$BRIDGE,ip=dhcp,ip6=auto" \
  --onboot 1 --start 1 --tags "webapp" \
  --description "Block Maths Quest. Repo: $REPO. Deploy: pct exec $CTID -- /usr/local/sbin/bmq-deploy"

echo "==> Waiting for network"
for i in $(seq 1 30); do
  pct exec "$CTID" -- getent hosts deb.debian.org &>/dev/null && break
  sleep 2
done

echo "==> Setting up inside the container"
pct exec "$CTID" -- env REPO="$REPO" bash -s <<'INNER'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q nodejs npm postgresql git curl openssl openssh-client ca-certificates

# App user and folders
id bmq &>/dev/null || useradd --system --create-home --home-dir /home/bmq --shell /usr/sbin/nologin bmq
install -d -o bmq -g bmq /opt/bmq
install -d -m 750 -o root -g bmq /etc/bmq
install -d -m 750 -o postgres -g postgres /var/backups/bmq

# Database with a random password, stored only in /etc/bmq/env
if [ ! -f /etc/bmq/env ]; then
  PW=$(openssl rand -hex 24)
  runuser -u postgres -- psql -q -c "create role bmq login password '$PW'"
  runuser -u postgres -- createdb -O bmq bmq
  cat > /etc/bmq/env <<EOF
NODE_ENV=production
PORT=80
DATABASE_URL=postgres://bmq:$PW@127.0.0.1:5432/bmq
EOF
  chmod 640 /etc/bmq/env; chown root:bmq /etc/bmq/env
fi
echo "REPO=$REPO" > /etc/bmq/repo

# GitHub deploy key (read-only, added to the repo by hand)
install -d -m 700 -o bmq -g bmq /home/bmq/.ssh
[ -f /home/bmq/.ssh/id_ed25519 ] || runuser -u bmq -- ssh-keygen -q -t ed25519 -N '' -C "bmq-ct-deploy" -f /home/bmq/.ssh/id_ed25519
ssh-keyscan -t ed25519 github.com 2>/dev/null > /home/bmq/.ssh/known_hosts
chown bmq:bmq /home/bmq/.ssh/known_hosts

# systemd service
cat > /etc/systemd/system/bmq.service <<'EOF'
[Unit]
Description=Block Maths Quest
After=network-online.target postgresql.service
Wants=network-online.target postgresql.service

[Service]
User=bmq
WorkingDirectory=/opt/bmq
EnvironmentFile=/etc/bmq/env
ExecStart=/usr/bin/node server/index.js
Restart=on-failure
RestartSec=3
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

# Nightly pg_dump before the 03:00 backup window, keeps 14 days
cat > /etc/systemd/system/bmq-pgdump.service <<'EOF'
[Unit]
Description=Dump the bmq database
[Service]
Type=oneshot
User=postgres
ExecStart=/bin/sh -c 'pg_dump -Fc bmq > /var/backups/bmq/bmq-$(date +%%F).dump && find /var/backups/bmq -name "*.dump" -mtime +14 -delete'
EOF
cat > /etc/systemd/system/bmq-pgdump.timer <<'EOF'
[Unit]
Description=Nightly bmq database dump
[Timer]
OnCalendar=*-*-* 02:40
Persistent=true
[Install]
WantedBy=timers.target
EOF

# Deploy command: pull, install, migrate, restart, health check
cat > /usr/local/sbin/bmq-deploy <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /etc/bmq/repo
BRANCH=${1:-main}
cd /opt/bmq
if [ ! -d .git ]; then
  runuser -u bmq -- git clone --branch "$BRANCH" "$REPO" /opt/bmq
else
  runuser -u bmq -- git fetch --quiet origin "$BRANCH"
  runuser -u bmq -- git checkout --quiet "$BRANCH"
  runuser -u bmq -- git merge --ff-only --quiet "origin/$BRANCH"
fi
runuser -u bmq -- npm ci --omit=dev --no-audit --no-fund --loglevel=error
. /etc/bmq/env
runuser -u bmq -- env DATABASE_URL="$DATABASE_URL" node server/migrate.js
systemctl restart bmq
for i in $(seq 1 15); do
  if curl -fsS http://127.0.0.1/api/health; then echo; echo "Deployed $(runuser -u bmq -- git rev-parse --short HEAD)"; exit 0; fi
  sleep 1
done
echo "Health check failed. Logs: journalctl -u bmq -n 50" >&2; exit 1
EOF
chmod 755 /usr/local/sbin/bmq-deploy
# pct exec runs with a minimal PATH that skips /usr/local/sbin, so also link it into /usr/bin
ln -sf /usr/local/sbin/bmq-deploy /usr/bin/bmq-deploy

systemctl daemon-reload
systemctl enable --quiet bmq bmq-pgdump.timer
systemctl start bmq-pgdump.timer
INNER

IP=$(pct exec "$CTID" -- hostname -I | awk '{print $1}')
cat <<EOF

==> CT $CTID is ready at $IP

1. Add this as a read-only deploy key on the GitHub repo
   (Settings > Deploy keys > Add deploy key, leave "write access" off):

$(pct exec "$CTID" -- cat /home/bmq/.ssh/id_ed25519.pub)

2. Then deploy:   pct exec $CTID -- /usr/local/sbin/bmq-deploy
3. Open:          http://$IP/
EOF
