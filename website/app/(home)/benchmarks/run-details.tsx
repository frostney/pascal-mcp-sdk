import { builds, groupId, isHttp, repeats, streamLoads, streamPlan, type Metric, type Mode, type System } from './cases';
import { format, type Results, type Summary } from './summary';
import styles from './benchmarks.module.css';

function percentage(value: number | null) {
  if (value === null) return '—';
  if (value > 99.9 && value < 100) return '>99.9%';
  if (value < 0.1 && value > 0) return '<0.1%';
  return format(value) + '%';
}

type Detail = {
  caption: string;
  headings: string[];
  values: (row: Summary) => (string | number)[];
  note: string;
};

type Props = {
  rows: Summary[];
  results: Results;
  current: { system: System; mode: Mode; task: string; metric: Metric };
  label: string;
};

function burstNote(metric: Metric) {
  const { calls, updates } = streamPlan.burst;
  if (metric === 'peak') return `Peak memory includes server startup and all ${calls} calls.`;
  if (metric === 'eps') return `Each run delivered ${format(calls * updates)} updates. Throughput includes the time to receive all final replies.`;
  return 'Stream duration runs from the start of each call to the arrival of its final reply.';
}

function details({ current: { mode, system, task, metric }, results, label }: Props): Detail | null {
  if (isHttp(mode)) {
    return {
      caption: 'HTTP requests across ' + repeats + ' runs',
      headings: ['Successful', 'Failed', 'Reused'],
      values: ({ http }) => [http!.ok, http!.failed, percentage(http!.reuse)],
      note: 'Successful requests exclude warmup. Failures include warmup. Reuse shows how often the client got an existing connection. A server can close each connection even when the client allows reuse.',
    };
  }
  if (mode !== 'stream' || task === 'first') return null;
  if (task === 'gap') {
    const { calls, updates } = streamPlan.paced;
    const gaps = calls * (updates - 1) * repeats;
    return {
      caption: 'Gaps between consecutive progress events',
      headings: [`Under ${streamPlan.paced.bunchedMs} ms`, `Over ${streamPlan.paced.lateMs} ms`],
      values: ({ gaps }) => [gaps!.bunched, gaps!.late],
      note: `Each call delivered ${updates} updates. We checked ${format(gaps)} gaps per server across ${repeats} runs, excluding pauses between calls.`,
    };
  }
  if (task === 'cancel') {
    return {
      caption: `How handlers stopped after ${repeats * streamPlan.cancel.calls} disconnects`,
      headings: ['Cancelled', 'Interrupted', 'Completed'],
      values: ({ exits }) => [exits!.cancelled, exits!.interrupted, exits!.completed],
      note: `Cancelled means the handler observed cancellation. Interrupted includes a failed send or a dropped task. Completed means all ${streamPlan.cancel.updates} updates ran. The client checked a greeting after every exit.`,
    };
  }
  const mixed = task === 'mixed';
  const loads = streamLoads(task);
  return {
    caption: label + (mixed ? ' by open stream count' : ' by client count'),
    headings: loads.map(n => `${n} ${mixed ? 'streams' : n === '1' ? 'client' : 'clients'}`),
    values: ({ id }) => loads.map(n => {
      const group = results[groupId(system, 'stream', task, n)];
      return group.find(row => row.id === id)![metric]!.median;
    }),
    note: mixed
      ? 'Zero streams gives the baseline. The client checked that each greeting started and finished while every requested stream was sending progress.'
      : burstNote(metric),
  };
}

export function RunDetails(props: Props) {
  const detail = details(props);
  if (!detail) return null;
  return (
    <>
      <table className={styles.connections}>
        <caption>{detail.caption}</caption>
        <thead>
          <tr>
            <th scope="col">Server</th>
            {detail.headings.map(text => <th key={text} scope="col">{text}</th>)}
          </tr>
        </thead>
        <tbody>
          {props.rows.map(row => (
            <tr key={row.id}>
              <th scope="row">{builds[row.id][0]} {row.id.startsWith('pascal') && <small>{builds[row.id][1]}</small>}</th>
              {detail.values(row).map((value, i) => (
                <td key={detail.headings[i]}>{typeof value === 'number' ? format(value) : value}</td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      <p className={styles.caption}>{detail.note}</p>
    </>
  );
}
