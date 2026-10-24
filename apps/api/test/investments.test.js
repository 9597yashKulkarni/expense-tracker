import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import XLSX from 'xlsx';
import { parseBrokerRows, parseBrokerWorkbook } from '../src/services/investments/brokerParser.js';
import { detectCasType, parseCasText, solveHoldingNumbers } from '../src/services/investments/casParser.js';
import {
  importKeyFor,
  isIsin,
  normalizeName,
  parseDateLoose,
  parseNumber,
} from '../src/services/investments/common.js';
import { planHoldings } from '../src/services/investments/holdingsImport.js';
import {
  AmfiUnavailableError,
  clearAmfiCache,
  loadAmfiNavText,
  matchAmfi,
  parseAmfiNavFile,
} from '../src/services/investments/navRefresh.js';
import { extractPdfText, itemsToLines } from '../src/services/investments/pdfText.js';

const fx = (name) => new URL(`./fixtures/investments/${name}`, import.meta.url);
const read = (name) => fs.readFileSync(fx(name), 'utf8');

function sheetsFromCsv(name) {
  const wb = XLSX.read(fs.readFileSync(fx(name)), { type: 'buffer' });
  return wb.SheetNames.map((n) => ({
    name: n,
    rows: XLSX.utils.sheet_to_json(wb.Sheets[n], { header: 1, defval: '', raw: true }),
  }));
}

test('parseNumber handles Indian grouping, Rs, parentheses and dashes', () => {
  assert.equal(parseNumber('1,23,456.70'), 123456.7);
  assert.equal(parseNumber('Rs. 2850.40'), 2850.4);
  assert.equal(parseNumber('₹ 1,45,000'), 145000);
  assert.equal(parseNumber('(1,200.50)'), -1200.5);
  assert.equal(parseNumber('-12.5'), -12.5);
  assert.equal(parseNumber('--'), null);
  assert.equal(parseNumber('N.A.'), null);
  assert.equal(parseNumber(42), 42);
});

test('parseDateLoose and isin helpers', () => {
  assert.equal(parseDateLoose('31-Mar-2024'), '2024-03-31');
  assert.equal(parseDateLoose('5 Apr 2023'), '2023-04-05');
  assert.equal(parseDateLoose('31/03/2024'), '2024-03-31');
  assert.equal(isIsin('INF846K01131'), true);
  assert.equal(isIsin('INTELLIGENCE'), false);
  assert.equal(normalizeName('Axis Bluechip Fund - Regular (G)'), 'axis bluechip fund regular');
});

test('importKeyFor: mutual funds are keyed by isin+folio, others by isin/symbol/name', () => {
  assert.equal(
    importKeyFor({ holdingType: 'mutual_fund', isin: 'INF846K01131', folio: '9101 2345 / 12' }),
    'INF846K01131|91012345/12',
  );
  assert.equal(importKeyFor({ holdingType: 'stock', isin: 'INE009A01021' }), 'INE009A01021');
  assert.equal(importKeyFor({ holdingType: 'stock', symbol: 'infy' }), 'sym:INFY');
  assert.equal(importKeyFor({ holdingType: 'stock', name: 'Some Co. Ltd' }), 'name:some co ltd');
});

test('detectCasType by header text', () => {
  assert.equal(detectCasType(read('cams_cas.txt')), 'cams_kfintech');
  assert.equal(detectCasType(read('nsdl_cas.txt')), 'nsdl_cdsl');
  assert.equal(detectCasType('hello world'), 'unknown');
});

