#!/usr/bin/env bash
# Installs this repo's deploy script and systemd units into the container.
# bmq-deploy runs it on every deploy, so changes here go live like app code.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
here=$(cd "$(dirname "$0")" && pwd)

# Copy then rename, so a bmq-deploy that's running right now isn't overwritten mid-read
cp "$here/bmq-deploy" /usr/local/sbin/.bmq-deploy.new
chmod 755 /usr/local/sbin/.bmq-deploy.new
mv -f /usr/local/sbin/.bmq-deploy.new /usr/local/sbin/bmq-deploy
ln -sf /usr/local/sbin/bmq-deploy /usr/bin/bmq-deploy

install -d -m 755 /var/lib/bmq
changed=0
for f in "$here"/systemd/*; do
  dest=/etc/systemd/system/$(basename "$f")
  cmp -s "$f" "$dest" || { install -m 644 "$f" "$dest"; changed=1; }
done
[ "$changed" = 1 ] && systemctl daemon-reload
systemctl enable --quiet bmq.service bmq-pgdump.timer
systemctl enable --quiet --now bmq-autodeploy.timer
