import json
import mimetypes
import os

import requests
import sqlalchemy
from flask import Flask, request, Response
from google.cloud import storage
from google.cloud import pubsub_v1
from google.cloud import logging as cloud_logging
from google.cloud.exceptions import NotFound

app = Flask(__name__)

PROJECT_ID = os.environ.get("PROJECT_ID", "adefifp22909")
BUCKET_NAME = os.environ.get("BUCKET_NAME", "cs528-pagerank-eddielu-1790373540")
TOPIC_ID = os.environ.get("TOPIC_ID", "hw10-forbidden-requests")
DB_INSTANCE = os.environ.get("DB_INSTANCE", "")
DB_NAME = os.environ.get("DB_NAME", "hw10")
DB_USER = os.environ.get("DB_USER", "hw10-app")
DB_PASSWORD = os.environ.get("DB_PASSWORD", "")

ALLOWED_METHODS = {"GET", "POST"}

BANNED_COUNTRIES = {
    "North Korea", "Iran", "Cuba", "Myanmar",
    "Iraq", "Libya", "Sudan", "Zimbabwe", "Syria"
}

COLUMNS = ("zone", "method", "requested_file", "status_code", "country", "client_ip",
           "gender", "age", "income", "is_banned", "request_time")

TABLE_SQL = """
CREATE TABLE IF NOT EXISTS {name} (
    id BIGINT AUTO_INCREMENT PRIMARY KEY,
    logged_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
    zone VARCHAR(32),
    method VARCHAR(16),
    requested_file VARCHAR(255),
    status_code INT,
    country VARCHAR(100),
    client_ip VARCHAR(64),
    gender VARCHAR(32),
    age VARCHAR(32),
    income VARCHAR(64),
    is_banned BOOLEAN,
    request_time VARCHAR(64)
)
"""


def get_zone():
    try:
        r = requests.get(
            "http://metadata.google.internal/computeMetadata/v1/instance/zone",
            headers={"Metadata-Flavor": "Google"},
            timeout=2,
        )
        r.raise_for_status()
        return r.text.rsplit("/", 1)[-1]
    except Exception:
        return "unknown"


ZONE = get_zone()

storage_client = storage.Client()
bucket = storage_client.bucket(BUCKET_NAME)

publisher = pubsub_v1.PublisherClient()
topic_path = publisher.topic_path(PROJECT_ID, TOPIC_ID)

logging_client = cloud_logging.Client()
logger = logging_client.logger("hw10-web-server")

engine = None


def log_structured(severity, message, extra=None):
    payload = {"component": "hw10-web-server", "zone": ZONE, "message": message}
    if extra:
        payload.update(extra)
    try:
        logger.log_struct(payload, severity=severity)
    except Exception as e:
        print(f"[ERROR] Cloud Logging failed: {e}", flush=True)
    print(f"[{severity}] {message}", flush=True)


def make_engine():
    from google.cloud.sql.connector import Connector

    connector = Connector()

    def getconn():
        return connector.connect(DB_INSTANCE, "pymysql", user=DB_USER,
                                 password=DB_PASSWORD, db=DB_NAME)

    return sqlalchemy.create_engine("mysql+pymysql://", creator=getconn,
                                    pool_size=5, max_overflow=5, pool_pre_ping=True)


def init_db():
    with engine.connect() as conn:
        got = conn.execute(sqlalchemy.text("SELECT GET_LOCK('hw10_schema', 60)")).scalar()
        try:
            for name in ("requests", "error_requests"):
                conn.execute(sqlalchemy.text(TABLE_SQL.format(name=name)))
            conn.commit()
        finally:
            if got:
                conn.execute(sqlalchemy.text("SELECT RELEASE_LOCK('hw10_schema')"))