test('CAMS / KFintech CAS: folios, ISIN, closing units, NAV, cost and market value', () => {
  const res = parseCasText(read('cams_cas.txt'));
  assert.equal(res.type, 'cams_kfintech');
  assert.equal(res.periodTo, '2024-03-31');
  assert.equal(res.holdings.length, 3);
  const [axis, smallcap, parag] = res.holdings;

  assert.equal(axis.isin, 'INF846K01131');
  assert.equal(axis.name, 'Axis Bluechip Fund - Regular Growth');
  assert.equal(axis.amcOrBroker, 'Axis Mutual Fund');
  assert.equal(axis.folioOrClientId, '91012345678/12');
  assert.equal(axis.quantity, 1706.478);
  assert.equal(axis.unitPriceInr, 73.51);
  assert.equal(axis.priceAsOf, '2024-03-31');
  assert.equal(axis.costValueInr, 100000);
  assert.equal(axis.marketValueInr, 125446.64);
  assert.equal(axis.holdingType, 'mutual_fund');
  assert.equal(axis.section, 'mf');
  assert.equal(axis.importKey, 'INF846K01131|91012345678/12');

  // ISIN on its own line below the scheme name; fully redeemed folio has zero units
  assert.equal(smallcap.isin, 'INF846K01W80');
  assert.equal(smallcap.name, 'Axis Small Cap Fund - Direct Growth');
  assert.equal(smallcap.quantity, 0);
  assert.equal(smallcap.costValueInr, null);

  assert.equal(parag.amcOrBroker, 'Parag Parikh Mutual Fund');
  assert.equal(parag.name, 'Parag Parikh Flexi Cap Fund - Direct Plan - Growth');
  assert.equal(parag.quantity, 1000.5);
  assert.equal(parag.unitPriceInr, 71.46);
});

test('CAMS CAS parser ignores transaction lines and summary table', () => {
  const res = parseCasText(read('cams_cas.txt'));
  assert.ok(res.holdings.every((h) => h.isin && h.quantity >= 0));
  assert.ok(!res.holdings.some((h) => /Systematic/.test(h.name)));
});

test('solveHoldingNumbers finds qty x price = value and units x avg = cost', () => {
  const stock = solveHoldingNumbers([10, 0, 0, 0, 10, 2450.5, 24505]);
  assert.equal(stock.quantity, 10);
  assert.equal(stock.price, 2450.5);
  assert.equal(stock.value, 24505);
  const mf = solveHoldingNumbers([1706.478, 58.6, 100000, 73.51, 125446.64, 25446.64, 12.4]);
  assert.equal(mf.quantity, 1706.478);
  assert.equal(mf.price, 73.51);
  assert.equal(mf.cost, 100000);
  assert.equal(solveHoldingNumbers([3, 7]), null);
});

test('NSDL / CDSL CAS: demat equities, ETF, bond, CDSL account and MF folio section', () => {
  const res = parseCasText(read('nsdl_cas.txt'));
  assert.equal(res.type, 'nsdl_cdsl');
  assert.equal(res.holdings.length, 6);
  const by = Object.fromEntries(res.holdings.map((h) => [h.isin, h]));

  const rel = by.INE002A01018;
  assert.equal(rel.quantity, 10);
  assert.equal(rel.unitPriceInr, 2450.5);
  assert.equal(rel.marketValueInr, 24505);
  assert.equal(rel.holdingType, 'stock');
  assert.equal(rel.section, 'demat');
  assert.match(rel.name, /^RELIANCE INDUSTRIES LTD/);
  assert.equal(rel.amcOrBroker, 'ZERODHA BROKING LIMITED');
  assert.equal(rel.folioOrClientId, 'IN30047612345678');

  assert.equal(by.INF204KB14I2.holdingType, 'etf');
  assert.equal(by.INF204KB14I2.quantity, 50);
  assert.equal(by.IN0020210012.holdingType, 'bond');
  assert.equal(by.IN0020210012.marketValueInr, 18789);

  const hdfc = by.INE040A01034;
  assert.equal(hdfc.amcOrBroker, 'GROWW INVEST TECH PVT LTD');
  assert.equal(hdfc.folioOrClientId, '1208160099887766');
  assert.equal(hdfc.quantity, 25);

  const mf = by.INF846K01131;
  assert.equal(mf.holdingType, 'mutual_fund');
  assert.equal(mf.section, 'mf');
  assert.equal(mf.folioOrClientId, '91012345678/12');
  assert.equal(mf.quantity, 1706.478);
  assert.equal(mf.unitPriceInr, 73.51);
  assert.equal(mf.costValueInr, 100000);
  assert.equal(mf.importKey, 'INF846K01131|91012345678/12');
  assert.equal(by.INF879O01027.folioOrClientId, '12345678');
  assert.equal(res.periodTo, '2024-03-31');
});

