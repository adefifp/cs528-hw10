#!/bin/bash
set -e

MD="http://metadata.google.internal/computeMetadata/v1"
md() { curl -sf -H "Metadata-Flavor: Google" "$MD/$1"; }
token() { md instance/service-accounts/default/token | python3 -c 'import sys, json; print(json.load(sys.stdin)["access_token"])'; }
fetch() { curl -sf -H "Authorization: Bearer $(token)" "https://storage.googleapis.com/storage/v1/b/$ARTIFACTS/o/$1?alt=media" -o "$APP_DIR/$1"; }

PROJECT_ID=$(md project/project-id)
ARTIFACTS=$(md instance/attributes/artifacts-bucket)
SUBSCRIPTION_ID=$(md instance/attributes/subscription-id)
APP_DIR=/opt/hw10

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y python3-venv

mkdir -p "$APP_DIR"
for f in listener.py client.py requirements-listener.txt; do
  until fetch "$f"; do sleep 5; done
done
chmod a+r "$APP_DIR"/*

python3 -m venv "$APP_DIR/venv"
"$APP_DIR/venv/bin/pip" install -r "$APP_DIR/requirements-listener.txt"

cat > /etc/systemd/system/hw10-listener.service <<EOF
[Unit]
Description=CS528 HW10 Pub/Sub listener
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$APP_DIR
Environment=PROJECT_ID=$PROJECT_ID
Environment=SUBSCRIPTION_ID=$SUBSCRIPTION_ID
Environment=PYTHONUNBUFFERED=1
ExecStart=$APP_DIR/venv/bin/python $APP_DIR/listener.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable hw10-listener
systemctl restart hw10-listener
