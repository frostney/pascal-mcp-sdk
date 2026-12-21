import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { builds, systems, tests, groupId, type Build, type System, type Metric } from './cases';

// One row per process. Only the summaries are sent to the interactive chart.
const csvName = 'benchmarks/6.0.0.csv';
const columns = 'platform,build,mode,task,policy,load,run,ok,failed,warmup_failed,first_ms,p50_ms,p95_ms,p99_ms,max_ms,seconds,acquisitions,reused,lag_p99_ms,scheduled_p99_ms,rss_kib,peak_kib,after_kib,exit_peak_kib';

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

function parseFile() {
  const [header, ...lines] = readFileSync(join(process.cwd(), 'public', csvName), 'utf8').trim().split(/\r?\n/);
  if (header !== columns) throw new Error('Unexpected benchmark CSV header');
  const groups = new Map<string, Run[]>();
  for (const line of lines) {
    const [platform, id, mode, task, policy, load, ...cells] = line.split(',');
    const [trial, ok, failed, warmupFailed, first, p50, p95, p99, max, seconds, acquired, reused, , , rss, peak, after, exitPeak] = cells.map(Number);
    // Startup, tool and HTTP trials have different sets of measurements.
    const required = (index: number) => {
      if (index === 4) return mode === 'cold';
      if ((index >= 5 && index <= 8) || index >= 16) return mode !== 'cold';
      if (index >= 9 && index <= 11) return mode === 'ramp' || mode === 'rate';
      if (index >= 12 && index <= 13) return mode === 'rate';
      return true;
    };
    const key = [platform, mode, task, policy, load, id].join('/');
    const group = groups.get(key) ?? [];
    if (cells.length !== 18 || trial !== group.length + 1 || !(ok > 0 && peak >= rss && rss > 0) ||
        (mode !== 'cold' && (!after || !exitPeak || peak !== Math.max(rss, after, exitPeak))) ||
        cells.some((value, index) => required(index) !== (value.trim() !== '') ||
          !Number.isFinite(Number(value)) || Number(value) < 0) ||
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
  const mid = v.length / 2;
  return { median: (v[mid-1] + v[mid])/2, low: v[0], high: v[v.length-1] };
}

function summarize(id: Build, runs: Run[]) {
  const sum = (key: keyof Run) => runs.reduce((total, r) => total + r[key], 0);
  return {
    id,
    ok: sum('ok'),
    failed: sum('failed'),
    reuse: sum('acquired') ? 100 * sum('reused') / sum('acquired') : null,
    p50: distribution(runs, 'p50'),
    p95: distribution(runs, 'p95'),
    p99: distribution(runs, 'p99'),
    rps: distribution(runs, 'rps'),
    rss: distribution(runs, 'rss'),
    peak: distribution(runs, 'peak'),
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
        for (const policy of (mode === 'ramp' || mode === 'rate') ? ['default', 'fresh'] : ['']) {
          const key = groupId(system, mode, test, policy);
          const expected = mode === 'cold' ? (test === 'greet' ? 24 : 12) : 6;
          results[key] = (Object.keys(builds) as Build[]).map((id) => {
            const name = key + '/' + id;
            const runs = groups.get(name);
            if (runs?.length !== expected) throw new Error('Missing benchmark runs for ' + name);
            groups.delete(name);
            return summarize(id, runs);
          });
        }
      }
    }
  }
  if (groups.size) throw new Error('Unrecognized benchmark runs');
  return { results, csvName };
}
