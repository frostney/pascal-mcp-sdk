'use client';

import { useLayoutEffect, useRef, useState } from 'react';
import {
  builds, choices, groupId, isHttp, launchTask, modes, policies, repeats, runCount, systems, tests,
  streaming, streamLoads, streamMetrics, streamPlan, type Metric, type Mode, type StreamTest, type System,
} from './cases';
import { format, type Results, type Summary } from './summary';
import { RunDetails } from './run-details';
import styles from './benchmarks.module.css';

const metrics: Record<Metric, string> = {
  p50: 'Median', p95: '95th percentile', p99: '99th percentile',
  rps: 'Throughput', eps: 'Events per second', rss: 'After discovery', peak: 'Peak memory',
};

const tasks = {
  ...tests,
  stream: streaming,
  memory: {
    startup: 'Startup · one tool',
    loaded: 'Startup · seven tools and fixtures',
    ...tests.warm,
  },
};

const description: Record<string, string> = {
  greet: 'Call a tool that returns “Hello, Ada!”.',
  search: 'Search 250 titles for “pascal” and return 20 structured matches.',
  events: 'Parse a recording log with 600 cursor samples and 12 button events in memory.',
  png: 'Return a 2,000 × 1,299 PNG (289 KiB) as Base64 in a tool result.',
  large: 'Return a 3,600 × 2,338 PNG (1.30 MiB) as Base64 in a tool result.',
  sequence: 'Request a screenshot, then click twice on a simulated desktop. Each call returns a 289 KiB PNG.',
};

type Selection = { system: System; mode: Mode; task: string; metric: Metric; fresh: boolean; clients: string };
type PlottedRow = Summary & { value: NonNullable<Summary[Metric]> };
const initial: Selection = { system: 'macos', mode: 'cold', task: 'greet', metric: 'p50', fresh: false, clients: '' };

function metricsFor(mode: Mode, task: string): Metric[] {
  return mode === 'stream' ? streamMetrics[task as StreamTest] : choices[mode];
}

function selectMode(mode: Mode, requested = '', clients = '') {
  const task = Object.hasOwn(tasks[mode], requested) ? requested : Object.keys(tasks[mode])[0];
  const loads = mode === 'stream' ? streamLoads(task) : [''];
  return { mode, task, metric: metricsFor(mode, task)[0],
    clients: loads.includes(clients) ? clients : loads[loads.length - 1] };
}

function readSelection(): Selection {
  const params = new URLSearchParams(window.location.search);
  const system = params.get('os') === 'linux' ? 'linux' : 'macos';
  const view = params.get('view') as Mode;
  const mode = Object.hasOwn(modes, view) ? view : initial.mode;
  const first = selectMode(mode, params.get('task') ?? '', params.get('clients') ?? '');
  const metric = params.get('metric') as Metric;
  return { system, ...first,
    metric: metricsFor(mode, first.task).includes(metric) ? metric : first.metric,
    fresh: isHttp(mode) && params.get('connections') === 'fresh' };
}

function title({ mode, metric, task }: Selection) {
  if (metric === 'peak') return 'Peak resident memory';
  if (metric === 'rss') return launchTask(mode, task) ? 'Memory after first greeting' : 'Memory after discovery';
  if (mode === 'cold') return 'Time to first result';
  if (metric === 'rps') return 'Successful calls per second';
  if (metric === 'eps') return 'Progress events per second';
  if (mode === 'stream') {
    const label = { first: 'time to first event', gap: 'gap between events', burst: 'stream duration',
      mixed: 'greeting latency', cancel: 'time to handler exit' };
    return metrics[metric] + ' ' + label[task as StreamTest];
  }
  return metrics[metric] + ' response time';
}

function higher(metric: Metric) {
  return metric === 'rps' || metric === 'eps';
}

function units(metric: Metric) {
  if (metric === 'eps') return 'events/s';
  if (metric === 'rps') return 'calls/s';
  return metric === 'rss' || metric === 'peak' ? 'MiB' : 'ms';
}

