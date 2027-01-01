"""Built-in categories and the keywords that suggest them (India-oriented)."""

# (slug, name, kind, icon)
SYSTEM_CATEGORIES = [
    ("food-dining", "Food & Dining", "expense", "🍽️"),
    ("groceries", "Groceries", "expense", "🛒"),
    ("transport", "Transport", "expense", "🚗"),
    ("rent", "Rent & Housing", "expense", "🏠"),
    ("utilities", "Utilities", "expense", "💡"),
    ("shopping", "Shopping", "expense", "🛍️"),
    ("health", "Health", "expense", "🏥"),
    ("entertainment", "Entertainment", "expense", "🎬"),
    ("education", "Education", "expense", "📚"),
    ("fees", "Fees & Charges", "expense", "🏦"),
    ("transfer", "Transfer", "expense", "↔️"),
    ("investment-out", "Investments (outflow)", "expense", "📈"),
    ("other", "Other", "expense", "📦"),
    ("subscriptions", "Subscriptions", "expense", "🔁"),
    ("insurance", "Insurance", "expense", "🛡️"),
    ("travel", "Travel & Stays", "expense", "✈️"),
    ("fuel", "Fuel", "expense", "⛽"),
    ("personal-care", "Personal care", "expense", "💇"),
    ("fitness", "Fitness & Sports", "expense", "🏋️"),
    ("gifts-donations", "Gifts & Donations", "expense", "🎁"),
    ("kids-family", "Kids & Family", "expense", "🧸"),
    ("emi-loans", "EMI & Loans", "expense", "🏧"),
    ("credit-card-payment", "Credit card bill", "expense", "💳"),
    ("taxes", "Taxes", "expense", "🧾"),
    ("home-maintenance", "Home & Maintenance", "expense", "🔧"),
    ("pets", "Pets", "expense", "🐾"),
    ("cash-withdrawal", "Cash withdrawal", "expense", "💸"),
    ("salary", "Salary", "income", "💰"),
    ("interest", "Interest", "income", "🏦"),
    ("refunds-cashback", "Refunds & Cashback", "income", "↩️"),
    ("investment-returns", "Investment returns", "income", "📈"),
    ("rental-income", "Rental income", "income", "🏘️"),
    ("reimbursements", "Reimbursements", "income", "🧾"),
    ("other-income", "Other income", "income", "💵"),
]

SYSTEM_SLUG_KIND = {slug: kind for slug, _, kind, _ in SYSTEM_CATEGORIES}

