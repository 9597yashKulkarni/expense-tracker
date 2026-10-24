import { query } from '../db.js';
import { SYSTEM_SLUG_KIND } from '../defaultCategories.js';

/**
 * Built-in keyword -> category slug, used after user rules and history miss.
 * Order matters: the first rule with a matching keyword wins, so specific rules come before generic ones.
 * Keywords of 4 chars or fewer must match whole words; longer ones match from a word start
 * ("swiggy" matches "swiggyinstamart"). A rule only applies when its category kind fits the direction.
 * Bare "upi/" or "neft" never categorise on their own: unknown payees go to review.
 */
export const HEURISTICS = [
  // ---- money in ----
  { slug: 'reimbursements', keywords: ['reimb', 'expense claim', 'claim settlement', 'expense refund from employer'] },
  { slug: 'refunds-cashback', keywords: ['refund', 'cashback', 'cash back', 'reversal', 'reversed', 'chargeback', 'refnd', 'rev upi', 'failed txn'] },
  { slug: 'interest', keywords: ['int.pd', 'int pd', 'int.paid', 'interest credit', 'credit interest', 'interest', 'int.cr', 'sb int', 'fd int'] },
  { slug: 'investment-returns', keywords: ['dividend', 'mf redemption', 'redemption', 'maturity proceeds', 'sip redeem', 'groww payout', 'zerodha broking', 'zerodha payout', 'groww', 'upstox', 'kuvera', 'cams', 'kfintech', 'nsdl', 'bse ltd', 'icclgroww', 'iccl', 'mutual fund', 'coin'] },
  { slug: 'rental-income', keywords: ['rent received', 'rent recd', 'rent from', 'rental income', 'tenant'] },
  { slug: 'salary', keywords: ['amdocs', 'salary', 'sal cr', 'payroll', 'stipend', 'wages'] },

  // ---- money out: specific first ----
  { slug: 'taxes', keywords: ['income tax', 'advance tax', 'gst payment', 'gst pmt', 'tds', 'itns', 'challan', 'cbdt', 'property tax', 'professional tax', 'municipal corp', 'bbmp', 'tax payment', 'nsdl tin'] },
  { slug: 'fees', keywords: ['atm fee', 'atm charges', 'sms alert', 'sms charge', 'annual fee', 'amc charge', 'service charge', 'min bal', 'minimum balance', 'penalty', 'late fee', 'processing fee', 'convenience fee', 'forex markup', 'cheque book', 'stamp duty', 'card fee'] },
  { slug: 'cash-withdrawal', keywords: ['atm', 'cash wdl', 'cash withdrawal', 'cash withdrawl', 'nfs', 'eaw'] },
  { slug: 'credit-card-payment', keywords: ['credit card', 'cc payment', 'cred club', 'cred.club', 'sbi card', 'sbicard', 'card bill', 'amex', 'cred', 'billdesk cc', 'autopay credit'] },
  { slug: 'emi-loans', keywords: ['lic housing', 'emi', 'loan', 'bajaj finance', 'bajaj finserv', 'home credit', 'fullerton', 'tata capital', 'kreditbee', 'moneyview', 'lendingkart', 'cholamandalam', 'muthoot', 'manappuram', 'l&t finance', 'pnb housing', 'repayment', 'instalment', 'installment', 'hdb fin', 'hdfc ltd', 'zestmoney', 'slice'] },
  { slug: 'fitness', keywords: ['cult.fit', 'cultfit', 'cult fit', 'gym', 'fitness', 'yoga'] },
  { slug: 'subscriptions', keywords: ['swiggy one', 'netflix', 'hotstar', 'jiohotstar', 'jiocinema', 'prime video', 'primevideo', 'amazon prime', 'spotify', 'youtube', 'google play', 'google one', 'google storage', 'apple.com', 'apple services', 'itunes', 'icloud', 'sonyliv', 'zee5', 'audible', 'linkedin', 'chatgpt', 'openai', 'microsoft', 'adobe', 'canva', 'dropbox', 'notion', 'github', 'anthropic', 'cursor', 'disney', 'gaana', 'wynk', 'jiosaavn', 'substack', 'patreon', 'times prime', 'crunchyroll', 'membership'] },
  { slug: 'insurance', keywords: ['lic', 'hdfc life', 'icici pru', 'icici prudential', 'sbi life', 'max life', 'tata aia', 'bajaj allianz', 'star health', 'care health', 'niva bupa', 'insurance', 'premium', 'policybazaar', 'acko', 'digit insurance', 'new india assurance', 'kotak life', 'pnb metlife', 'term plan', 'assurance'] },
  { slug: 'investment-out', keywords: ['groww', 'zerodha', 'mutual fund', 'sip', 'kuvera', 'paytm money', 'upstox', 'indmoney', 'smallcase', 'ppf', 'nps', 'angel one', '5paisa', 'et money', 'iccl', 'bse star', 'nse clearing', 'coin'] },
  { slug: 'travel', keywords: ['irctc', 'makemytrip', 'mmt', 'goibibo', 'cleartrip', 'yatra', 'ixigo', 'redbus', 'abhibus', 'indigo', 'air india', 'spicejet', 'vistara', 'akasa', 'airasia', 'air asia', 'emirates', 'airline', 'airways', 'oyo', 'airbnb', 'booking.com', 'agoda', 'treebo', 'fabhotels', 'resort', 'taj hotels', 'ihcl', 'marriott', 'hyatt', 'thomas cook', 'railway', 'railways'] },
  { slug: 'fuel', keywords: ['petrol', 'petroleum', 'hpcl', 'bpcl', 'iocl', 'indian oil', 'indianoil', 'nayara', 'reliance bp', 'jio bp', 'jio-bp', 'hsfuels', 'fuel', 'shell', 'cng'] },
  { slug: 'groceries', keywords: ['swiggy instamart', 'instamart', 'bigbasket', 'blinkit', 'zepto', 'dmart', 'avenue supermarts', 'jiomart', 'more retail', 'spencer', 'reliance fresh', 'reliance smart', 'natures basket', "nature's basket", 'licious', 'freshtohome', 'country delight', 'milkbasket', 'amazon fresh', 'supermarket', 'kirana', 'grocer', 'milk', 'dugdhalay', 'bakery', 'amul', 'mother dairy', 'dairy', 'provision', 'vegetable', 'fruits'] },
  { slug: 'health', keywords: ['medico', 'medicine', 'pharma', 'pharmacy', 'pharmeasy', 'hospital|', 'hospitals', 'clinic', 'apollo', '1mg', 'practo', 'medplus', 'diagnostic', 'pathology', 'pathlabs', 'thyrocare', 'metropolis', 'dental', 'dentist', 'chemist', 'medical', 'medicals', 'doctor', 'netmeds', 'lenskart', 'optical'] },
  { slug: 'personal-care', keywords: ['nykaa', 'urban company', 'urbanclap', 'salon', 'parlour', 'parlor', 'barber', 'jawed habib', 'green trends', 'naturals', 'grooming', 'beauty', 'cosmetic', 'haircut', 'massage', 'spa'] },
  { slug: 'gifts-donations', keywords: ['donation', 'charity', 'temple', 'mandir', 'church', 'gurudwara', 'ngo', 'giveindia', 'give india', 'ketto', 'milaap', 'foundation', 'hundi', 'tirupati', 'shirdi', 'akshaya patra', 'pm cares', 'prasad', 'gift'] },
  { slug: 'kids-family', keywords: ['firstcry', 'hamleys', 'toys', 'daycare', 'creche', 'playschool', 'baby', 'kids'] },
  { slug: 'pets', keywords: ['supertails', 'heads up for tails', 'petsy', 'veterinary', 'pet shop', 'pet store', 'pet food', 'vet', 'pet'] },
  { slug: 'education', keywords: ['byju', 'byjus', 'unacademy', 'udemy', 'coursera', 'upgrad', 'vedantu', 'school', 'college', 'university', 'tuition', 'coaching', 'academy', 'institute', 'exam fee', 'stationery', 'education'] },
  { slug: 'entertainment', keywords: ['bookmyshow', 'pvr', 'inox', 'cinema', 'movie', 'multiplex', 'dream11', 'mpl', 'gaming', 'steam', 'amusement', 'wonderla', 'imagica', 'insider.in', 'theatre'] },
  { slug: 'home-maintenance', keywords: ['pepperfry', 'ikea', 'urban ladder', 'plumber', 'electrician', 'carpenter', 'pest control', 'hardware', 'society maintenance', 'maintenance', 'repair', 'housekeeping', 'maid', 'apartment', 'asian paints', 'furniture'] },
  { slug: 'transport', keywords: ['uber', 'ola', 'olacabs', 'rapido', 'meru', 'blusmart', 'namma yatri', 'indrive', 'yulu', 'metro', 'dmrc', 'bmtc', 'fastag', 'netc', 'toll', 'nhai', 'parking', 'cab', 'taxi'] },
  { slug: 'utilities', keywords: ['electricity', 'electric', 'bescom', 'msedcl', 'mahavitaran', 'tneb', 'tata power', 'adani electricity', 'torrent power', 'bses', 'kseb', 'mahanagar gas', 'mgl', 'igl', 'indraprastha gas', 'gail', 'indane', 'lpg', 'gas bill', 'water bill', 'jal board', 'bwssb', 'broadband', 'fibernet', 'act fibernet', 'hathway', 'airtel', 'jio', 'jiofiber', 'jio fiber', 'jiopay', 'vodafone', 'vi prepaid', 'bsnl', 'mtnl', 'tata play', 'tatasky', 'dish tv', 'd2h', 'sun direct', 'recharge', 'prepaid', 'postpaid', 'bbps', 'billdesk', 'bill payment'] },
  { slug: 'food-dining', keywords: ['swiggy', 'zomato', 'eatsure', 'dominos', "domino's", 'pizza', 'mcdonald', 'kfc', 'burger king', 'subway', 'starbucks', 'chai point', 'chaayos', 'cafe', 'coffee', 'restaurant', 'biryani', 'dhaba', 'eatery', 'kitchen', 'sweets', 'ice cream', 'haldiram', 'barbeque nation', 'faasos', 'box8', 'behrouz', 'magicpin', 'dineout', 'hardcastle', 'chaat', 'kulfi', 'mastani', 'food', 'tea'] },
  { slug: 'rent', keywords: ['rent', 'housing', 'landlord', 'nobroker', 'nestaway'] },
  { slug: 'shopping', keywords: ['amazon', 'amzn', 'flipkart', 'myntra', 'ajio', 'reliance retail', 'reliance digital', 'croma', 'tata cliq', 'meesho', 'snapdeal', 'lifestyle', 'pantaloons', 'westside', 'max fashion', 'zudio', 'h&m', 'zara', 'uniqlo', 'shoppers stop', 'paytm mall', 'decathlon', 'mall'] },
  { slug: 'fees', keywords: ['charges', 'chrg', 'gst'] },
  { slug: 'transfer', keywords: ['self transfer', 'own account', 'fund transfer', 'transfer to self', 'self'] },
];

