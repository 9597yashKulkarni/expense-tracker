/**
 * Synthetic categorisation eval: runs labelled narrations through the built-in heuristics only.
 * Usage: node scripts/categorisation-eval.mjs [--module path/to/matcher.mjs] [--verbose]
 * The module must export matchHeuristicSlug(fields, direction). The set is hand-written by the
 * same people who wrote the keywords, so treat the numbers as an optimistic regression gauge,
 * not a real-world accuracy figure.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const modIdx = args.indexOf('--module');
const modPath = modIdx >= 0 ? path.resolve(args[modIdx + 1]) : path.join(here, '../src/services/categoryHeuristics.js');
const verbose = args.includes('--verbose');
const { matchHeuristicSlug } = await import(pathToFileURL(modPath).href);
const data = JSON.parse(fs.readFileSync(path.join(here, 'categorisation-eval.data.json'), 'utf8'));

let labelled = 0, assigned = 0, correct = 0, wrongAssign = 0, unlabelled = 0, falseOnUnlabelled = 0;
const misses = [];
for (const row of data) {
  const got = matchHeuristicSlug({ payee: row.text, rawText: row.text }, row.direction);
  if (row.expected) {
    labelled += 1;
    if (got) assigned += 1;
    if (got === row.expected) correct += 1;
    else if (got) { wrongAssign += 1; misses.push(`WRONG ${row.direction} "${row.text}" expected ${row.expected} got ${got}`); }
    else misses.push(`MISS  ${row.direction} "${row.text}" expected ${row.expected}`);
  } else {
    unlabelled += 1;
    if (got) { falseOnUnlabelled += 1; misses.push(`FALSE ${row.direction} "${row.text}" (should stay unassigned) got ${got}`); }
  }
}
const pct = (a, b) => (b ? `${((100 * a) / b).toFixed(1)}%` : 'n/a');
console.log(`module: ${modPath}`);
console.log(`rows: ${data.length} (${labelled} with a true category, ${unlabelled} deliberately ambiguous)`);
console.log(`coverage (labelled rows assigned):   ${assigned}/${labelled} = ${pct(assigned, labelled)}`);
console.log(`accuracy (correct among assigned):   ${correct}/${assigned} = ${pct(correct, assigned)}`);
console.log(`correct of all labelled rows:        ${correct}/${labelled} = ${pct(correct, labelled)}`);
console.log(`wrong assignments (labelled):        ${wrongAssign}`);
console.log(`ambiguous rows wrongly assigned:     ${falseOnUnlabelled}/${unlabelled}`);
if (verbose) console.log(misses.join('\n'));
