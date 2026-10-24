/**
 * Synthetic statement renderers for the bank parsers. They follow the publicly known column layouts
 * of each bank and can emit the text the way pdf-parse might: spaced columns or glued columns,
 * single-line or wrapped narrations, page breaks with repeated headers.
 */

export function inr(n) {
  const [i, f] = Math.abs(n).toFixed(2).split('.');
  let x = i;
  if (x.length > 3) {
    const last3 = x.slice(-3);
    const rest = x.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, ',');
    x = `${rest},${last3}`;
  }
  return `${n < 0 ? '-' : ''}${x}.${f}`;
}

export function western(n) {
  const [i, f] = Math.abs(n).toFixed(2).split('.');
  return `${i.replace(/\B(?=(\d{3})+(?!\d))/g, ',')}.${f}`;
}

const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const p2 = (n) => String(n).padStart(2, '0');
export const fmt = {
  dmy2: (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(2, 4)}`,
  dmy4: (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}`,
  dashDmy4: (iso) => `${iso.slice(8, 10)}-${iso.slice(5, 7)}-${iso.slice(0, 4)}`,
  dMonY: (iso) => `${Number(iso.slice(8, 10))} ${MON[Number(iso.slice(5, 7)) - 1]} ${iso.slice(0, 4)}`,
  ddMonY: (iso) => `${iso.slice(8, 10)} ${MON[Number(iso.slice(5, 7)) - 1]} ${iso.slice(0, 4)}`,
};

/** Attach running balances. items: { date, narr, amount, direction, ref? } */
export function withBalances(opening, items) {
  let bal = opening;
  return items.map((it) => {
    bal = Math.round((bal + (it.direction === 'credit' ? it.amount : -it.amount)) * 100) / 100;
    return { ...it, balance: bal };
  });
}

/** A realistic mixed month: UPI, NEFT salary, ATM, card, ACH, lakh-sized amounts, same-day lookalikes. */
export const SAMPLE_ITEMS = [
  { date: '2023-04-01', narr: 'UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-309012345678-ORDER FOOD', amount: 450, direction: 'debit', ref: '0000309012345678' },
  { date: '2023-04-03', narr: 'NEFT CR-ICIC0000104-AMDOCS DEVELOPMENT CENTRE INDIA-YASH KULKARNI-ICICN23093012345', amount: 185000, direction: 'credit', ref: 'ICICN23093012345' },
  { date: '2023-04-05', narr: 'ATM-NFS CASH WITHDRAWAL 416021XXXXXX1234', amount: 10000, direction: 'debit', ref: '309515012345' },
  { date: '2023-04-05', narr: 'UPI-ZOMATO-ZOMATO@HDFCBANK-HDFC0000001-309512345678-DINNER', amount: 1299.5, direction: 'debit', ref: '0000309512345678' },
  { date: '2023-04-05', narr: 'UPI-ZOMATO-ZOMATO@HDFCBANK-HDFC0000001-309512345678-DINNER', amount: 1299.5, direction: 'debit', ref: '0000309512345679' },
  { date: '2023-04-10', narr: 'ACH D- GROWW PAY SERVICES-123456789', amount: 25000, direction: 'debit', ref: '123456789' },
  { date: '2023-04-12', narr: 'POS 416021XXXXXX1234 RELIANCE RETAIL LTD', amount: 9066.88, direction: 'debit', ref: '309612345678' },
  { date: '2023-04-18', narr: 'IMPS-309812345678-RAHUL SHARMA-HDFC-XXXXXXXX5678-RENT SHARE', amount: 12345.67, direction: 'credit', ref: '309812345678' },
  { date: '2023-04-25', narr: 'RTGS CR-SBIN0000001-PROPERTY SALE PROCEEDS-UTR310012345678', amount: 1234567.89, direction: 'credit', ref: '0000310012345678' },
  { date: '2023-04-28', narr: 'INT.PD:01-01-2023 TO 31-03-2023', amount: 612.4, direction: 'credit', ref: '' },
];

function cut(s) {
  const mid = Math.floor(s.length / 2);
  const sp = s.lastIndexOf('-', mid);
  const at = sp > 5 ? sp + 1 : mid;
  return [s.slice(0, at), s.slice(at)];
}

