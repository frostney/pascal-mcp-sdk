import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { isHttp } from './cases';

// Both exports use a fixed set of unquoted labels followed by numeric columns.
// The third label names the mode or scenario. Only standard runs have repeated and HTTP fields.
export function readRuns<K extends string>(
  file: string, label: string, labels: string[], fields: Record<K, string>,
) {
  const names = Object.keys(fields) as K[];
  const [header, ...lines] = readFileSync(join(process.cwd(), 'public', file), 'utf8').trimEnd().split(/\r?\n/);
  if (header !== [...labels, ...names].join(',')) throw new Error('Unexpected ' + label + ' CSV header');
  return lines.map((line, index) => {
    const cells = line.split(',');
    const at = file + ' line ' + (index + 2);
    if (cells.length !== labels.length + names.length) throw new Error('Wrong ' + label + ' column count in ' + at);
    const categories = cells.slice(0, labels.length);
    const mode = categories[2];
    const run = {} as Record<K, number>;
    for (const [i, name] of names.entries()) {
      const text = cells[i + labels.length].trim();
      const needed = fields[name] === 'all' || fields[name] === mode ||
        (fields[name] === 'repeated' && mode !== 'cold') ||
        (fields[name] === 'http' && isHttp(mode));
      const n = Number(text);
      if (needed !== (text !== '') || !Number.isFinite(n) || n < 0) {
        throw new Error(`Invalid ${label} ${name} in ${at}`);
      }
      run[name] = n;
    }
    return { categories, run };
  });
}
