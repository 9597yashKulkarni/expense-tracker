"""Words that carry no merchant information in bank narrations."""

CHANNEL_PREFIX = frozenset([
    "upi", "neft", "imps", "rtgs", "pos", "nach", "ach", "ecs", "atm", "ib", "mb", "mmt", "bil",
    "bill", "bbps", "tpt", "nfs", "eaw", "cash", "wdl", "purchase", "ref", "txn", "tp", "si", "emi",
])

NOISE_SEGMENT = frozenset([
    "dr", "cr", "d", "c", "payment", "paymt", "pay", "paid", "sent", "upi", "p2a", "p2m", "p2p",
    "p2b", "na", "nil", "collect", "mandate", "transfer", "trf", "ref", "reference", "from", "to",
    "by", "upi payment", "payment from phone", "payment from phonepe", "upi mandate", "autopay",
    "oid", "in", "ind",
])

TITLES = frozenset([
    "mr", "mrs", "ms", "shri", "smt", "sri", "shree", "miss",
])

PLACES = frozenset([
    "in", "ind", "india", "bangalore", "bengaluru", "blr", "mumbai", "mum", "pune", "delhi",
    "gurgaon", "gurugram", "noida", "hyderabad", "chennai", "kolkata", "ahmedabad", "thane",
    "jaipur", "lucknow", "indore", "surat", "nagpur", "kochi", "chandigarh", "goa", "mahape",
    "andheri", "bandra", "new", "navi", "ghaziabad", "faridabad", "ny", "usa", "us", "sg",
    "singapore", "ie", "ireland", "gb", "uk", "ae", "dubai",
])

COMPANY_SUFFIX = frozenset([
    "pvt", "ltd", "limited", "private", "llp", "inc", "india", "technologies", "technology",
    "services", "solutions", "systems", "corp", "co", "company", "enterprises", "the",
])
