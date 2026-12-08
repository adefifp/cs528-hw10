import json
import os
from datetime import datetime, timezone

from google.cloud import pubsub_v1

PROJECT_ID = os.environ.get("PROJECT_ID", "adefifp22909")
SUBSCRIPTION_ID = os.environ.get("SUBSCRIPTION_ID", "hw10-forbidden-requests-sub")


def callback(message):
    try:
        data = json.loads(message.data.decode("utf-8"))
    except Exception:
        data = {"raw": message.data.decode("utf-8", "replace")}
    now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    print(f"[{now}] FORBIDDEN REQUEST: country={data.get('country')} "
          f"file={data.get('file')} client_ip={data.get('client_ip')} "
          f"served_by={data.get('zone')}", flush=True)
    message.ack()


def main():
    subscriber = pubsub_v1.SubscriberClient()
    path = subscriber.subscription_path(PROJECT_ID, SUBSCRIPTION_ID)
    print(f"Listening on {path}", flush=True)
    future = subscriber.subscribe(path, callback=callback)
    with subscriber:
        future.result()


if __name__ == "__main__":
    main()
