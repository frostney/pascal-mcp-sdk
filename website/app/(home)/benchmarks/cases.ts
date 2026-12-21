import edition from '@/lib/benchmark.json';

export const { systems, builds } = edition;

export const tests = {
  cold: {
    greet: 'One tool',
    full: 'Seven tools and fixtures',
  },
  warm: {
    greet: 'Greeting',
    search: 'Typed search',
    events: 'Recording analysis',
    png: 'Medium PNG',
    large: 'Large PNG',
    sequence: 'Screenshot and two clicks',
  },
  ramp: {
    'greet/32': 'Greeting · 32 clients',
    'greet/8': 'Greeting · 8 clients',
    'greet/1': 'Greeting · 1 client',
    'search/8': 'Typed search · 8 clients',
    'events/8': 'Recording analysis · 8 clients',
    'png/8': 'Medium PNG · 8 clients',
  },
  rate: {
    'greet/200': '200 greetings/s',
    'greet/1000': '1,000 greetings/s',
  },
};

export const modes = {
  cold: 'Startup',
  warm: 'Tool calls',
  ramp: 'HTTP load',
  rate: 'HTTP latency',
  stream: 'Streaming',
  memory: 'Memory',
};

export type Mode = keyof typeof modes;
export type System = keyof typeof systems;
export type Build = keyof typeof builds;
type StandardMetric = 'p50' | 'p95' | 'p99' | 'rps' | 'rss' | 'peak';
export type Metric = StandardMetric | 'eps';

export const choices: Record<Exclude<Mode, 'stream'>, StandardMetric[]> = {
  cold: ['p50'], warm: ['p50', 'p95', 'p99'], ramp: ['rps', 'p50', 'p95', 'p99', 'peak'],
  rate: ['p99', 'p50', 'p95', 'peak'], memory: ['peak', 'rss'],
};

export const streamPlan = {
  pauseMs: 20,
  paced: { calls: 24, updates: 11, bunchedMs: 5, lateMs: 40 },
  burst: { calls: 192, updates: 64 },
  mixed: { greetings: 160, updates: 141, ratePerSecond: 100 },
  cancel: { calls: 24, closeAfter: 3, updates: 101 },
};

export const streaming = {
  first: 'First progress event',
  gap: 'Time between updates',
  burst: 'Concurrent streams',
  mixed: 'Greetings during streams',
  cancel: 'Cancellation',
};

export type StreamTest = keyof typeof streaming;
export const streamMetrics: Record<StreamTest, Metric[]> = {
  first: ['p50', 'p95'],
  gap: ['p50', 'p95', 'p99'],
  burst: ['eps', 'p50', 'p95', 'p99', 'peak'],
  mixed: ['p99', 'p50', 'p95', 'peak'],
  cancel: ['p50', 'p95'],
};

export function streamLoads(task: string) {
  if (task === 'burst') return ['1', '8', '32'];
  if (task === 'mixed') return ['0', '8', '32'];
  return ['1'];
}

export const policies = { default: 'Allow reuse', fresh: 'Always open new' };
export const repeats = 6;

export function isHttp(mode: string) {
  return mode === 'ramp' || mode === 'rate';
}

const memoryLaunch = { startup: 'greet', loaded: 'full' } as const;

export function launchTask(mode: Mode, task: string) {
  if (mode === 'cold') return task;
  if (mode === 'memory' && Object.hasOwn(memoryLaunch, task)) {
    return memoryLaunch[task as keyof typeof memoryLaunch];
  }
}

export function runCount(mode: Mode, task: string) {
  const launch = launchTask(mode, task);
  if (!launch) return repeats;
  return launch === 'greet' ? 24 : 12;
}

export function groupId(system: System, mode: Mode, test: string, policy: string) {
  if (mode === 'stream') return [system, mode, test, policy].join('/');
  const launch = launchTask(mode, test);
  if (launch) return [system, 'cold', launch, '', ''].join('/');
  const [task, load = ''] = test.split('/');
  const source = mode === 'memory' ? 'warm' : mode;
  return [system, source, task, load ? policy : '', load].join('/');
}
