import os
DB_CONFIG = {
    "host": os.environ.get("DB_HOST", "localhost"),
    "port": os.environ.get("DB_PORT", "5432"),
    "dbname": os.environ.get("DB_NAME", "film"),
    "user": os.environ.get("DB_USER", "postgres"),
    "password": os.environ.get("DB_PASSWORD", "root"),
}

REDIS_HOST = os.environ.get("REDIS_HOST", "localhost")
REDIS_PORT = int(os.environ.get("REDIS_PORT", "6379"))

GATEWAY_URL = os.environ.get("GATEWAY_URL", "http://localhost:5154")
GATEWAY_API_KEY = os.environ.get("GATEWAY_API_KEY", "cinema-secret-key-2026")