function RangeChart({ rows, current }: { rows: PlottedRow[]; current: Selection }) {
  const { mode, metric, task } = current;
  const launch = launchTask(mode, task);
  const cadence = mode === 'stream' && task === 'gap';
  const low = Math.min(cadence ? streamPlan.pauseMs : Infinity, ...rows.map((row) => row.value.low));
  const high = Math.max(cadence ? streamPlan.pauseMs : 0, ...rows.map((row) => row.value.high));
  const log = high / low > 10;
  const start = log ? Math.floor(Math.log10(low)) : 0;
  // Round linear axes out to two significant digits so the middle label
  // can show exactly half the endpoint at the chart's usual precision.
  const step = 10 ** (Math.floor(Math.log10(high)) - 1);
  const end = log ? Math.ceil(Math.log10(high)) : Math.ceil(high / step) * step;
  const position = (v: number) => 100 * ((log ? Math.log10(v) : v) - start) / (end - start);
  const ticks = log
    ? Array.from({length: end - start + 1}, (_, i) => 10 ** (start + i))
    : [0, end / 2, end];
  const unit = units(metric);
  return (
    <figure className={styles.figure}>
      <figcaption className={styles.heading}>
        <h2>{title(current)}</h2>
        <span>{cadence ? `Pause · ${streamPlan.pauseMs} ms` : higher(metric) ? 'Higher is better' : 'Lower is better'}</span>
      </figcaption>
      <div className={styles.axis} aria-hidden="true">
        <span>Server</span>
        <div className={styles.scale}>
          {ticks.map((t) => <span key={t} style={{ left: position(t) + '%' }}>{t.toLocaleString('en-US', { maximumSignificantDigits: 3 })}</span>)}
        </div>
        <span>{unit}</span>
        <span>Range</span>
      </div>
      <ol>
        {rows.map((row) => {
          const v = row.value;
          const left = position(v.low);
          const [name, version] = builds[row.id];
          return (
            <li key={row.id} className={styles.row} data-server={row.id}>
              <div className={styles.label}>{name} <small>{version}</small></div>
              <div className={styles.track} aria-hidden="true">
                {cadence && <span className={styles.target} style={{ left: position(streamPlan.pauseMs) + '%' }} />}
                <i style={{ left: left + '%', width: (position(v.high)-left) + '%' }} />
                <b style={{ left: position(v.median) + '%' }} />
              </div>
              <span className="sr-only">Median </span>
              <strong>{format(v.median)} <span className="sr-only">{unit}</span></strong>
              <span className={styles.range}><span className="md:sr-only">Range </span>{format(v.low)}–{format(v.high)} <span className="sr-only">{unit}</span></span>
            </li>
          );
        })}
      </ol>
      <p className={styles.caption}>
        Each dot marks the median. Lines span the full range across {launch ? 'all launches' : `the ${repeats} runs`}.
        {' '}{log ? 'Log scale. Each tick is 10× the previous value.' : 'Linear scale.'}
        {isHttp(mode) && ' Connection reuse and failures appear below.'}
        {cadence && ` Vertical marks show the ${streamPlan.pauseMs} ms pause after each update.`}
      </p>
    </figure>
  );
}

function taskNote({ mode, task, metric, clients }: Selection) {
  if (mode === 'stream') {
    const notes = {
      first: 'Time from starting a fresh HTTP request to receiving the first complete progress event. Headers and keepalives do not count.',
      gap: `The tool pauses for ${streamPlan.pauseMs} ms after each update. Short gaps can mean several updates reached the client together.`,
      burst: `Send ${streamPlan.burst.updates} updates per tool call with no pause. Run ${streamPlan.burst.calls} calls with ` + (clients === '1' ? 'one client.' : clients + ' clients.'),
      mixed: `Schedule ${streamPlan.mixed.ratePerSecond} greetings per second ` + (clients === '0' ? 'with no streams open for a baseline.' :
        `while ${clients} open streams pause for ${streamPlan.pauseMs} ms after each update.`),
      cancel: `Close the HTTP response after update ${streamPlan.cancel.closeAfter} of ${streamPlan.cancel.updates}. Measure until the client receives the handler’s exit message.`,
    };
    return notes[task as StreamTest];
  }
  const launch = launchTask(mode, task);
  if (launch) {
    const count = runCount(mode, task);
    const start = mode === 'cold' ? 'Start a new process, discover the server, list its tools and get the first greeting over stdio. ' : '';
    return start + `${count} launches per build` + (launch === 'full'
      ? ', including loading the catalog, event logs and PNGs.' : ' with just the greeting tool.');
  }
  if (mode === 'memory' && metric === 'rss') {
    return 'All seven tools are loaded. The client has listed them over stdio and has yet to call the selected tool.';
  }
  const prefix = mode === 'warm' || mode === 'memory' ? 'Warm stdio · ' : '';
  return prefix + description[task.split('/')[0]];
}

