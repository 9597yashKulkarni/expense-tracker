"""Settings for pytest: an isolated in-memory SQLite database by default.

Set TEST_DATABASE_URL (e.g. postgres://localhost:5432/expense_tracker) to test against PostgreSQL.
"""

import os

os.environ["DATABASE_URL"] = os.environ.get("TEST_DATABASE_URL") or "sqlite:///:memory:"
os.environ["ALLOW_REGISTRATION"] = "true"

from .settings import *  # noqa: E402, F403
