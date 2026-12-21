import type { Build, Metric } from './cases';

export function distribution(values: number[]) {
  if (!values.length) throw new Error('Cannot summarize an empty set of runs');
  const v = [...values].sort((a, b) => a - b);
  const mid = Math.floor(v.length / 2);
  const median = v.length % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  return { median, low: v[0], high: v[v.length - 1] };
}

export type Summary = Partial<Record<Metric, ReturnType<typeof distribution>>> & {
  id: Build;
  http?: { ok: number; failed: number; reuse: number | null };
  gaps?: { bunched: number; late: number };
  exits?: { cancelled: number; interrupted: number; completed: number };
};
export type Results = Record<string, Summary[]>;

export function sum<K extends string>(runs: Record<K, number>[], key: K) {
  return runs.reduce((total, run) => total + run[key], 0);
}

export function format(value: number) {
  return value.toLocaleString('en-US', { maximumFractionDigits: value >= 100 ? 0 : value >= 10 ? 1 : value >= 1 ? 2 : 3 });
}