export function Explorer({ results }: { results: Results }) {
  const [selection, setSelection] = useState<Selection | null>(null);
  const pendingLink = useRef<number | undefined>(undefined);
  const current = selection ?? initial;
  const { system, mode, task, metric, fresh, clients } = current;
  const host = systems[system];
  const workloads: Record<string, string> = tasks[mode];
  const launch = Boolean(launchTask(mode, task));
  const http = isHttp(mode);
  const loads = mode === 'stream' ? streamLoads(task) : [];
  const loadLabel = task === 'mixed' ? 'Open streams' : 'Clients';
  const options = metricsFor(mode, task);
  const policy = fresh ? 'fresh' : 'default';
  const metricLabel = (m: Metric) => m === 'rss' && launch ? 'After first greeting' : metrics[m];
  const summary = [host.name, modes[mode], workloads[task]];
  if (options.length > 1) summary.push(metricLabel(metric));
  if (loads.length > 1) summary.push(loadLabel + ' · ' + clients);
  if (http) summary.push(policies[policy]);
  const rows = results[groupId(system, mode, task, clients || policy)].map((row) => {
    const value = row[metric];
    if (!value) throw new Error(`Missing ${metric} for ${mode}/${task}`);
    return { ...row, value };
  }).sort((a, b) => (higher(metric) ? -1 : 1) * (a.value.median - b.value.median));

  useLayoutEffect(() => {
    const restore = () => {
      window.clearTimeout(pendingLink.current);
      setSelection(readSelection());
    };
    restore();
    window.addEventListener('popstate', restore);
    return () => {
      window.clearTimeout(pendingLink.current);
      window.removeEventListener('popstate', restore);
    };
  }, []);

  function choose(change: Partial<Selection>) {
    const next = { ...current, ...change };
    if (!isHttp(next.mode)) next.fresh = false;
    setSelection(next);
    const previous = window.location.href;
    const url = new URL(previous);
    url.searchParams.set('os', next.system);
    url.searchParams.set('view', next.mode);
    url.searchParams.set('task', next.task);
    url.searchParams.set('metric', next.metric);
    if (next.fresh) url.searchParams.set('connections', 'fresh');
    else url.searchParams.delete('connections');

    if (next.mode === 'stream' && streamLoads(next.task).length > 1) url.searchParams.set('clients', next.clients);
    else url.searchParams.delete('clients');

    // WebKit rate-limits history updates by design (https://bugs.webkit.org/show_bug.cgi?id=156115).
    // Retry only the latest choice for up to 31 seconds if a write throws or has no effect.
    window.clearTimeout(pendingLink.current);
    function saveLink(delay: number) {
      if (window.location.href !== previous) return;
      try {
        window.history.replaceState(window.history.state, '', url);
        if (window.location.href === url.href) return;
      } catch (error) {
        if (!(error instanceof DOMException && error.name === 'SecurityError')) throw error;
      }
      if (delay <= 16_000) {
        pendingLink.current = window.setTimeout(() => saveLink(delay * 2), delay);
      }
    }
    if (url.href !== previous) saveLink(1000);
  }

  return (
    <div className={styles.explorer} data-pending={selection === null}>
      {selection === null && (
        <p className={styles.fallback}>
          Default view · Startup on macOS. Both CSVs include results for macOS and Linux.
          JavaScript enables shared views and filters.
        </p>
      )}
      <div className={styles.platforms}>
        <div className={styles.os} role="group" aria-label="Operating system">
          {(Object.keys(systems) as System[]).map((key) => (
            <button key={key} type="button" aria-pressed={system === key} onClick={() => choose({ system: key })}>
              {systems[key].name}
            </button>
          ))}
        </div>
        <span>{host.os} · {host.hardware}</span>
      </div>
      <div className={styles.modes} role="group" aria-label="Measurement">
        {(Object.keys(modes) as Mode[]).map((key) => (
          <button key={key} type="button" aria-pressed={mode === key} onClick={() => {
            if (key === mode) return;
            const next = selectMode(key);
            if ((mode === 'warm' && key === 'memory') || (mode === 'memory' && key === 'warm')) {
              if (Object.hasOwn(tasks[key], task)) next.task = task;
            }
            choose(next);
          }}>
            {modes[key]}
          </button>
        ))}
      </div>
      <div className={styles.filters}>
        <label>
          Workload
          <select value={task} onChange={e => {
            const task = e.target.value;
            choose(mode === 'stream' ? selectMode(mode, task) : { task });
          }}>
            {Object.entries(workloads).map(([value, label]) => <option value={value} key={value}>{label}</option>)}
          </select>
        </label>
        {options.length > 1 && (
          <label>
            Metric
            <select value={metric} onChange={e => choose({metric: e.target.value as Metric})}>
              {options.map((m) => <option key={m} value={m}>{metricLabel(m)}</option>)}
            </select>
          </label>
        )}
        {loads.length > 1 && (
          <label>
            {loadLabel}
            <select value={clients} onChange={e => choose({clients: e.target.value})}>
              {loads.map(n => <option key={n} value={n}>{n}</option>)}
            </select>
          </label>
        )}
        {http && (
          <label>
            Connections
            <select value={policy} onChange={e => choose({fresh: e.target.value === 'fresh'})}>
              {Object.entries(policies).map(([key, label]) => <option value={key} key={key}>{label}</option>)}
            </select>
          </label>
        )}
      </div>
      <div className="sr-only" aria-live="polite" aria-atomic="true">
        {summary.join(' · ')}
      </div>
      <p className={styles.note}>{taskNote(current)}</p>
      <RangeChart rows={rows} current={current} />
      <RunDetails rows={rows} results={results} current={current} label={title(current) + ' (' + units(metric) + ')'} />
    </div>
  );
}
