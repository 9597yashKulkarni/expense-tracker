"""Helpers shared by the endpoint modules."""

import re

from ..fields import is_uuid
from ..http import ApiError

ACCOUNT_KINDS = ["savings", "current", "credit", "upi", "cash", "mf", "demat", "fd", "loan", "other"]
ACCOUNT_PURPOSES = ["expense", "investment", "liability"]
DIRECTIONS = ["debit", "credit"]

MB = 1024 * 1024


def path_id(value, message="Not found", status=404) -> str:
    """An id from the URL. A malformed one cannot exist, so it is reported like a missing row."""
    if not is_uuid(value):
        raise ApiError(status, message)
    return value.lower()


def int_param(request, name, default, low, high=None) -> int:
    """Leading integer of a query parameter, clamped; missing, zero or unreadable means the default."""
    m = re.match(r"\s*([+-]?[0-9]+)", request.query_params.get(name) or "")
    n = max((int(m[1]) if m else 0) or default, low)
    return n if high is None else min(n, high)


def body(request) -> dict:
    """The JSON object sent, or {} when there is no usable body."""
    return request.data if hasattr(request.data, "get") else {}


def form_flag(request, name) -> bool:
    return str(body(request).get(name) or "").lower() == "true"


def uploaded_file(request, max_mb: int):
    """The multipart field "file", or None."""
    file = request.FILES.get("file")
    if file and file.size > max_mb * MB:
        raise ApiError(413, f"File is larger than {max_mb} MB", code="FILE_TOO_LARGE")
    return file
