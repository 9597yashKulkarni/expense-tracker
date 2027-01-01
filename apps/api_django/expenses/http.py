"""Response format shared by every endpoint: `{"error": ...}` bodies and JavaScript-style JSON values."""

import logging
from datetime import date, datetime, timezone
from decimal import Decimal
from uuid import UUID

from django.http import Http404
from rest_framework import exceptions
from rest_framework.renderers import JSONRenderer
from rest_framework.response import Response

from .jscompat import plain_number

log = logging.getLogger("expenses")


class ApiError(Exception):
    """An expected failure. `error` is the message (or validation detail); extras join the body."""

    def __init__(self, status: int, error, **extra):
        super().__init__(error if isinstance(error, str) else "Invalid request")
        self.status = status
        self.error = error
        self.extra = extra


def to_wire(value):
    if isinstance(value, dict):
        return {k: to_wire(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [to_wire(v) for v in value]
    if isinstance(value, float):
        return plain_number(value)
    if isinstance(value, Decimal):
        return plain_number(float(value))
    if isinstance(value, datetime):
        utc = value.astimezone(timezone.utc)
        return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, UUID):
        return str(value)
    return value


class ApiJsonRenderer(JSONRenderer):
    def render(self, data, accepted_media_type=None, renderer_context=None):
        return super().render(to_wire(data), accepted_media_type, renderer_context)


def exception_handler(exc, context):
    if isinstance(exc, ApiError):
        return Response({"error": exc.error, **exc.extra}, status=exc.status)
    if isinstance(exc, (exceptions.NotAuthenticated, exceptions.AuthenticationFailed)):
        return Response({"error": str(exc.detail)}, status=401)
    if isinstance(exc, Http404):
        return Response({"error": "Not found"}, status=404)
    if isinstance(exc, exceptions.APIException):
        return Response({"error": str(exc.detail)}, status=exc.status_code)
    log.exception("Unhandled error in %s", context["request"].path)
    return Response({"error": "Internal server error"}, status=500)
