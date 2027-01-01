import json
from pathlib import Path

from django.core.management.base import BaseCommand

from expenses.services.categories import match_heuristic_slug

DATA = Path(__file__).resolve().parents[2] / "data" / "categorisation_eval.json"


def evaluate() -> dict:
    """Run the built-in keywords over hand-written narrations.

    The people who wrote the keywords wrote the examples too, so this is an optimistic regression
    gauge, not real-world accuracy.
    """
    rows = json.loads(DATA.read_text("utf-8"))
    counts = {"labelled": 0, "assigned": 0, "correct": 0, "ambiguous": 0, "false": 0}
    misses = []
    for row in rows:
        text, direction, expected = row["text"], row["direction"], row.get("expected")
        got = match_heuristic_slug(text, None, text, direction)
        counts["labelled" if expected else "ambiguous"] += 1
        if expected:
            counts["assigned"] += bool(got)
            counts["correct"] += got == expected
        else:
            counts["false"] += bool(got)
        if got != (expected or None):
            misses.append(f'{direction} "{text}": expected {expected}, got {got}')
    return {**counts, "misses": misses}


class Command(BaseCommand):
    help = "Score the built-in category keywords on synthetic narrations."

    def handle(self, verbosity=1, **options):
        r = evaluate()

        def ratio(a, b):
            return f"{a}/{b} = {100 * a / b:.1f}%" if b else "n/a"

        self.stdout.write(f"labelled rows assigned:      {ratio(r['assigned'], r['labelled'])}")
        self.stdout.write(f"correct among assigned:      {ratio(r['correct'], r['assigned'])}")
        self.stdout.write(f"correct of labelled rows:    {ratio(r['correct'], r['labelled'])}")
        self.stdout.write(f"ambiguous rows categorised:  {r['false']}/{r['ambiguous']}")
        if verbosity > 1:
            self.stdout.write("\n".join(r["misses"]))
