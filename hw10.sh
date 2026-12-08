#!/bin/bash
set -uo pipefail

ZONE_A="us-central1-a"
REGION="us-central1"

lb_ip() { terraform output -raw lb_ip; }

case "${1:-}" in
  deploy)
    terraform init
    terraform apply
    ;;
  health)
    gcloud compute backend-services get-health hw10-backend --region="$REGION"
    ;;
  curls)
    IP=$(lb_ip)
    echo "== GET 200"; curl -si "http://$IP/files/0.html" | head -7
    echo "== POST 200"; curl -si -X POST -H "Content-Type: application/json" -d '{"filename": "files/1.html"}' "http://$IP/" | head -7
    echo "== GET 404"; curl -si "http://$IP/files/99999.html"; echo
    for m in PUT DELETE CONNECT OPTIONS TRACE PATCH; do
      echo "== $m"; curl -si -X "$m" "http://$IP/files/0.html" | grep -E '^HTTP|^X-Zone|Not Implemented'
    done
    echo "== HEAD"; curl -sI "http://$IP/files/0.html" | grep -E '^HTTP|^X-Zone'
    echo "== Iran 400"; curl -si -H "X-country: Iran" "http://$IP/files/0.html"; echo
    ;;
  listener)
    gcloud compute ssh hw10-listener --zone="$ZONE_A" --command='sudo journalctl -u hw10-listener -f'
    ;;
  client)
    BIN="${2:?usage: ./hw10.sh client <path-to-linux-http-client> [num-requests]}"
    N="${3:-20}"
    gcloud compute scp "$BIN" hw10-listener:~/http-client --zone="$ZONE_A"
    gcloud compute ssh hw10-listener --zone="$ZONE_A" \
      --command="chmod +x http-client && time ./http-client -d $(lb_ip) -p 80 -b none -w files -n $N -i 11999"
    ;;
  tables)
    gcloud compute ssh hw10-web-a --zone="$ZONE_A" \
      --command="sudo bash -c 'set -a; . /etc/hw10-web.env; /opt/hw10/venv/bin/python /opt/hw10/show_tables.py'"
    ;;
  failover-client)
    gcloud compute ssh hw10-listener --zone="$ZONE_A" \
      --command="/opt/hw10/venv/bin/python /opt/hw10/client.py $(lb_ip)"
    ;;
  failover-stop)
    echo "stop sent:     $(date -u +%T.%3N) UTC"
    gcloud compute instances stop hw10-web-a --zone="$ZONE_A"
    echo "stop finished: $(date -u +%T.%3N) UTC"
    ;;
  failover-start)
    echo "start sent:     $(date -u +%T.%3N) UTC"
    gcloud compute instances start hw10-web-a --zone="$ZONE_A"
    echo "start finished: $(date -u +%T.%3N) UTC"
    ;;
  cleanup)
    terraform destroy
    if gcloud sql instances describe hw5-db-instance >/dev/null 2>&1; then
      gcloud sql instances patch hw5-db-instance --activation-policy=NEVER --quiet
    fi
    ;;
  leftovers)
    echo "== VMs";              gcloud compute instances list --filter="name~hw10"
    echo "== disks";            gcloud compute disks list --filter="name~hw10"
    echo "== addresses";        gcloud compute addresses list --filter="name~hw10"
    echo "== forwarding rules"; gcloud compute forwarding-rules list --filter="name~hw10"
    echo "== backend services"; gcloud compute backend-services list --filter="name~hw10"
    echo "== instance groups";  gcloud compute instance-groups list --filter="name~hw10"
    echo "== firewall rules";   gcloud compute firewall-rules list --filter="name~hw10"
    echo "== SQL instances";    gcloud sql instances list
    echo "== Pub/Sub topics";   gcloud pubsub topics list --filter="name~hw10"
    echo "== secrets";          gcloud secrets list --filter="name~hw10"
    echo "== service accounts"; gcloud iam service-accounts list --filter="email~hw10"
    echo "== buckets";          gcloud storage ls | grep hw10 || true
    ;;
  *)
    echo "usage: ./hw10.sh {deploy|health|curls|listener|client <bin> [n]|tables|failover-client|failover-stop|failover-start|cleanup|leftovers}"
    exit 1
    ;;
esac
