import os
from pathlib import Path
from urllib.parse import unquote, urlparse

from dotenv import load_dotenv

BASE_DIR = Path(__file__).resolve().parent.parent

# Own .env first; the Node API's .env fills the gaps so both servers share the database and JWT secret.
load_dotenv(BASE_DIR / ".env")
load_dotenv(BASE_DIR.parent / "api" / ".env")

JWT_SECRET = os.environ.get("JWT_SECRET") or "dev-secret-change-me"
JWT_TTL_DAYS = 30
ALLOW_REGISTRATION = os.environ.get("ALLOW_REGISTRATION") != "false"
GOOGLE_CLIENT_ID = os.environ.get("GOOGLE_CLIENT_ID", "").strip()

# Django's own signing key; nothing in this API uses sessions or CSRF.
SECRET_KEY = os.environ.get("DJANGO_SECRET_KEY") or JWT_SECRET
DEBUG = os.environ.get("DJANGO_DEBUG") == "true"
ALLOWED_HOSTS = os.environ.get("ALLOWED_HOSTS", "*").split(",")

INSTALLED_APPS = [
    "corsheaders",
    "rest_framework",
    "expenses",
]

MIDDLEWARE = [
    "corsheaders.middleware.CorsMiddleware",
    "django.middleware.common.CommonMiddleware",
]

ROOT_URLCONF = "config.urls"
WSGI_APPLICATION = "config.wsgi.application"
APPEND_SLASH = False


def _database(url: str) -> dict:
    u = urlparse(url)
    if u.scheme == "sqlite":
        raw_path = unquote(url.split("://", 1)[1]) if "://" in url else unquote(u.path)
        if raw_path in ("/:memory:", ":memory:"):
            name = ":memory:"
        elif raw_path.startswith("//"):
            name = raw_path[1:]
        else:
            rel = raw_path.lstrip("/")
            name = str((BASE_DIR / rel).resolve())
        return {
            "ENGINE": "django.db.backends.sqlite3",
            "NAME": name,
            "OPTIONS": {"timeout": 20},
        }
    return {
        "ENGINE": "django.db.backends.postgresql",
        "NAME": unquote(u.path.lstrip("/")),
        "USER": unquote(u.username or ""),
        "PASSWORD": unquote(u.password or ""),
        "HOST": u.hostname or "localhost",
        "PORT": str(u.port or 5432),
        "CONN_MAX_AGE": 60,
        "CONN_HEALTH_CHECKS": True,
    }


DATABASES = {
    "default": _database(os.environ.get("DATABASE_URL") or "sqlite:///db.sqlite3")
}
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

USE_TZ = True
TIME_ZONE = "UTC"
USE_I18N = False

# Same policy as the Node API: reflect any origin (tighten before a public deployment).
CORS_ALLOW_ALL_ORIGINS = True
CORS_ALLOW_CREDENTIALS = True
CORS_EXPOSE_HEADERS = ["X-Total-Count"]

DATA_UPLOAD_MAX_MEMORY_SIZE = 5 * 1024 * 1024
FILE_UPLOAD_MAX_MEMORY_SIZE = 25 * 1024 * 1024

REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": ["expenses.auth.JwtAuthentication"],
    "DEFAULT_PERMISSION_CLASSES": ["expenses.auth.IsSignedIn"],
    "DEFAULT_RENDERER_CLASSES": ["expenses.http.ApiJsonRenderer"],
    "DEFAULT_PARSER_CLASSES": [
        "rest_framework.parsers.JSONParser",
        "rest_framework.parsers.MultiPartParser",
        "rest_framework.parsers.FormParser",
    ],
    "EXCEPTION_HANDLER": "expenses.http.exception_handler",
    "UNAUTHENTICATED_USER": None,
    "UNAUTHENTICATED_TOKEN": None,
}

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "handlers": {"console": {"class": "logging.StreamHandler"}},
    "loggers": {"expenses": {"handlers": ["console"], "level": "INFO"}},
}
