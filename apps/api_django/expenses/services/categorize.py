"""Pick a category: user rules -> history of the same merchant -> built-in keywords -> none."""

from dataclasses import dataclass

from ..db import query
from ..models import Category
from .categories import ensure_system_categories, kind_for, match_heuristic_slug
from .merchant import is_usable_key, merchant_key

HISTORY_MIN_SHARE = 0.6


@dataclass(frozen=True)
class Resolution:
    category_id: str | None
    source: str | None  # 'rule' | 'history' | 'heuristic'
    merchant_key: str


@dataclass
class Sample:
    category_id: str
    n: int
    last: str | None


def pick_from_history(samples, min_share=HISTORY_MIN_SHARE):
    """The category holding at least `min_share` of the samples (ties: most recently used)."""
    total = sum(s.n for s in samples)
    if not total:
        return None
    top = max(samples, key=lambda s: (s.n, s.last or ""))
    return top.category_id if top.n / total >= min_share else None


class Categorizer:
    """Caches rules, category ids and merchant history for one request or import.

    `bulk=True` loads the whole history once; otherwise it is read per merchant.
    """

    def __init__(self, user_id, bulk=False):
        self.user_id = user_id
        self.bulk = bulk
        self._rules = {}
        self._slug_ids = None
        self._history = None if bulk else {}

    def _rules_for(self, kind):
        if kind not in self._rules:
            rows = query(
                """SELECT r.category_id, r.match_type, r.match_value
                   FROM category_rules r
                   JOIN categories c ON c.id = r.category_id AND c.user_id = r.user_id
                   WHERE r.user_id = $1 AND c.kind = $2
                   ORDER BY r.priority DESC, r.created_at ASC""",
                [self.user_id, kind],
            ).rows
            self._rules[kind] = [
                (r["category_id"], r["match_type"], r["match_value"].lower())
                for r in rows
                if r["match_value"]
            ]
        return self._rules[kind]

    def _category_id(self, kind, slug):
        if self._slug_ids is None:
            ensure_system_categories(self.user_id)
            self._slug_ids = {
                (c.kind, c.slug): str(c.id) for c in Category.objects.filter(user_id=self.user_id)
            }
        return self._slug_ids.get((kind, slug))

    def _load_history(self):
        self._history = {}
        for r in query(
            """SELECT t.merchant_key, c.kind, t.category_id, COUNT(*) AS n, MAX(t.booked_at) AS last
               FROM transactions t JOIN categories c ON c.id = t.category_id
               WHERE t.user_id = $1 AND t.needs_review = false
                 AND t.merchant_key IS NOT NULL AND t.merchant_key <> ''
               GROUP BY t.merchant_key, c.kind, t.category_id""",
            [self.user_id],
        ).rows:
            self._history.setdefault((r["merchant_key"], r["kind"]), []).append(
                Sample(r["category_id"], r["n"], r["last"])
            )

    def _samples(self, key, kind):
        if self._history is None:
            self._load_history()
        if (key, kind) in self._history or self.bulk:
            return self._history.get((key, kind), [])
        rows = query(
            """SELECT t.category_id, COUNT(*) AS n, MAX(t.booked_at) AS last
               FROM transactions t JOIN categories c ON c.id = t.category_id
               WHERE t.user_id = $1 AND t.merchant_key = $2 AND c.kind = $3 AND t.needs_review = false
               GROUP BY t.category_id""",
            [self.user_id, key, kind],
        ).rows
        self._history[key, kind] = [Sample(r["category_id"], r["n"], r["last"]) for r in rows]
        return self._history[key, kind]

    def remember(self, key, direction, category_id, booked_at):
        """Keep the cache in step with a row inserted during an import."""
        if not category_id or not is_usable_key(key):
            return
        if self._history is None:
            self._load_history()
            return  # the new row is already in the database, so it was just counted
        samples = self._history.setdefault((key, kind_for(direction)), [])
        for s in samples:
            if s.category_id == str(category_id):
                s.n += 1
                s.last = max(s.last or "", str(booked_at))
                return
        samples.append(Sample(str(category_id), 1, str(booked_at)))

    def resolve(self, *, payee=None, note=None, raw_text=None, direction="debit", key=None) -> Resolution:
        kind = kind_for(direction)
        key = merchant_key(payee, raw_text) if key is None else key
        haystacks = {
            "payee_contains": (payee or "").lower(),
            "note_contains": (note or "").lower(),
            "raw_contains": (raw_text or "").lower(),
        }
        for category_id, match_type, needle in self._rules_for(kind):
            if needle in haystacks.get(match_type, ""):
                return Resolution(category_id, "rule", key)
        if is_usable_key(key):
            picked = pick_from_history(self._samples(key, kind))
            if picked:
                return Resolution(picked, "history", key)
        slug = match_heuristic_slug(payee, note, raw_text, direction)
        category_id = self._category_id(kind, slug) if slug else None
        return Resolution(category_id, "heuristic" if category_id else None, key)