const SHORT = 4;
const COMPILED = HEURISTICS.map((rule) => ({
  slug: rule.slug,
  kind: SYSTEM_SLUG_KIND.get(rule.slug) ?? 'expense',
  matchers: rule.keywords.map((k) => {
    const strict = k.endsWith('|');
    const word = strict ? k.slice(0, -1) : k;
    const esc = word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return new RegExp(`(?<![a-z0-9])${esc}${strict || word.length <= SHORT ? '(?![a-z0-9])' : ''}`);
  }),
}));

function haystack(fields) {
  return `${fields.payee || ''} ${fields.note || ''} ${fields.rawText || ''}`.toLowerCase();
}

/** Pure matcher: returns the category slug for a narration, or null. */
export function matchHeuristicSlug(fields, direction = 'debit') {
  const hay = haystack(fields);
  if (!hay.trim()) return null;
  const kind = direction === 'credit' ? 'income' : 'expense';
  for (const rule of COMPILED) {
    if (rule.kind !== kind) continue;
    if (rule.matchers.some((re) => re.test(hay))) return rule.slug;
  }
  return null;
}

export async function resolveCategoryByHeuristic(userId, fields, direction = 'debit') {
  const slug = matchHeuristicSlug(fields, direction);
  if (!slug) return null;
  const result = await query(
    'SELECT id FROM categories WHERE user_id = $1 AND slug = $2 AND kind = $3',
    [userId, slug, direction === 'credit' ? 'income' : 'expense'],
  );
  return result.rows[0]?.id ?? null;
}
