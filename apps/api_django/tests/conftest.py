import itertools

import pytest
from rest_framework.test import APIClient

_numbers = itertools.count(1)


class Api:
    """A signed-in user. Methods return the decoded body after checking the status."""

    def __init__(self, name):
        self.http = APIClient(raise_request_exception=False)
        body = {"email": f"u{next(_numbers)}@test.example", "password": "password-123", "displayName": name}
        signed_up = self.post("/auth/register", body, 201)
        self.id = signed_up["user"]["id"]
        self.http.credentials(HTTP_AUTHORIZATION=f"Bearer {signed_up['token']}")

    def _call(self, method, path, body, status, fmt="json"):
        self.last = getattr(self.http, method)(path, body, format=fmt)
        assert self.last.status_code == status, self.last.content
        return self.last.json() if self.last.content else None

    def get(self, path, status=200):
        return self._call("get", path, None, status)

    def post(self, path, body=None, status=200):
        return self._call("post", path, body or {}, status)

    def patch(self, path, body, status=200):
        return self._call("patch", path, body, status)

    def put(self, path, body, status=200):
        return self._call("put", path, body, status)

    def delete(self, path, status=200):
        return self._call("delete", path, None, status)

    def upload(self, path, file, status=200, **form):
        return self._call("post", path, {"file": file, **form}, status, fmt="multipart")

    def account(self, name="Savings", **extra):
        return self.post("/accounts", {"name": name, "kind": "savings", **extra}, 201)["id"]

    def txn(self, account_id, amount, direction="debit", day="2026-06-01", payee="Shop", **extra):
        body = {"accountId": account_id, "amount": amount, "direction": direction, "bookedAt": day}
        return self.post("/transactions", {**body, "payee": payee, **extra}, 201)

    def categories(self):
        return {c["slug"]: c["id"] for c in self.get("/categories")}


@pytest.fixture
def signup(db):
    return Api


@pytest.fixture
def user(signup):
    return signup("Asha")


@pytest.fixture
def family(signup):
    """Owner and member of one household; nothing shared yet."""
    owner, member = signup("Yash Test"), signup("Gauri Vivek Ballal")
    owner.post("/household", {"name": "Home"}, 201)
    member.post("/household/join", {"code": owner.post("/household/invites", {}, 201)["code"]})
    return owner, member
