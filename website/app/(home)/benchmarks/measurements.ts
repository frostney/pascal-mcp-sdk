import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { benchmarkCsv } from '@/lib/shared';
import { builds, choices, systems, tests, groupId, isHttp, policies, runCount, type Build, type System, type Metric } from './cases';

// One row per process. Only the summaries are sent to the interactive chart.
// The CSV has a fixed order. Each numeric column is populated only for the runs that measure it.
const fields = {
  run: 'all', ok: 'all', failed: 'all', warmup_failed: 'all', first_ms: 'cold',
  p50_ms: 'repeated', p95_ms: 'repeated', p99_ms: 'repeated', max_ms: 'repeated',
  seconds: 'http', acquisitions: 'http', reused: 'http', lag_p99_ms: 'rate', scheduled_p99_ms: 'rate',
  rss_kib: 'all', peak_kib: 'all', after_kib: 'repeated', exit_peak_kib: 'repeated',
} as const;
const fieldNames = Object.keys(fields) as Array<keyof typeof fields>;
const columns = ['platform', 'build', 'mode', 'task', 'policy', 'load', ...fieldNames].join(',');

type Run = {
  ok: number;
  failed: number;
  p50: number;
  p95: number;
  p99: number;
  rss: number;
  peak: number;
  rps: number;
  reused: number;
  acquired: number;
};

function readNumbers(cells: string[], mode: string, key: string) {
  const required = {all: true, cold: mode === 'cold', repeated: mode !== 'cold', http: isHttp(mode), rate: mode === 'rate'};
  if (cells.length !== fieldNames.length) throw new Error('Wrong benchmark column count for ' + key);
  const values = {} as Record<keyof typeof fields, number>;
  for (const [index, name] of fieldNames.entries()) {
    const cell = cells[index].trim();
    const n = Number(cell);
    if (required[fields[name]] !== (cell !== '') || !Number.isFinite(n) || n < 0) {
      throw new Error(`Invalid benchmark ${name} for ${key}`);
    }
    values[name] = n;
  }
  return values;
}

function parseFile() {
  const [header, ...lines] = readFileSync(join(process.cwd(), 'public', benchmarkCsv), 'utf8').trim().split(/\r?\n/);
  if (header !== columns) throw new Error('Unexpected benchmark CSV header');
  const groups = new Map<string, Run[]>();
  for (const line of lines) {
    const [platform, id, mode, task, policy, load, ...cells] = line.split(',');
    const key = [platform, mode, task, policy, load, id].join('/');
    const group = groups.get(key) ?? [];
    const {
      run, ok, failed, warmup_failed: warmupFailed, first_ms: first, p50_ms: p50, p95_ms: p95,
      p99_ms: p99, max_ms: max, seconds, acquisitions: acquired, reused,
      rss_kib: rss, peak_kib: peak, after_kib: after, exit_peak_kib: exitPeak,
    } = readNumbers(cells, mode, `${key} run ${group.length + 1}`);
    if (run !== group.length + 1 || !(ok > 0 && peak >= rss && rss > 0) ||
        (mode !== 'cold' && (!after || !exitPeak || peak !== Math.max(rss, after, exitPeak))) ||
        ![ok, failed, warmupFailed, acquired, reused].every(Number.isSafeInteger) ||
        (!policy && (failed || warmupFailed)) ||
        (mode === 'cold' ? !first : !(0 < p50 && p50 <= p95 && p95 <= p99 && p99 <= max)) ||
        (policy && (!seconds || acquired < ok || reused > acquired || (policy === 'fresh' && reused)))) {
      throw new Error('Invalid benchmark run for ' + key);
    }
    group.push({ ok, failed: failed + warmupFailed, p50: first || p50, p95, p99, rss: rss / 1024, peak: peak / 1024,
      rps: seconds ? ok / seconds : 0, acquired, reused });
    groups.set(key, group);
  }
  return groups;
}

function distribution(runs: Run[], metric: Metric) {
  const v = runs.map((run) => run[metric]).sort((a, b) => a - b);
  const mid = Math.floor(v.length / 2);
  const median = v.length % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  return { median, low: v[0], high: v[v.length - 1] };
}

function summarize(id: Build, runs: Run[], mode: keyof typeof tests) {
  const sum = (key: keyof Run) => runs.reduce((total, r) => total + r[key], 0);
  // The Memory view reuses measurements from the two stdio modes.
  const metrics = isHttp(mode) ? choices[mode] : [...choices[mode], ...choices.memory];
  const values: Partial<Record<Metric, ReturnType<typeof distribution>>> = {};
  for (const metric of metrics) values[metric] = distribution(runs, metric);
  return {
    id,
    ok: sum('ok'),
    failed: sum('failed'),
    reuse: sum('acquired') ? 100 * sum('reused') / sum('acquired') : null,
    ...values,
  };
}

export type Summary = ReturnType<typeof summarize>;
export type Results = Record<string, Summary[]>;

export function measurements() {
  const groups = parseFile();
  const results: Results = {};
  for (const system of Object.keys(systems) as System[]) {
    for (const mode of Object.keys(tests) as (keyof typeof tests)[]) {
      for (const test of Object.keys(tests[mode])) {
        for (const policy of isHttp(mode) ? Object.keys(policies) : ['']) {
          const key = groupId(system, mode, test, policy);
          const expected = runCount(mode, test);
          results[key] = (Object.keys(builds) as Build[]).map((id) => {
            const name = key + '/' + id;
            const runs = groups.get(name);
            if (runs?.length !== expected) throw new Error('Missing benchmark runs for ' + name);
            groups.delete(name);
            return summarize(id, runs, mode);
          });
        }
      }
    }
  }
  if (groups.size) throw new Error('Unrecognized benchmark runs');
  return results;
}
