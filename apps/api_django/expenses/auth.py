"""JWT sessions and bcrypt passwords, interchangeable with those issued by the Node API."""

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

import bcrypt
import jwt
from django.conf import settings
from rest_framework.authentication import BaseAuthentication
from rest_framework.exceptions import AuthenticationFailed, NotAuthenticated
from rest_framework.permissions import BasePermission

BCRYPT_ROUNDS = 12


@dataclass(frozen=True)
class Principal:
    id: str
    email: str | None
    is_authenticated: bool = True


def sign_token(user_id: str, email: str) -> str:
    now = datetime.now(timezone.utc)
    payload = {
        "sub": str(user_id),
        "email": email,
        "iat": now,
        "exp": now + timedelta(days=settings.JWT_TTL_DAYS),
    }
    return jwt.encode(payload, settings.JWT_SECRET, algorithm="HS256")


def _password_bytes(password: str) -> bytes:
    # bcrypt only reads 72 bytes. bcryptjs cuts silently; the Python library raises instead.
    return password.encode("utf-8")[:72]


def hash_password(password: str) -> str:
    return bcrypt.hashpw(_password_bytes(password), bcrypt.gensalt(BCRYPT_ROUNDS)).decode("ascii")


def check_password(password: str, password_hash: str) -> bool:
    if not password_hash or not password_hash.startswith("$2"):
        return False
    return bcrypt.checkpw(_password_bytes(password), password_hash.encode("ascii"))


class JwtAuthentication(BaseAuthentication):
    def authenticate(self, request):
        header = request.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        try:
            payload = jwt.decode(
                header[7:],
                settings.JWT_SECRET,
                algorithms=["HS256"],
                options={"require": ["sub", "exp"]},
            )
        except jwt.PyJWTError:
            raise AuthenticationFailed("Invalid or expired token")
        return Principal(id=payload["sub"], email=payload.get("email")), None

    def authenticate_header(self, request):
        return "Bearer"


class IsSignedIn(BasePermission):
    def has_permission(self, request, view):
        if request.user is None:
            raise NotAuthenticated("Unauthorized")
        return True