test('unrecognised text yields no holdings and a warning', () => {
  const res = parseCasText('Account statement\nsome random bank text 123');
  assert.equal(res.type, 'unknown');
  assert.equal(res.holdings.length, 0);
  assert.ok(res.warnings.length);
});

test('Zerodha Kite holdings CSV', () => {
  const res = parseBrokerWorkbook(sheetsFromCsv('zerodha_holdings.csv'), { today: '2024-04-01' });
  assert.equal(res.broker, 'zerodha');
  assert.equal(res.holdings.length, 3);
  const infy = res.holdings.find((h) => h.name === 'INFY');
  assert.equal(infy.quantity, 10);
  assert.equal(infy.unitPriceInr, 1520.25);
  assert.equal(infy.costValueInr, 14505);
  assert.equal(infy.holdingType, 'stock');
  assert.equal(infy.priceAsOf, '2024-04-01');
  const bees = res.holdings.find((h) => h.name === 'NIFTYBEES');
  assert.equal(bees.holdingType, 'etf');
  assert.equal(bees.costValueInr, 21530);
});

test('Zerodha Console holdings with preamble, ISIN and pledged quantities', () => {
  const res = parseBrokerWorkbook(sheetsFromCsv('zerodha_console.csv'), { today: '2024-04-01' });
  assert.equal(res.broker, 'zerodha');
  assert.equal(res.holdings.length, 2);
  const infy = res.holdings.find((h) => h.isin === 'INE009A01021');
  assert.equal(infy.quantity, 12);
  assert.equal(infy.unitPriceInr, 1520.25);
  assert.equal(infy.costValueInr, 17406);
  assert.equal(infy.importKey, 'INE009A01021');
  assert.ok(res.warnings.some((w) => /Pledged/.test(w)));
  assert.equal(res.holdings.find((h) => h.isin === 'INE155A01022').quantity, 20);
});

test('Groww holdings export with summary preamble, rupee strings and a zero-quantity row', () => {
  const res = parseBrokerWorkbook(sheetsFromCsv('groww_holdings.csv'), { today: '2024-04-01' });
  assert.equal(res.broker, 'groww');
  assert.equal(res.holdings.length, 2);
  const tcs = res.holdings.find((h) => h.isin === 'INE467B01029');
  assert.equal(tcs.quantity, 4);
  assert.equal(tcs.costValueInr, 14002);
  assert.equal(tcs.unitPriceInr, 3900);
  assert.equal(tcs.marketValueInr, 15600);
  assert.equal(res.skipped, 1);
});

test('generic name / ISIN / qty / price table, total row ignored, Rs prefixes parsed', () => {
  const res = parseBrokerWorkbook(sheetsFromCsv('generic_holdings.csv'), { today: '2024-04-01' });
  assert.equal(res.holdings.length, 1);
  assert.equal(res.holdings[0].quantity, 1000);
  assert.equal(res.holdings[0].unitPriceInr, 2850.4);
  assert.equal(res.holdings[0].costValueInr, null);
});

test('broker header synonyms: ICICI Direct style and broker hint', () => {
  const rows = [
    ['Stock Symbol', 'Company Name', 'ISIN Code', 'Qty', 'Average Cost Price', 'Current Market Price', 'Value At Cost', 'Value At Market Price'],
    ['ASIANPAINT', 'ASIAN PAINTS LTD', 'INE021A01026', 10, 2800, 2850.4, 28000, 28504],
  ];
  const res = parseBrokerRows(rows, { today: '2024-04-01' });
  assert.equal(res.broker, 'icici_direct');
  assert.equal(res.holdings[0].name, 'ASIAN PAINTS LTD');
  assert.equal(res.holdings[0].symbol, 'ASIANPAINT');
  assert.equal(res.holdings[0].costValueInr, 28000);
  const hinted = parseBrokerRows(rows, { brokerHint: 'upstox', today: '2024-04-01' });
  assert.equal(hinted.broker, 'upstox');
  assert.equal(parseBrokerRows([['a', 'b'], [1, 2]]), null);
});