def request_fields(filename, status_code):
    country = request.headers.get("X-country", "")
    return {
        "zone": ZONE,
        "method": request.method,
        "requested_file": filename or request.path,
        "status_code": status_code,
        "country": country,
        "client_ip": request.headers.get("X-client-IP", request.remote_addr),
        "gender": request.headers.get("X-gender", ""),
        "age": request.headers.get("X-age", ""),
        "income": request.headers.get("X-income", ""),
        "is_banned": country in BANNED_COUNTRIES,
        "request_time": request.headers.get("X-time", ""),
    }


def store_request(filename, status_code):
    if engine is None:
        return
    row = request_fields(filename, status_code)
    cols = ", ".join(COLUMNS)
    vals = ", ".join(f":{c}" for c in COLUMNS)
    try:
        with engine.begin() as conn:
            conn.execute(sqlalchemy.text(f"INSERT INTO requests ({cols}) VALUES ({vals})"), row)
            if status_code != 200:
                conn.execute(sqlalchemy.text(f"INSERT INTO error_requests ({cols}) VALUES ({vals})"), row)
    except Exception as e:
        log_structured("ERROR", f"Database insert failed: {e}")


def notify_forbidden(country, filename):
    message = {
        "country": country,
        "file": filename,
        "client_ip": request.headers.get("X-client-IP", request.remote_addr),
        "zone": ZONE,
    }
    try:
        publisher.publish(topic_path, json.dumps(message).encode("utf-8")).result(timeout=10)
    except Exception as e:
        log_structured("ERROR", f"Pub/Sub publish failed: {e}")


@app.before_request
def reject_unimplemented_methods():
    if request.method not in ALLOWED_METHODS:
        log_structured("ERROR", f"Unsupported HTTP method: {request.method}",
                       {"method": request.method, "path": request.path})
        store_request(request.path.lstrip("/"), 501)
        return Response(f"Method {request.method} Not Implemented",
                        status=501, mimetype="text/html")


@app.after_request
def add_zone_header(response):
    response.headers["X-Zone"] = ZONE
    return response


@app.route("/health", methods=["GET"])
def health():
    return Response("ok", status=200, mimetype="text/plain")


def fetch_file(filename):
    country = request.headers.get("X-country", "")
    if country in BANNED_COUNTRIES:
        log_structured("CRITICAL", f"Banned country request attempt from {country} for file {filename}",
                       {"country": country, "file": filename, "ip": request.remote_addr})
        notify_forbidden(country, filename)
        store_request(filename, 400)
        return Response(f"Bad Request: export to {country} is prohibited", status=400,
                        mimetype="text/html")

    try:
        content = bucket.blob(filename).download_as_bytes()
    except NotFound:
        log_structured("WARNING", f"File not found: {filename}", {"filename": filename})
        store_request(filename, 404)
        return Response(f"Error 404: File \"{filename}\" not found", status=404,
                        mimetype="text/html")
    except Exception as e:
        log_structured("ERROR", f"Internal error retrieving file: {e}")
        store_request(filename, 500)
        return Response("Internal server error", status=500, mimetype="text/html")

    content_type, _ = mimetypes.guess_type(filename)
    if not content_type:
        content_type = "text/html" if filename.endswith(".html") else "application/octet-stream"
    store_request(filename, 200)
    return Response(content, status=200, mimetype=content_type)


@app.route("/<path:filename>", methods=["GET"])
def handle_get(filename):
    return fetch_file(filename)


@app.route("/", methods=["POST"])
def handle_post():
    data = request.get_json(silent=True) or {}
    filename = data.get("filename") or request.form.get("filename")
    if not filename:
        store_request("", 400)
        return Response("Missing filename in POST body", status=400, mimetype="text/html")
    return fetch_file(filename)


def setup_database():
    global engine
    if not DB_INSTANCE:
        print("[WARNING] DB_INSTANCE not set; database logging disabled", flush=True)
        return
    engine = make_engine()
    init_db()
    print(f"[INFO] Database ready: {DB_INSTANCE}/{DB_NAME}", flush=True)


if __name__ == "__main__":
    setup_database()
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", 80)), threaded=True)
