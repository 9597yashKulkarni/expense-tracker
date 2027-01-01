"""ORM view of the existing schema.

`managed = False`: the SQL files stay the source of truth for tables, checks and the consent trigger,
so Django never creates, alters or drops these tables.
"""

import uuid

from django.db import models

from .db import utc_now


class DbUUIDField(models.UUIDField):
    """UUID stored as native uuid on PostgreSQL and hyphenated 36-char TEXT on SQLite.

    Django's default SQLite UUIDField strips hyphens, which would mismatch raw SQL queries.
    """

    def db_type(self, connection):
        return "text" if connection.vendor == "sqlite" else super().db_type(connection)

    def get_db_prep_value(self, value, connection, prepared=False):
        if value is None:
            return None
        if connection.vendor == "sqlite":
            return str(uuid.UUID(str(value)))
        return super().get_db_prep_value(value, connection, prepared=prepared)

    def from_db_value(self, value, expression, connection):
        if value is None or isinstance(value, uuid.UUID):
            return value
        return uuid.UUID(str(value))


def pk():
    return DbUUIDField(primary_key=True, default=uuid.uuid4)


def created():
    return models.DateTimeField(default=utc_now)


def money(**kwargs):
    return models.DecimalField(max_digits=14, decimal_places=2, **kwargs)


class User(models.Model):
    id = pk()
    email = models.TextField(unique=True)
    password_hash = models.TextField()
    display_name = models.TextField()
    created_at = created()

    class Meta:
        managed = False
        db_table = "users"


class Household(models.Model):
    id = pk()
    name = models.TextField()
    owner_user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    created_at = created()

    class Meta:
        managed = False
        db_table = "households"


class Category(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    slug = models.TextField()
    name = models.TextField()
    kind = models.TextField(default="expense")
    icon = models.TextField(null=True)
    is_system = models.BooleanField(default=False)

    class Meta:
        managed = False
        db_table = "categories"


class FinancialAccount(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    name = models.TextField()
    kind = models.TextField()
    purpose = models.TextField(default="expense")
    institution = models.TextField(null=True)
    currency = models.TextField(default="INR")
    share_with_household = models.BooleanField(default=False)
    household = models.ForeignKey(Household, models.DO_NOTHING, null=True, related_name="+")
    joint_group_id = DbUUIDField(null=True)
    default_personal = models.BooleanField(default=False)
    last_import_fingerprint = models.TextField(null=True)
    created_at = created()

    class Meta:
        managed = False
        db_table = "financial_accounts"


class Transaction(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    account = models.ForeignKey(FinancialAccount, models.DO_NOTHING, related_name="+")
    category = models.ForeignKey(Category, models.DO_NOTHING, null=True, related_name="+")
    booked_at = models.DateField()
    amount = money()
    direction = models.TextField()
    payee = models.TextField(null=True)
    note = models.TextField(null=True)
    source = models.TextField(default="manual")
    dedupe_key = models.TextField(null=True)
    raw_text = models.TextField(null=True)
    needs_review = models.BooleanField(default=False)
    merchant_key = models.TextField(null=True)
    parser_bank = models.TextField(null=True)
    parser_version = models.IntegerField(null=True)
    prev_balance = models.DecimalField(max_digits=16, decimal_places=2, null=True)
    is_transfer = models.BooleanField(default=False)
    transfer_pair_id = DbUUIDField(null=True)
    transfer_source = models.TextField(null=True)
    is_personal = models.BooleanField(default=False)
    created_at = created()

    class Meta:
        managed = False
        db_table = "transactions"


class CategoryRule(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    match_type = models.TextField()
    match_value = models.TextField()
    category = models.ForeignKey(Category, models.DO_NOTHING, related_name="+")
    priority = models.IntegerField(default=0)
    created_at = created()

    class Meta:
        managed = False
        db_table = "category_rules"


class Budget(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    category = models.ForeignKey(Category, models.DO_NOTHING, related_name="+")
    month_year = models.DateField()
    limit_amount = money()
    created_at = created()

    class Meta:
        managed = False
        db_table = "budgets"


class Holding(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    account = models.ForeignKey(FinancialAccount, models.DO_NOTHING, related_name="+")
    name = models.TextField()
    symbol_or_isin = models.TextField(null=True)
    quantity = models.DecimalField(max_digits=18, decimal_places=6, default=0)
    unit_price_inr = models.DecimalField(max_digits=14, decimal_places=4, null=True)
    as_of_date = models.DateField(null=True)
    holding_type = models.TextField(null=True)
    isin = models.TextField(null=True)
    cost_value_inr = models.DecimalField(max_digits=18, decimal_places=2, null=True)
    amc_or_broker = models.TextField(null=True)
    folio_or_client_id = models.TextField(null=True)
    price_source = models.TextField(null=True)
    price_as_of = models.DateField(null=True)
    source = models.TextField(default="manual")
    import_key = models.TextField(null=True)
    created_at = created()
    updated_at = models.DateTimeField(default=utc_now)

    class Meta:
        managed = False
        db_table = "holdings"


class BalanceSnapshot(models.Model):
    id = pk()
    user = models.ForeignKey(User, models.DO_NOTHING, related_name="+")
    account = models.ForeignKey(FinancialAccount, models.DO_NOTHING, related_name="+")
    as_of_date = models.DateField()
    balance_inr = money()
    source = models.TextField(default="manual")
    created_at = created()

    class Meta:
        managed = False
        db_table = "balance_snapshots"
