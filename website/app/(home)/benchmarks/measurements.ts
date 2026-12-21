import { readRuns } from './read-runs';
import { benchmarkCsv } from '@/lib/shared';
import { builds, choices, systems, tests, groupId, isHttp, policies, runCount, type Build, type System } from './cases';
import { distribution, type Results, type Summary } from './summary';
import { streamMeasurements } from './stream-measurements';

// One row per process. Only the summaries are sent to the interactive chart.
// The CSV has a fixed order. Each numeric column is populated only for the runs that measure it.
const fields = {
  run: 'all', ok: 'all', failed: 'all', warmup_failed: 'all', first_ms: 'cold',
  p50_ms: 'repeated', p95_ms: 'repeated', p99_ms: 'repeated', max_ms: 'repeated',
  seconds: 'http', acquisitions: 'http', reused: 'http', lag_p99_ms: 'rate', scheduled_p99_ms: 'rate',
  rss_kib: 'all', peak_kib: 'all', after_kib: 'repeated', exit_peak_kib: 'repeated',
} as const;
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
  const rows = readRuns(benchmarkCsv, 'benchmark', ['platform', 'build', 'mode', 'task', 'policy', 'load'], fields);
  const groups = new Map<string, Run[]>();
  for (const { categories: [platform, id, mode, task, policy, load], run: values } of rows) {
    const key = [platform, mode, task, policy, load, id].join('/');
    const group = groups.get(key) ?? [];
    const {
      run, ok, failed, warmup_failed: warmupFailed, first_ms: first, p50_ms: p50, p95_ms: p95,
      p99_ms: p99, max_ms: max, seconds, acquisitions: acquired, reused,
      rss_kib: rss, peak_kib: peak, after_kib: after, exit_peak_kib: exitPeak,
    } = values;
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

function summarize(id: Build, runs: Run[], mode: keyof typeof tests): Summary {
  const sum = (key: keyof Run) => runs.reduce((total, r) => total + r[key], 0);
  // The Memory view reuses measurements from the two stdio modes.
  const metrics = isHttp(mode) ? choices[mode] : [...choices[mode], ...choices.memory];
  const row: Summary = { id };
  for (const metric of metrics) row[metric] = distribution(runs.map((run) => run[metric]));
  if (isHttp(mode)) {
    row.http = { ok: sum('ok'), failed: sum('failed'),
      reuse: sum('acquired') ? 100 * sum('reused') / sum('acquired') : null };
  }
  return row;
}

export function measurements() {
  const groups = parseFile();
  const results: Results = streamMeasurements();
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
  if (groups.size) throw new Error('Unrecognized benchmark runs for ' + [...groups.keys()].join(', '));
  return results;
}
