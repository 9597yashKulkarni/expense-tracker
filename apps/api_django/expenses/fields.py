"""Strict serializer fields: a JSON string is not a number and a number is not a string.

DRF coerces by default ("450" -> 450.0, "yes" -> True). The existing API rejects such input.
"""

import math
import re
from collections.abc import Mapping
from uuid import UUID

from rest_framework import serializers

from .http import ApiError

_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)


def is_uuid(value) -> bool:
    return isinstance(value, str) and _UUID.fullmatch(value) is not None


def _json_type(value) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "boolean"
    if isinstance(value, (int, float)):
        return "number"
    if isinstance(value, str):
        return "string"
    return "array" if isinstance(value, list) else "object"


def _expected(what: str, value) -> serializers.ValidationError:
    return serializers.ValidationError(f"Expected {what}, received {_json_type(value)}")


class _Field:
    """Error wording the app already shows; `error_messages` on a field still wins."""

    expected = ""

    def __init__(self, **kwargs):
        messages = {"required": "Required", "null": f"Expected {self.expected}, received null"}
        kwargs["error_messages"] = {**messages, **kwargs.get("error_messages", {})}
        super().__init__(**kwargs)


class Str(_Field, serializers.CharField):
    expected = "string"

    def __init__(self, **kwargs):
        low = kwargs.get("min_length")
        kwargs.setdefault("trim_whitespace", False)
        kwargs.setdefault("allow_blank", not low)
        kwargs["error_messages"] = {
            "blank": f"String must contain at least {low or 1} character(s)",
            "min_length": "String must contain at least {min_length} character(s)",
            "max_length": "String must contain at most {max_length} character(s)",
            **kwargs.get("error_messages", {}),
        }
        super().__init__(**kwargs)

    def to_internal_value(self, data):
        if not isinstance(data, str):
            raise _expected("string", data)
        return super().to_internal_value(data)


class Choice(_Field, serializers.ChoiceField):
    def __init__(self, choices, **kwargs):
        self.expected = " | ".join(f"'{c}'" for c in choices)
        super().__init__(choices=choices, **kwargs)

    def to_internal_value(self, data):
        if not isinstance(data, str):
            raise _expected(self.expected, data)
        if data not in self.choices:
            raise serializers.ValidationError(
                f"Invalid enum value. Expected {self.expected}, received '{data}'"
            )
        return data


class Many(_Field, serializers.ListField):
    expected = "array"

    def to_internal_value(self, data):
        if not isinstance(data, list):
            raise _expected("array", data)
        return super().to_internal_value(data)


class Pattern(Str):
    def __init__(self, pattern: str, message: str = "Invalid", **kwargs):
        self._pattern = re.compile(pattern, re.ASCII)
        self._message = message
        super().__init__(**kwargs)

    def to_internal_value(self, data):
        value = super().to_internal_value(data)
        if not self._pattern.fullmatch(value):
            raise serializers.ValidationError(self._message)
        return value


def Day(**kwargs):
    return Pattern(r"\d{4}-\d{2}-\d{2}", **kwargs)


def Month(**kwargs):
    return Pattern(r"\d{4}-\d{2}", **kwargs)


class Num(_Field, serializers.Field):
    expected = "number"

    def __init__(self, *, gt=None, ge=None, le=None, integer=False, gt_message=None, **kwargs):
        self.gt, self.ge, self.le, self.integer = gt, ge, le, integer
        self.gt_message = gt_message or f"Number must be greater than {gt}"
        super().__init__(**kwargs)

    def to_internal_value(self, data):
        if isinstance(data, bool) or not isinstance(data, (int, float)) or not math.isfinite(data):
            raise _expected("number", data)
        if self.integer:
            if float(data) != int(data):
                raise serializers.ValidationError("Expected integer, received float")
            data = int(data)
        if self.gt is not None and not data > self.gt:
            raise serializers.ValidationError(self.gt_message)
        if self.ge is not None and data < self.ge:
            raise serializers.ValidationError(f"Number must be greater than or equal to {self.ge}")
        if self.le is not None and data > self.le:
            raise serializers.ValidationError(f"Number must be less than or equal to {self.le}")
        return data

    def to_representation(self, value):
        return value


class Bool(_Field, serializers.Field):
    expected = "boolean"

    def to_internal_value(self, data):
        if not isinstance(data, bool):
            raise _expected("boolean", data)
        return data

    def to_representation(self, value):
        return value


class Id(_Field, serializers.Field):
    expected = "string"

    def to_internal_value(self, data):
        if not isinstance(data, str):
            raise _expected("string", data)
        if not is_uuid(data):
            raise serializers.ValidationError("Invalid uuid")
        return str(UUID(data))

    def to_representation(self, value):
        return str(value)


def _messages(detail) -> list:
    if isinstance(detail, dict):
        return [m for v in detail.values() for m in _messages(v)]
    if isinstance(detail, list):
        return [m for v in detail for m in _messages(v)]
    return [str(detail)]


def validation_detail(serializer) -> dict:
    data, errors = serializer.initial_data, serializer.errors
    if not isinstance(data, Mapping):
        message = f"Expected object, received {_json_type(data)}"
        return {"formErrors": [message], "fieldErrors": {}}
    fields = {k: _messages(v) for k, v in errors.items()}
    form = fields.pop("non_field_errors", [])
    return {"formErrors": form, "fieldErrors": fields}


def parse(serializer_class, data, *, partial=False, error=None) -> dict:
    """Validated input, or ApiError 400 with per-field details (or the fixed `error` message)."""
    s = serializer_class(data=data, partial=partial)
    if not s.is_valid():
        raise ApiError(400, error if error is not None else validation_detail(s))
    return dict(s.validated_data)


def parse_first_message(serializer_class, data) -> dict:
    """Like parse(), but the error is the first message as plain text (household endpoints)."""
    s = serializer_class(data=data)
    if not s.is_valid():
        raise ApiError(400, (_messages(s.errors) or ["Invalid request"])[0])
    return dict(s.validated_data)