test('broker workbook ignores a Combined sheet when Equity and Mutual Funds sheets exist', () => {
  const header = ['Symbol', 'ISIN', 'Quantity Available', 'Average Price', 'Previous Closing Price'];
  const equity = { name: 'Equity', rows: [header, ['INFY', 'INE009A01021', 10, 1400, 1500]] };
  const mf = { name: 'Mutual Funds', rows: [header, ['AXIS BLUECHIP', 'INF846K01131', 100.5, 50, 73.5]] };
  const combined = { name: 'Combined', rows: [header, ['INFY', 'INE009A01021', 10, 1400, 1500], ['AXIS BLUECHIP', 'INF846K01131', 100.5, 50, 73.5]] };
  const res = parseBrokerWorkbook([equity, mf, combined], { today: '2024-04-01' });
  assert.equal(res.holdings.length, 2);
  assert.equal(res.holdings.find((h) => h.isin === 'INF846K01131').holdingType, 'mutual_fund');
});

test('AMFI NAVAll parser: ISIN maps, N.A. rows skipped, headings ignored', () => {
  const idx = parseAmfiNavFile(read('amfi_navall.txt'));
  assert.equal(idx.count, 3);
  assert.equal(idx.asOf, '2024-03-28');
  assert.equal(idx.byIsin.get('INF846K01131').nav, 74.25);
  assert.equal(idx.byIsin.get('INF846K01EX0').code, '120466');
  assert.equal(idx.byIsin.get('INF846K01EW2').name, 'Axis Bluechip Fund - Direct Plan - Growth');
  assert.equal(idx.byIsin.get('INF879O01100'), undefined);
});

test('AMFI NAVAll parser: current 8-column layout (plan and option split out)', () => {
  const idx = parseAmfiNavFile(read('amfi_navall_v2.txt'));
  assert.equal(idx.count, 3);
  assert.equal(idx.asOf, '2026-10-23');
  const elss = idx.byIsin.get('INF846K01131');
  assert.equal(elss.nav, 90.8126);
  assert.equal(elss.date, '2026-10-23');
  assert.equal(elss.name, 'Axis ELSS- Tax Saver Fund - Regular Plan - Growth Option');
  assert.equal(idx.byIsin.get('INF846K01WQ6').nav, 26.4115);
  assert.equal(idx.byIsin.get('INF846K01WQ6').date, '2026-10-22');
  assert.equal(idx.byIsin.get('INF879O01027'), undefined);
  const byName = matchAmfi({ isin: null, name: 'Axis Children\'s Fund - Direct Plan - Growth' }, idx);
  assert.equal(byName.nav, 28.6173);
});

test('matchAmfi: ISIN first, normalised name only without ISIN', () => {
  const idx = parseAmfiNavFile(read('amfi_navall.txt'));
  assert.equal(matchAmfi({ isin: 'INF879O01027', name: 'whatever' }, idx).nav, 72.01);
  assert.equal(matchAmfi({ isin: 'INF000000000', name: 'Parag Parikh Flexi Cap Fund - Direct Plan - Growth' }, idx), null);
  const byName = matchAmfi({ isin: null, name: 'PARAG PARIKH FLEXI CAP FUND - DIRECT PLAN - GROWTH' }, idx);
  assert.equal(byName.nav, 72.01);
  assert.equal(matchAmfi({ isin: null, name: 'Unknown Fund' }, idx), null);
});

test('AMFI download: mocked fetch, in-memory cache, and clear errors', async () => {
  clearAmfiCache();
  let calls = 0;
  const ok = async () => {
    calls += 1;
    return { ok: true, status: 200, text: async () => read('amfi_navall.txt') };
  };
  const url = 'http://example.invalid/NAVAll.txt';
  const first = await loadAmfiNavText({ fetchImpl: ok, url });
  assert.equal(first.fromCache, false);
  const second = await loadAmfiNavText({ fetchImpl: ok, url });
  assert.equal(second.fromCache, true);
  assert.equal(calls, 1);
  await loadAmfiNavText({ fetchImpl: ok, url, force: true });
  assert.equal(calls, 2);

  clearAmfiCache();
  const down = async () => {
    throw new TypeError('fetch failed');
  };
  await assert.rejects(loadAmfiNavText({ fetchImpl: down, url }), (e) => e instanceof AmfiUnavailableError && /Could not reach AMFI/.test(e.message));
  const http500 = async () => ({ ok: false, status: 503, text: async () => '' });
  await assert.rejects(loadAmfiNavText({ fetchImpl: http500, url }), /HTTP 503/);
  const html = async () => ({ ok: true, status: 200, text: async () => '<html>blocked</html>' });
  await assert.rejects(loadAmfiNavText({ fetchImpl: html, url }), /unexpected response/);
  clearAmfiCache();
});