/**
 * Generic row renderer. cells: array of strings in column order (empty strings dropped).
 * glued: concatenate without separators. wrap: 'tail' = narration continues before the amount line,
 * 'head' = amounts on the first line and narration continues on the next line.
 */
function joinCells(cells, glued) {
  return cells.filter((c) => c !== '').join(glued ? '' : ' ');
}

function page(lines, every, header) {
  const out = [];
  let n = 0;
  for (const l of lines) {
    if (l.__row) {
      if (n > 0 && n % every === 0) {
        out.push('Page 1 of 3', ...header);
      }
      out.push(...l.lines);
      n += 1;
    } else {
      out.push(l);
    }
  }
  return out;
}

const row = (lines) => ({ __row: true, lines });

export function renderHdfc(opening, rawItems, { glued = false, wrap = null, pageEvery = 0 } = {}) {
  const items = withBalances(opening, rawItems);
  const header = ['Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance'];
  const lines = [
    'HDFC BANK LIMITED',
    'YASH KULKARNI',
    'Account Branch : PUNE KOTHRUD',
    'Statement From : 01/04/2023 To : 30/04/2023',
    ...header,
  ];
  const tail = [];
  let sumOpen = `STATEMENT SUMMARY :-\nOpening Balance Dr Count Cr Count Debits Credits Closing Bal\n${inr(opening)} 5 5 1 1 ${inr(items.at(-1).balance)}`;
  const body = items.map((it) => {
    const amt = inr(it.amount);
    const nums = [it.direction === 'debit' ? amt : '', it.direction === 'credit' ? amt : '', inr(it.balance)];
    const date = fmt.dmy2(it.date);
    const vd = fmt.dmy2(it.date);
    const amounts = joinCells(nums, glued);
    if (wrap === 'tail') {
      const [a, b] = cut(it.narr);
      return row([`${date}${glued ? '' : ' '}${a}`, joinCells([b, it.ref, vd, amounts], glued)]);
    }
    if (wrap === 'head') {
      const [a, b] = cut(it.narr);
      return row([`${date}${glued ? '' : ' '}${joinCells([a, it.ref, vd, amounts], glued)}`, b]);
    }
    return row([`${date}${glued ? '' : ' '}${joinCells([it.narr, it.ref, vd, amounts], glued)}`]);
  });
  let all = page([...lines, ...body], pageEvery || 1e9, [
    'HDFC BANK LIMITED',
    'Account Branch : PUNE KOTHRUD',
    'Page No .: 2',
    ...header,
  ]);
  tail.push('', ...sumOpen.split('\n'), 'Generated On: 02-MAY-2023 10:00:00 AM', 'Closing balance includes funds earmarked for hold');
  // The summary sits at the top of real statements too; emit it before the table so opening balance is known.
  const idx = all.indexOf(header[0]);
  all = [...all.slice(0, idx), ...sumOpen.split('\n'), ...all.slice(idx)];
  all.push('STATEMENT SUMMARY :-', 'Generated On: 02-MAY-2023', 'HDFC BANK LIMITED *Closing balance includes funds earmarked');
  return { text: all.join('\n'), items };
}

