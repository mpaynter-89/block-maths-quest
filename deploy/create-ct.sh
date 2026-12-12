#!/usr/bin/env bash
# Run on the Proxmox host as root. Creates an unprivileged Debian 13 LXC and
# sets it up to run Block Maths Quest (Node + Postgres, no Docker).
#
#   CTID=140 bash create-ct.sh
#
# Optional overrides: CTID HOSTNAME_CT STORAGE BRIDGE CORES MEMORY DISK REPO
# Fixed address (recommended):  IP=192.168.88.103/24 GW=192.168.88.1 bash create-ct.sh
# Without IP it uses DHCP, and the address can change on reboot.
set -euo pipefail

CTID=${CTID:-140}
HOSTNAME=${HOSTNAME_CT:-bmq}
BRIDGE=${BRIDGE:-vmbr0}
CORES=${CORES:-2}
MEMORY=${MEMORY:-1024}
DISK=${DISK:-8}
REPO=${REPO:-git@github.com:mpaynter-89/block-maths-quest.git}
IP=${IP:-}
GW=${GW:-}
if [ -n "$IP" ]; then
  [ -n "$GW" ] || { echo "Set GW too, e.g. IP=$IP GW=192.168.88.1" >&2; exit 1; }
  NET0="name=eth0,bridge=$BRIDGE,ip=$IP,gw=$GW"
else
  NET0="name=eth0,bridge=$BRIDGE,ip=dhcp"  # no ip6=auto: DHCPv6 hung networking.service on CT 140
fi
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
  --net0 "$NET0" \
  --onboot 1 --start 1 --tags "webapp" \
  --description "Block Maths Quest. Repo: $REPO. Deploy: pct exec $CTID -- bmq-deploy (auto every 5 min)"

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

# Bootstrap deploy command. The real one lives in the repo (deploy/bmq-deploy):
# this clones the repo on first run and hands over, and the repo's script then
# replaces this file with itself, so later changes arrive with each deploy.
cat > /usr/local/sbin/bmq-deploy <<'EOF'
#!/bin/sh
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /etc/bmq/repo
[ -d /opt/bmq/.git ] || runuser -u bmq -- git clone --quiet "$REPO" /opt/bmq
exec bash /opt/bmq/deploy/bmq-deploy "$@"
EOF
chmod 755 /usr/local/sbin/bmq-deploy
# pct exec runs with a minimal PATH that skips /usr/local/sbin, so also link it into /usr/bin
ln -sf /usr/local/sbin/bmq-deploy /usr/bin/bmq-deploy
INNER

ADDR=$(pct exec "$CTID" -- hostname -I | awk '{print $1}')
cat <<EOF

==> CT $CTID is ready at $ADDR

1. Add this as a read-only deploy key on the GitHub repo
   (Settings > Deploy keys > Add deploy key, leave "write access" off):

$(pct exec "$CTID" -- cat /home/bmq/.ssh/id_ed25519.pub)

2. Then deploy:   pct exec $CTID -- bmq-deploy
   After that, merges to main deploy themselves within 5 minutes.
3. Open:          http://$ADDR/
EOF
