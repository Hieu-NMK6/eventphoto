#!/bin/bash
# cloud-init user-data: cài đặt EventPhoto lên Ubuntu 24.04
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y python3-venv python3-pip

id -u eventphoto >/dev/null 2>&1 || useradd --system --home /opt/eventphoto --shell /usr/sbin/nologin eventphoto
mkdir -p /opt/eventphoto
cd /opt/eventphoto
echo "__PAYLOAD_B64__" | base64 -d | tar xz
python3 -m venv venv
venv/bin/pip install --no-cache-dir -r app/requirements.txt
chown -R eventphoto:eventphoto /opt/eventphoto

[ -f /etc/eventphoto.env ] || { echo "FLASK_SECRET=$(openssl rand -hex 32)" > /etc/eventphoto.env; chmod 600 /etc/eventphoto.env; }
cp deploy/eventphoto.service /etc/systemd/system/eventphoto.service
systemctl daemon-reload
systemctl enable --now eventphoto
