from django.conf import settings
from django.core.validators import EmailValidator
from django.db import IntegrityError, transaction
from google.auth.transport import requests as google_requests
from google.oauth2 import id_token as google_id_token
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..auth import check_password, hash_password, sign_token
from ..fields import Str, parse
from ..http import ApiError
from ..models import User
from ..services.categories import seed_categories


class RegisterInput(serializers.Serializer):
    email = Str(max_length=320, validators=[EmailValidator()])
    password = Str(min_length=8, max_length=128)
    displayName = Str(min_length=1, max_length=120)


class LoginInput(serializers.Serializer):
    email = Str(validators=[EmailValidator()])
    password = Str(min_length=1)


class GoogleLoginInput(serializers.Serializer):
    idToken = Str(min_length=10)


def _session(user: User) -> dict:
    return {
        "token": sign_token(user.id, user.email),
        "user": {"id": user.id, "email": user.email, "displayName": user.display_name},
    }


class Public(APIView):
    authentication_classes = []
    permission_classes = []


class Register(Public):
    def post(self, request):
        if not settings.ALLOW_REGISTRATION:
            raise ApiError(403, "Registration is disabled")
        d = parse(RegisterInput, request.data, error="Invalid registration details")
        email = d["email"].lower()
        taken = ApiError(409, "Email already registered")
        if User.objects.filter(email=email).exists():
            raise taken
        try:
            with transaction.atomic():
                user = User.objects.create(
                    email=email,
                    password_hash=hash_password(d["password"]),
                    display_name=d["displayName"].strip(),
                )
                seed_categories(user.id)
        except IntegrityError:
            raise taken
        return Response(_session(user), status=201)


class Login(Public):
    def post(self, request):
        d = parse(LoginInput, request.data, error="Invalid email or password")
        user = User.objects.filter(email=d["email"].lower()).first()
        if not user or not check_password(d["password"], user.password_hash):
            raise ApiError(401, "Invalid email or password")
        return Response(_session(user))


class AuthConfig(Public):
    def get(self, request):
        return Response({"googleClientId": settings.GOOGLE_CLIENT_ID or None})


def _verify_google_token(token: str) -> dict:
    return google_id_token.verify_oauth2_token(
        token,
        google_requests.Request(),
        settings.GOOGLE_CLIENT_ID,
    )


class GoogleLogin(Public):
    def post(self, request):
        if not settings.GOOGLE_CLIENT_ID:
            raise ApiError(503, "Google sign-in is not configured")
        d = parse(GoogleLoginInput, request.data, error="Invalid Google sign-in token")
        try:
            info = _verify_google_token(d["idToken"])
        except Exception:
            raise ApiError(401, "Invalid or expired Google token")
        email = (info.get("email") or "").strip().lower()
        if not email or not info.get("email_verified"):
            raise ApiError(401, "Google account email is not verified")
        user = User.objects.filter(email=email).first()
        if user:
            return Response(_session(user))
        if not settings.ALLOW_REGISTRATION:
            raise ApiError(403, "Registration is disabled")
        display_name = (info.get("name") or email.split("@")[0]).strip()[:120] or email
        try:
            with transaction.atomic():
                user = User.objects.create(
                    email=email,
                    password_hash="!google",
                    display_name=display_name,
                )
                seed_categories(user.id)
        except IntegrityError:
            user = User.objects.get(email=email)
        return Response(_session(user), status=201)


class Me(APIView):
    def get(self, request):
        user = User.objects.filter(id=request.user.id).first()
        if not user:
            raise ApiError(404, "User not found")
        return Response(
            {
                "id": user.id,
                "email": user.email,
                "displayName": user.display_name,
                "createdAt": user.created_at,
            }
        )
