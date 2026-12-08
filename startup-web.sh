#!/bin/bash
set -e

MD="http://metadata.google.internal/computeMetadata/v1"
md() { curl -sf -H "Metadata-Flavor: Google" "$MD/$1"; }
token() { md instance/service-accounts/default/token | python3 -c 'import sys, json; print(json.load(sys.stdin)["access_token"])'; }
fetch() { curl -sf -H "Authorization: Bearer $(token)" "https://storage.googleapis.com/storage/v1/b/$ARTIFACTS/o/$1?alt=media" -o "$APP_DIR/$1"; }

PROJECT_ID=$(md project/project-id)
ARTIFACTS=$(md instance/attributes/artifacts-bucket)
DATA_BUCKET=$(md instance/attributes/data-bucket)
TOPIC_ID=$(md instance/attributes/topic-id)
DB_INSTANCE=$(md instance/attributes/db-instance)
DB_NAME=$(md instance/attributes/db-name)
DB_USER=$(md instance/attributes/db-user)
DB_SECRET=$(md instance/attributes/db-secret)
APP_DIR=/opt/hw10

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y python3-venv

mkdir -p "$APP_DIR"
for f in server.py requirements-web.txt show_tables.py; do
  until fetch "$f"; do sleep 5; done
done

python3 -m venv "$APP_DIR/venv"
"$APP_DIR/venv/bin/pip" install -r "$APP_DIR/requirements-web.txt"

secret() { curl -sf -H "Authorization: Bearer $(token)" "https://secretmanager.googleapis.com/v1/projects/$PROJECT_ID/secrets/$DB_SECRET/versions/latest:access" | python3 -c 'import sys, json, base64; print(base64.b64decode(json.load(sys.stdin)["payload"]["data"]).decode())'; }
until DB_PASSWORD=$(secret); do
  sleep 5
done

umask 077
cat > /etc/hw10-web.env <<EOF
PROJECT_ID=$PROJECT_ID
BUCKET_NAME=$DATA_BUCKET
TOPIC_ID=$TOPIC_ID
DB_INSTANCE=$DB_INSTANCE
DB_NAME=$DB_NAME
DB_USER=$DB_USER
DB_PASSWORD=$DB_PASSWORD
PORT=80
PYTHONUNBUFFERED=1
EOF
umask 022

cat > /etc/systemd/system/hw10-web.service <<EOF
[Unit]
Description=CS528 HW10 web server
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$APP_DIR
EnvironmentFile=/etc/hw10-web.env
ExecStart=$APP_DIR/venv/bin/python $APP_DIR/server.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable hw10-web
systemctl restart hw10-web
