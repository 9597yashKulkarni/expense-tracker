from django.core.management.base import BaseCommand

from expenses.models import Transaction
from expenses.services.merchant import merchant_key

BATCH = 1000


class Command(BaseCommand):
    help = "Fill merchant_key on transactions saved before that column existed. Safe to run again."

    def handle(self, **options):
        total = 0
        missing = Transaction.objects.filter(merchant_key=None).only("payee", "raw_text")
        while batch := list(missing[:BATCH]):
            for t in batch:
                t.merchant_key = merchant_key(t.payee, t.raw_text)
            Transaction.objects.bulk_update(batch, ["merchant_key"])
            total += len(batch)
        self.stdout.write(f"merchant_key backfilled for {total} transaction(s)")
