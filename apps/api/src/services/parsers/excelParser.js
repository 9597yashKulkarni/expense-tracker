import XLSX from 'xlsx';
import { rowsFromTable } from './rowUtils.js';

export function parseExcelBuffer(buffer) {
  const wb = XLSX.read(buffer, { type: 'buffer', cellDates: true });
  const sheetName = wb.SheetNames[0];
  if (!sheetName) return [];
  const sheet = wb.Sheets[sheetName];
  const asArrays = XLSX.utils.sheet_to_json(sheet, { header: 1, defval: '' });
  const rows = rowsFromTable(asArrays);
  if (rows.length) return rows;
  const asObjects = XLSX.utils.sheet_to_json(sheet, { defval: '' });
  return rowsFromTable(asObjects);
}
