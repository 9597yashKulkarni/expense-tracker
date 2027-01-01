"""Default categories, slugs, and the rule that a category's kind must fit the direction."""

import re
import unicodedata

from ..http import ApiError
from ..models import Category
from .category_data import HEURISTICS, SYSTEM_CATEGORIES, SYSTEM_SLUG_KIND

_WHOLE_WORD_MAX = 4


def kind_for(direction: str) -> str:
    return "income" if direction == "credit" else "expense"


def seed_categories(user_id):
    Category.objects.bulk_create(
        [
            Category(user_id=user_id, slug=slug, name=name, kind=kind, icon=icon, is_system=True)
            for slug, name, kind, icon in SYSTEM_CATEGORIES
        ],
        ignore_conflicts=True,
    )


def ensure_system_categories(user_id):
    """Existing users pick up defaults added after they registered."""
    have = Category.objects.filter(user_id=user_id, slug__in=list(SYSTEM_SLUG_KIND)).count()
    if have < len(SYSTEM_CATEGORIES):
        seed_categories(user_id)


def slugify(name: str) -> str:
    base = unicodedata.normalize("NFKD", str(name).lower())
    base = re.sub("[\u0300-\u036f]", "", base).replace("&", " and ")
    base = re.sub(r"[^a-z0-9]+", "-", base).strip("-")[:60].rstrip("-")
    return base or "category"


def unique_slug(base: str, taken) -> str:
    candidate, n = base, 2
    while candidate in taken:
        candidate, n = f"{base}-{n}", n + 1
    return candidate


def assert_category_fits(user_id, category_id, direction: str):
    """Spending needs an expense category, money received an income one."""
    if not category_id:
        return
    cat = Category.objects.filter(id=category_id, user_id=user_id).first()
    if not cat:
        raise ApiError(400, "Invalid category")
    if direction == "debit" and cat.kind != "expense":
        raise ApiError(
            400, f"“{cat.name}” is an income category — use Transport, Food, etc. for spending."
        )
    if direction == "credit" and cat.kind != "income":
        raise ApiError(
            400,
            f"“{cat.name}” is an expense category — use Salary or Other income for money received.",
        )


def _matcher(keyword: str) -> str:
    word = keyword.removesuffix("|")
    whole = keyword.endswith("|") or len(word) <= _WHOLE_WORD_MAX
    return f"(?<![a-z0-9]){re.escape(word)}" + ("(?![a-z0-9])" if whole else "")


_COMPILED = [
    (slug, SYSTEM_SLUG_KIND.get(slug, "expense"), re.compile("|".join(map(_matcher, keywords))))
    for slug, keywords in HEURISTICS
]


def match_heuristic_slug(payee=None, note=None, raw_text=None, direction="debit"):
    """Built-in category for a narration, or None. A bare "upi/" or "neft" never matches."""
    hay = f"{payee or ''} {note or ''} {raw_text or ''}".lower()
    if not hay.strip():
        return None
    kind = kind_for(direction)
    for slug, rule_kind, pattern in _COMPILED:
        if rule_kind == kind and pattern.search(hay):
            return slug
    return None