# Order matters: the first rule with a matching keyword wins, so specific rules come first.
# Keywords of 4 characters or fewer, or ending in "|", match whole words only; longer ones match from
# a word start ("swiggy" matches "swiggyinstamart").
HEURISTICS = [
    ("reimbursements", [
        "reimb", "expense claim", "claim settlement", "expense refund from employer",
    ]),
    ("refunds-cashback", [
        "refund", "cashback", "cash back", "reversal", "reversed", "chargeback", "refnd", "rev upi",
        "failed txn",
    ]),
    ("interest", [
        "int.pd", "int pd", "int.paid", "interest credit", "credit interest", "interest", "int.cr",
        "sb int", "fd int",
    ]),
    ("investment-returns", [
        "dividend", "mf redemption", "redemption", "maturity proceeds", "sip redeem",
        "groww payout", "zerodha broking", "zerodha payout", "groww", "upstox", "kuvera", "cams",
        "kfintech", "nsdl", "bse ltd", "icclgroww", "iccl", "mutual fund", "coin",
    ]),
    ("rental-income", [
        "rent received", "rent recd", "rent from", "rental income", "tenant",
    ]),
    ("salary", [
        "amdocs", "salary", "sal cr", "payroll", "stipend", "wages",
    ]),
    ("taxes", [
        "income tax", "advance tax", "gst payment", "gst pmt", "tds", "itns", "challan", "cbdt",
        "property tax", "professional tax", "municipal corp", "bbmp", "tax payment", "nsdl tin",
    ]),
    ("fees", [
        "atm fee", "atm charges", "sms alert", "sms charge", "annual fee", "amc charge",
        "service charge", "min bal", "minimum balance", "penalty", "late fee", "processing fee",
        "convenience fee", "forex markup", "cheque book", "stamp duty", "card fee",
    ]),
    ("cash-withdrawal", [
        "atm", "cash wdl", "cash withdrawal", "cash withdrawl", "nfs", "eaw",
    ]),
    ("credit-card-payment", [
        "credit card", "cc payment", "cred club", "cred.club", "sbi card", "sbicard", "card bill",
        "amex", "cred", "billdesk cc", "autopay credit",
    ]),
    ("emi-loans", [
        "lic housing", "emi", "loan", "bajaj finance", "bajaj finserv", "home credit", "fullerton",
        "tata capital", "kreditbee", "moneyview", "lendingkart", "cholamandalam", "muthoot",
        "manappuram", "l&t finance", "pnb housing", "repayment", "instalment", "installment",
        "hdb fin", "hdfc ltd", "zestmoney", "slice",
    ]),
    ("fitness", [
        "cult.fit", "cultfit", "cult fit", "gym", "fitness", "yoga",
    ]),
    ("subscriptions", [
        "swiggy one", "netflix", "hotstar", "jiohotstar", "jiocinema", "prime video", "primevideo",
        "amazon prime", "spotify", "youtube", "google play", "google one", "google storage",
        "apple.com", "apple services", "itunes", "icloud", "sonyliv", "zee5", "audible", "linkedin",
        "chatgpt", "openai", "microsoft", "adobe", "canva", "dropbox", "notion", "github",
        "anthropic", "cursor", "disney", "gaana", "wynk", "jiosaavn", "substack", "patreon",
        "times prime", "crunchyroll", "membership",
    ]),
    ("insurance", [
        "lic", "hdfc life", "icici pru", "icici prudential", "sbi life", "max life", "tata aia",
        "bajaj allianz", "star health", "care health", "niva bupa", "insurance", "premium",
        "policybazaar", "acko", "digit insurance", "new india assurance", "kotak life",
        "pnb metlife", "term plan", "assurance",
    ]),
    ("investment-out", [
        "groww", "zerodha", "mutual fund", "sip", "kuvera", "paytm money", "upstox", "indmoney",
        "smallcase", "ppf", "nps", "angel one", "5paisa", "et money", "iccl", "bse star",
        "nse clearing", "coin",
    ]),
    ("travel", [
        "irctc", "makemytrip", "mmt", "goibibo", "cleartrip", "yatra", "ixigo", "redbus", "abhibus",
        "indigo", "air india", "spicejet", "vistara", "akasa", "airasia", "air asia", "emirates",
        "airline", "airways", "oyo", "airbnb", "booking.com", "agoda", "treebo", "fabhotels",
        "resort", "taj hotels", "ihcl", "marriott", "hyatt", "thomas cook", "railway", "railways",
    ]),
    ("fuel", [
        "petrol", "petroleum", "hpcl", "bpcl", "iocl", "indian oil", "indianoil", "nayara",
        "reliance bp", "jio bp", "jio-bp", "hsfuels", "fuel", "shell", "cng",
    ]),
    ("groceries", [
        "swiggy instamart", "instamart", "bigbasket", "blinkit", "zepto", "dmart",
        "avenue supermarts", "jiomart", "more retail", "spencer", "reliance fresh",
        "reliance smart", "natures basket", "nature's basket", "licious", "freshtohome",
        "country delight", "milkbasket", "amazon fresh", "supermarket", "kirana", "grocer", "milk",
        "dugdhalay", "bakery", "amul", "mother dairy", "dairy", "provision", "vegetable", "fruits",
    ]),
    ("health", [
        "medico", "medicine", "pharma", "pharmacy", "pharmeasy", "hospital|", "hospitals", "clinic",
        "apollo", "1mg", "practo", "medplus", "diagnostic", "pathology", "pathlabs", "thyrocare",
        "metropolis", "dental", "dentist", "chemist", "medical", "medicals", "doctor", "netmeds",
        "lenskart", "optical",
    ]),
    ("personal-care", [
        "nykaa", "urban company", "urbanclap", "salon", "parlour", "parlor", "barber",
        "jawed habib", "green trends", "naturals", "grooming", "beauty", "cosmetic", "haircut",
        "massage", "spa",
    ]),
    ("gifts-donations", [
        "donation", "charity", "temple", "mandir", "church", "gurudwara", "ngo", "giveindia",
        "give india", "ketto", "milaap", "foundation", "hundi", "tirupati", "shirdi",
        "akshaya patra", "pm cares", "prasad", "gift",
    ]),
    ("kids-family", [
        "firstcry", "hamleys", "toys", "daycare", "creche", "playschool", "baby", "kids",
    ]),
    ("pets", [
        "supertails", "heads up for tails", "petsy", "veterinary", "pet shop", "pet store",
        "pet food", "vet", "pet",
    ]),
    ("education", [
        "byju", "byjus", "unacademy", "udemy", "coursera", "upgrad", "vedantu", "school", "college",
        "university", "tuition", "coaching", "academy", "institute", "exam fee", "stationery",
        "education",
    ]),
    ("entertainment", [
        "bookmyshow", "pvr", "inox", "cinema", "movie", "multiplex", "dream11", "mpl", "gaming",
        "steam", "amusement", "wonderla", "imagica", "insider.in", "theatre",
    ]),
    ("home-maintenance", [
        "pepperfry", "ikea", "urban ladder", "plumber", "electrician", "carpenter", "pest control",
        "hardware", "society maintenance", "maintenance", "repair", "housekeeping", "maid",
        "apartment", "asian paints", "furniture",
    ]),
    ("transport", [
        "uber", "ola", "olacabs", "rapido", "meru", "blusmart", "namma yatri", "indrive", "yulu",
        "metro", "dmrc", "bmtc", "fastag", "netc", "toll", "nhai", "parking", "cab", "taxi",
    ]),
    ("utilities", [
        "electricity", "electric", "bescom", "msedcl", "mahavitaran", "tneb", "tata power",
        "adani electricity", "torrent power", "bses", "kseb", "mahanagar gas", "mgl", "igl",
        "indraprastha gas", "gail", "indane", "lpg", "gas bill", "water bill", "jal board", "bwssb",
        "broadband", "fibernet", "act fibernet", "hathway", "airtel", "jio", "jiofiber",
        "jio fiber", "jiopay", "vodafone", "vi prepaid", "bsnl", "mtnl", "tata play", "tatasky",
        "dish tv", "d2h", "sun direct", "recharge", "prepaid", "postpaid", "bbps", "billdesk",
        "bill payment",
    ]),
    ("food-dining", [
        "swiggy", "zomato", "eatsure", "dominos", "domino's", "pizza", "mcdonald", "kfc",
        "burger king", "subway", "starbucks", "chai point", "chaayos", "cafe", "coffee",
        "restaurant", "biryani", "dhaba", "eatery", "kitchen", "sweets", "ice cream", "haldiram",
        "barbeque nation", "faasos", "box8", "behrouz", "magicpin", "dineout", "hardcastle",
        "chaat", "kulfi", "mastani", "food", "tea",
    ]),
    ("rent", [
        "rent", "housing", "landlord", "nobroker", "nestaway",
    ]),
    ("shopping", [
        "amazon", "amzn", "flipkart", "myntra", "ajio", "reliance retail", "reliance digital",
        "croma", "tata cliq", "meesho", "snapdeal", "lifestyle", "pantaloons", "westside",
        "max fashion", "zudio", "h&m", "zara", "uniqlo", "shoppers stop", "paytm mall", "decathlon",
        "mall",
    ]),
    ("fees", [
        "charges", "chrg", "gst",
    ]),
    ("transfer", [
        "self transfer", "own account", "fund transfer", "transfer to self", "self",
    ]),
]