test('planHoldings: new, update, unchanged, older-statement skip and manual adoption', () => {
  const base = {
    isin: 'INF846K01131',
    importKey: 'INF846K01131|91012345678/12',
    name: 'Axis Bluechip Fund',
    quantity: 100,
    unitPriceInr: 70,
    priceAsOf: '2024-03-31',
    costValueInr: 5000,
  };
  const none = planHoldings([], [base, { ...base, importKey: 'z', quantity: 0 }], '2024-03-31');
  assert.deepEqual(none.map((p) => p.action), ['new', 'skipped']);

  const existing = [{
    id: 'a', import_key: base.importKey, quantity: '100.000000', unit_price_inr: '70.0000',
    cost_value_inr: '5000.00', as_of_date: '2024-03-31', price_as_of: '2024-03-31', name: 'x', isin: base.isin,
  }];
  assert.equal(planHoldings(existing, [base], '2024-03-31')[0].action, 'unchanged');
  const changed = planHoldings(existing, [{ ...base, quantity: 120 }], '2024-04-30')[0];
  assert.equal(changed.action, 'update');
  assert.equal(changed.priceUsable, true);
  const older = planHoldings(existing, [{ ...base, quantity: 90 }], '2024-01-31')[0];
  assert.equal(older.action, 'skipped');
  const keepNewerPrice = planHoldings(
    [{ ...existing[0], unit_price_inr: '80.0000', price_as_of: '2024-05-01', as_of_date: '2024-03-31' }],
    [{ ...base, quantity: 120 }],
    '2024-03-31',
  )[0];
  assert.equal(keepNewerPrice.action, 'update');
  assert.equal(keepNewerPrice.priceUsable, false);

  const manual = [{ id: 'm', import_key: null, isin: null, symbol_or_isin: 'INF846K01131', name: 'My MF', quantity: '1', unit_price_inr: null, as_of_date: null, price_as_of: null, cost_value_inr: null }];
  const adopt = planHoldings(manual, [base], '2024-03-31')[0];
  assert.equal(adopt.action, 'update');
  assert.equal(adopt.existing.id, 'm');
});

test('itemsToLines groups by y and separates table columns with two spaces', () => {
  const lines = itemsToLines([
    { str: 'Closing', x: 10, y: 100, width: 35, height: 9 },
    { str: 'Balance:', x: 48, y: 100, width: 40, height: 9 },
    { str: '1,000.500', x: 200, y: 100.4, width: 45, height: 9 },
    { str: 'Next line', x: 10, y: 80, width: 40, height: 9 },
  ]);
  assert.deepEqual(lines, ['Closing Balance:  1,000.500', 'Next line']);
});

test('password protected PDF: required, wrong, correct password', async () => {
  const buf = fs.readFileSync(fx('cas_protected.pdf'));
  await assert.rejects(extractPdfText(buf), (e) => e.code === 'PDF_PASSWORD_REQUIRED' && e.status === 422);
  await assert.rejects(extractPdfText(buf, { password: 'wrong' }), (e) => e.code === 'PDF_PASSWORD_INCORRECT');
  const { text, pages } = await extractPdfText(buf, { password: 'ABCDE1234F01011990' });
  assert.equal(pages, 1);
  const parsed = parseCasText(text);
  assert.equal(parsed.type, 'cams_kfintech');
  assert.equal(parsed.holdings.length, 1);
  assert.equal(parsed.holdings[0].isin, 'INF846K01131');
  assert.equal(parsed.holdings[0].quantity, 1706.478);
  assert.equal(parsed.holdings[0].costValueInr, 100000);
  assert.equal(parsed.holdings[0].amcOrBroker, 'Axis Mutual Fund');
});

test('unprotected PDF text extraction works without a password', async () => {
  const { text } = await extractPdfText(fs.readFileSync(fx('cas_plain.pdf')));
  assert.match(text, /Closing Unit Balance: 1,706.478/);
});