export function renderIcici(opening, rawItems, { glued = false, layout = 'B', openingRow = true, pageEvery = 0 } = {}) {
  const items = withBalances(opening, rawItems);
  const headerB = [
    'S No. Value Date Transaction Date Cheque Number Transaction Remarks Withdrawal Amount (INR) Deposit Amount (INR) Balance (INR)',
  ];
  const headerA = ['Transaction date Value date Description Ref No./Cheque No. Debit Credit Balance'];
  const header = layout === 'B' ? headerB : headerA;
  const lines = ['ICICI Bank Limited', 'Detailed Statement', 'Statement of Transactions in Savings Account Number: 000401234567', ...header];
  if (openingRow) {
    lines.push(
      layout === 'B'
        ? `${fmt.dmy4(items[0].date)} B/F ${inr(opening)}`
        : `${fmt.dmy4(items[0].date)} B/F ${inr(opening)}`,
    );
  }
  const body = items.map((it, i) => {
    const amt = inr(it.amount);
    const d = fmt.dmy4(it.date);
    if (layout === 'B') {
      const w = it.direction === 'debit' ? amt : '0.00';
      const c = it.direction === 'credit' ? amt : '0.00';
      const cells = [String(i + 1), d, d, it.ref ? it.ref.slice(0, 6) : '-', it.narr, w, c, inr(it.balance)];
      return row([joinCells(cells, glued)]);
    }
    const cells = [d, d, it.narr, it.ref, amt, inr(it.balance)];
    return row([joinCells(cells, glued)]);
  });
  const all = page([...lines, ...body], pageEvery || 1e9, ['Page 2 of 3', ...header]);
  all.push('Legends Used in Account Statement', 'Total: 1.00 1.00');
  return { text: all.join('\n'), items };
}

export function renderSbi(opening, rawItems, { glued = false, textDate = true } = {}) {
  const items = withBalances(opening, rawItems);
  const header = ['Txn Date Value Date Description Ref No./Cheque No. Debit Credit Balance'];
  const lines = [
    'State Bank of India',
    'Account Statement from 1 Apr 2023 to 30 Apr 2023',
    'IFSC Code : SBIN0001234',
    ...header,
    `${textDate ? fmt.dMonY(items[0].date) : fmt.dashDmy4(items[0].date)} Balance Brought Forward ${inr(opening)}`,
  ];
  const body = items.map((it) => {
    const d = textDate ? fmt.dMonY(it.date) : fmt.dashDmy4(it.date);
    const desc =
      it.direction === 'debit' ? `TO TRANSFER-${it.narr}` : `BY TRANSFER-${it.narr}`;
    const cells = [d, d, desc, it.ref, inr(it.amount), inr(it.balance)];
    return row([joinCells(cells, glued)]);
  });
  const all = page([...lines, ...body], 1e9, header);
  all.push('Please do not share your ATM/Debit card, PIN or OTP');
  return { text: all.join('\n'), items };
}

export function renderAxis(opening, rawItems, { glued = false } = {}) {
  const items = withBalances(opening, rawItems);
  const header = ['Tran Date Chq No Particulars Debit Credit Balance Init. Br'];
  const lines = [
    'Axis Bank Ltd.',
    'Statement of Axis Account No :917010012345678 for the period (From : 01-04-2023 To : 30-04-2023)',
    'IFSC Code : UTIB0000123',
    ...header,
    `${fmt.dashDmy4(items[0].date)} OPENING BALANCE ${inr(opening)}`,
  ];
  const body = items.map((it) => {
    const d = fmt.dashDmy4(it.date);
    const cells = [d, it.ref ? it.ref.slice(0, 6) : '', it.narr, inr(it.amount), inr(it.balance), '6012'];
    return row([joinCells(cells, glued)]);
  });
  const all = page([...lines, ...body], 1e9, header);
  all.push('CLOSING BALANCE', 'Unless the constituent notifies the bank immediately');
  return { text: all.join('\n'), items };
}

export function renderKotak(opening, rawItems, { glued = false } = {}) {
  const items = withBalances(opening, rawItems);
  const header = ['Date Narration Chq/Ref No. Withdrawal (Dr)/ Deposit (Cr) Balance'];
  const lines = [
    'Kotak Mahindra Bank',
    'Account Statement',
    'IFSC: KKBK0001234',
    ...header,
    `${fmt.dashDmy4(items[0].date)} Opening balance ${inr(opening)}(Cr)`,
  ];
  const body = items.map((it) => {
    const d = fmt.dashDmy4(it.date);
    const amt = `${inr(it.amount)}(${it.direction === 'debit' ? 'Dr' : 'Cr'})`;
    const cells = [d, it.narr, it.ref, amt, `${inr(it.balance)}(Cr)`];
    return row([joinCells(cells, glued)]);
  });
  const all = page([...lines, ...body], 1e9, header);
  all.push('Statement Summary', 'Kotak Mahindra Bank Limited');
  return { text: all.join('\n'), items };
}
