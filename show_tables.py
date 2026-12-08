import os

import sqlalchemy
from google.cloud.sql.connector import Connector

COLUMNS = ["id", "logged_at", "zone", "method", "requested_file", "status_code", "country",
           "client_ip", "gender", "age", "income", "is_banned", "request_time"]


def main():
    connector = Connector()
    engine = sqlalchemy.create_engine(
        "mysql+pymysql://",
        creator=lambda: connector.connect(os.environ["DB_INSTANCE"], "pymysql",
                                          user=os.environ["DB_USER"],
                                          password=os.environ["DB_PASSWORD"],
                                          db=os.environ["DB_NAME"]),
    )
    with engine.connect() as conn:
        for table in ("requests", "error_requests"):
            rows = conn.execute(sqlalchemy.text(
                f"SELECT {', '.join(COLUMNS)} FROM {table} ORDER BY id")).fetchall()
            cells = [[str(v) for v in r] for r in rows]
            widths = [max([len(c)] + [len(r[i]) for r in cells]) for i, c in enumerate(COLUMNS)]
            print(f"\n== {table} ({len(rows)} rows)")
            print("  ".join(c.ljust(w) for c, w in zip(COLUMNS, widths)))
            print("  ".join("-" * w for w in widths))
            for r in cells:
                print("  ".join(v.ljust(w) for v, w in zip(r, widths)))
    connector.close()


if __name__ == "__main__":
    main()
