#!/bin/bash
# Pterodactyl panel + Wings on a boxd.sh machine.
# Usage: sudo bash install_boxd.sh MACHINE_NAME YOUR_EMAIL      (example: sudo bash install_boxd.sh cele me@gmail.com)
set -euo pipefail
VM=${1:-}; EMAIL=${2:-}
[ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }
[ -n "$VM" ] && [ -n "$EMAIL" ] || { echo "Usage: sudo bash install_boxd.sh MACHINE_NAME YOUR_EMAIL"; exit 1; }
command -v docker >/dev/null || { echo "Docker not found."; exit 1; }
DIR=/opt/ptero
[ -f $DIR/docker-compose.yml ] && { echo "Already installed in $DIR. Nothing changed."; exit 1; }
[ -f /etc/pterodactyl/config.yml ] && { echo "Wings is already set up here. Nothing changed."; exit 1; }

PANEL=$VM.boxd.sh
NODE=node.$VM.boxd.sh
DBPASS=$(openssl rand -hex 16)
ADMINPASS=$(openssl rand -hex 8)Aa1

echo "== Panel"
mkdir -p $DIR && cd $DIR
cat > docker-compose.yml <<EOF
services:
  database:
    image: mariadb:10.11
    restart: always
    environment: {MYSQL_ROOT_PASSWORD: "$DBPASS", MYSQL_DATABASE: panel, MYSQL_USER: pterodactyl, MYSQL_PASSWORD: "$DBPASS"}
    volumes: ["./db:/var/lib/mysql"]
  cache:
    image: redis:alpine
    restart: always
  panel:
    image: ghcr.io/pterodactyl/panel:latest
    restart: always
    ports: ["8000:80"]
    depends_on: [database, cache]
    volumes: ["./var:/app/var", "./logs:/app/storage/logs"]
    environment:
      APP_URL: "https://$PANEL"
      APP_ENV: production
      APP_TIMEZONE: Africa/Lagos
      APP_SERVICE_AUTHOR: "$EMAIL"
      TRUSTED_PROXIES: "*"
      DB_HOST: database
      DB_PASSWORD: "$DBPASS"
      CACHE_DRIVER: redis
      SESSION_DRIVER: redis
      QUEUE_DRIVER: redis
      REDIS_HOST: cache
EOF
chmod 600 docker-compose.yml
docker compose up -d

art() { docker compose exec -T panel php artisan "$@"; }
echo "== Waiting for the panel (a few minutes)"
for i in $(seq 60); do
  art migrate:status 2>/dev/null | grep -q Pending || { art migrate:status >/dev/null 2>&1 && break; }
  sleep 5
done
sleep 30
art p:user:make --email="$EMAIL" --username=admin --name-first=Admin --name-last=User --password="$ADMINPASS" --admin=1
art p:location:make --short=boxd --long=boxd

MEM=$(( $(free -m | awk '/^Mem:/{print $2}') - 3000 ))
DISK=$(( $(df -BM --output=avail / | tail -1 | tr -dc 0-9) - 5000 ))
art p:node:make --name=boxd --description=boxd --locationId=1 --fqdn="$NODE" --public=1 --scheme=https --proxy=1 \
  --maintenance=0 --maxMemory=$MEM --overallocateMemory=0 --maxDisk=$DISK --overallocateDisk=0 --uploadSize=100 \
  --daemonListeningPort=443 --daemonSFTPPort=2022 --daemonBase=/var/lib/pterodactyl/volumes

echo "== Wings"
mkdir -p /etc/pterodactyl
ARCH=$([ "$(uname -m)" = x86_64 ] && echo amd64 || echo arm64)
curl -fL -o /usr/local/bin/wings "https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_$ARCH"
chmod +x /usr/local/bin/wings
art p:node:configuration 1 > /etc/pterodactyl/config.yml
# boxd does the SSL, so Wings listens with plain HTTP on 8080
python3 - <<'PY'
import re
p = '/etc/pterodactyl/config.yml'
s = open(p).read()
s = re.sub(r'(?m)^(api:\n(?:  .*\n)*?  port: )\d+', r'\g<1>8080', s)
s = re.sub(r'(?m)^(  ssl:\n    enabled: )true', r'\g<1>false', s)
open(p, 'w').write(s)
PY
chmod 600 /etc/pterodactyl/config.yml
cat > /etc/systemd/system/wings.service <<'EOF'
[Unit]
Description=Pterodactyl Wings
After=docker.service
Requires=docker.service
[Service]
WorkingDirectory=/etc/pterodactyl
ExecStart=/usr/local/bin/wings
Restart=on-failure
LimitNOFILE=4096
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now wings

echo "== boxd web addresses"
asuser() { sudo -u "${SUDO_USER:-boxd}" -i boxd "$@"; }
asuser machine proxy set-port --port 8000 || echo "Run yourself: boxd machine proxy set-port --port 8000"
asuser machine proxy add node --port 8080 || echo "Run yourself: boxd machine proxy add node --port 8080"

cat <<EOF

DONE. Save these now:
  Panel:    https://$PANEL
  Email:    $EMAIL
  Password: $ADMINPASS
  Node:     $NODE (check that it shows a green heart in Admin > Nodes)
EOF
