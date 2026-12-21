import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { streamingCsv } from '@/lib/shared';
import { builds, groupId, repeats, streaming, streamLoads, systems, type Build, type StreamTest, type System } from './cases';
import { distribution, type Results, type Summary } from './summary';

// First event and gap measurements come from the same paced streams.
const fields = {
  run: 'all', streams: 'all', events: 'all', greetings: 'all', peak_kib: 'all',
  first_p50_ms: 'paced', first_p95_ms: 'paced', gap_p50_ms: 'paced', gap_p95_ms: 'paced',
  gap_p99_ms: 'paced', bunched: 'paced', late: 'paced', seconds: 'burst', lag_p99_ms: 'mixed',
  cancelled: 'cancel', interrupted: 'cancel', completed: 'cancel',
  p50_ms: 'all', p95_ms: 'all', p99_ms: 'all', max_ms: 'all',
};
type Run = Record<keyof typeof fields, number>;
const names = Object.keys(fields) as (keyof Run)[];
const columns = ['platform', 'build', 'scenario', 'clients', ...names].join(',');

function valid(r: Run, scenario: string, clients: number) {
  const integers = [r.run, r.streams, r.events, r.greetings, r.peak_kib, r.bunched, r.late,
    r.cancelled, r.interrupted, r.completed];
  if (!integers.every(Number.isSafeInteger) || !r.peak_kib ||
      !(0 < r.p50_ms && r.p50_ms <= r.p95_ms && r.p95_ms <= r.p99_ms && r.p99_ms <= r.max_ms)) return false;
  switch (scenario) {
    case 'paced':
      return r.streams === 24 && r.events === 11 * r.streams && !r.greetings &&
        0 < r.first_p50_ms && r.first_p50_ms <= r.first_p95_ms && r.first_p95_ms <= r.p95_ms &&
        0 < r.gap_p50_ms && r.gap_p50_ms <= r.gap_p95_ms && r.gap_p95_ms <= r.gap_p99_ms &&
        r.gap_p99_ms <= r.max_ms && r.bunched + r.late <= r.events - r.streams;
    case 'burst':
      return r.streams === 192 && r.events === 64 * r.streams && !r.greetings &&
        r.seconds * 1000 >= r.max_ms && Number.isFinite(r.events / r.seconds);
    case 'mixed':
      return r.streams === clients && r.events === 141 * clients && r.greetings === 160;
    case 'cancel':
      return r.streams === 24 && r.events === 3 * r.streams && r.greetings === r.streams &&
        r.cancelled + r.interrupted + r.completed === r.streams;
    default:
      return false;
  }
}

function parseFile() {
  const file = readFileSync(join(process.cwd(), 'public', streamingCsv), 'utf8');
  const [header, ...lines] = file.trimEnd().split(/\r?\n/);
  if (header !== columns) throw new Error('Unexpected streaming CSV header');
  const groups = new Map<string, Run[]>();
  for (const line of lines) {
    const [os, id, scenario, clients, ...cells] = line.split(',');
    const key = [os, scenario, clients, id].join('/');
    if (cells.length !== names.length) throw new Error('Wrong streaming column count for ' + key);
    const run = {} as Run;
    for (const [i, name] of names.entries()) {
      const cell = cells[i].trim();
      const required = fields[name] === 'all' || fields[name] === scenario;
      const n = Number(cell);
      if (required !== (cell !== '') || !Number.isFinite(n) || n < 0) {
        throw new Error(`Invalid streaming ${name} for ${key}`);
      }
      run[name] = n;
    }
    const group = groups.get(key) ?? [];
    if (run.run !== group.length + 1 || !valid(run, scenario, Number(clients))) {
      throw new Error('Invalid streaming run for ' + key);
    }
    group.push(run);
    groups.set(key, group);
  }
  return groups;
}

function summarize(id: Build, runs: Run[], task: StreamTest): Summary {
  const sum = (key: keyof Run) => runs.reduce((total, r) => total + r[key], 0);
  const range = (key: keyof Run) => distribution(runs.map(r => r[key]));
  if (task === 'first') return { id, p50: range('first_p50_ms'), p95: range('first_p95_ms') };
  if (task === 'gap') {
    return { id, p50: range('gap_p50_ms'), p95: range('gap_p95_ms'), p99: range('gap_p99_ms'),
      gaps: { bunched: sum('bunched'), late: sum('late') } };
  }
  const row: Summary = { id, p50: range('p50_ms'), p95: range('p95_ms') };
  if (task === 'cancel') {
    row.exits = { cancelled: sum('cancelled'), interrupted: sum('interrupted'), completed: sum('completed') };
  } else {
    row.p99 = range('p99_ms');
    row.peak = distribution(runs.map(r => r.peak_kib / 1024));
    if (task === 'burst') row.eps = distribution(runs.map(r => r.events / r.seconds));
  }
  return row;
}

export function streamMeasurements() {
  const groups = parseFile();
  const remaining = new Set(groups.keys());
  const results: Results = {};
  for (const os of Object.keys(systems) as System[]) {
    for (const task of Object.keys(streaming) as StreamTest[]) {
      const source = task === 'first' || task === 'gap' ? 'paced' : task;
      for (const load of streamLoads(task)) {
        results[groupId(os, 'stream', task, load)] = (Object.keys(builds) as Build[]).map(id => {
          const key = [os, source, load, id].join('/');
          const runs = groups.get(key);
          if (runs?.length !== repeats) throw new Error('Missing streaming runs for ' + key);
          remaining.delete(key);
          return summarize(id, runs, task);
        });
      }
    }
  }
  if (remaining.size) throw new Error('Unrecognized streaming runs');
  return results;
}
