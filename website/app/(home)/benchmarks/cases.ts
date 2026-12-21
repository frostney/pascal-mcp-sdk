export const systems = {
  macos: {name: 'macOS', hardware: 'Apple M5 Max · 18 cores · arm64', os: 'macOS 27.0.1'},
  linux: {name: 'Linux', hardware: 'AMD Ryzen AI Max+ 395 · 16 cores · x86-64', os: 'Linux Mint 22.3'},
};

export const builds = {
  pascal324: ['Pascal', 'FPC 3.2.4'],
  pascal331: ['Pascal', 'FPC 3.3.1+18'],
  go: ['Go', 'SDK 1.9.1'],
  python: ['Python', 'SDK 2.3.0'],
  rust: ['Rust', 'rmcp 3.15.0'],
  typescript: ['TypeScript', 'SDK 2.5.0'],
};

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
  memory: 'Memory',
};

export type Mode = keyof typeof modes;
export type System = keyof typeof systems;
export type Build = keyof typeof builds;
export type Metric = 'p50' | 'p95' | 'p99' | 'rps' | 'rss' | 'peak';

export const choices: Record<Mode, Metric[]> = {
  cold: ['p50'], warm: ['p50', 'p95', 'p99'], ramp: ['rps', 'p50', 'p95', 'p99', 'peak'],
  rate: ['p99', 'p50', 'p95', 'peak'], memory: ['peak', 'rss'],
};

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
  const launch = launchTask(mode, test);
  if (launch) return [system, 'cold', launch, '', ''].join('/');
  const [task, load = ''] = test.split('/');
  const source = mode === 'memory' ? 'warm' : mode;
  return [system, source, task, load ? policy : '', load].join('/');
}
