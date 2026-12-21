// Unit and Playwright regression tests for benchmark charts, guide tabs,
// Markdown exports and the interactive JSON viewer.
//
// Run after `npm run build` via:
//   npm test
// (or `node --test scripts/interactive-guides.test.mjs`)
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import {
  collectJsonPaths,
  describeJsonMessage,
  parseJsonDocument,
} from '../lib/json-tree.mjs';
import { rehypeJsonCapture, rehypeJsonWrap } from '../lib/rehype-json-viewer.mjs';
import { rehypeGuideTabs } from '../lib/rehype-guide-tabs.mjs';
import { isRepoOnlyDoc } from '../lib/remark-repo-links.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const websiteDir = path.resolve(here, '..');
const outDir = process.env.WEBSITE_OUT_DIR
  ? path.resolve(process.env.WEBSITE_OUT_DIR)
  : path.join(websiteDir, 'out');
const docsDir = path.resolve(websiteDir, '../docs');

const basePath = '/pascal-mcp-sdk';
const siteOrigin = 'https://frostney.github.io';
const siteUrl = `${siteOrigin}${basePath}`;

function served(sitePath) {
  if (sitePath !== basePath && !sitePath.startsWith(`${basePath}/`)) return undefined;
  const route = decodeURIComponent(sitePath.slice(basePath.length));
  const file = path.join(outDir, route.endsWith('/') || route === '' ? `${route}/index.html` : route);
  return fs.existsSync(file) && fs.statSync(file).isFile() ? file : undefined;
}

async function wireRoutes(context) {
  await context.route('**/*', async (route) => {
    const url = new URL(route.request().url());
    const file = url.origin === siteOrigin ? served(url.pathname) : undefined;
    await (file ? route.fulfill({ path: file }) : route.abort());
  });
}

function walkDocs(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    return entry.isDirectory() ? walkDocs(full) : [full];
  });
}

function readCsvRows(file) {
  const [columns, ...lines] = fs.readFileSync(file, 'utf8').trim().split(/\r?\n/).map(line => line.split(','));
  return lines.map(line => Object.fromEntries(columns.map((name, i) => [name, line[i]])));
}

function chartNumber(text) {
  return parseFloat(text.replaceAll(',', ''));
}

async function valuesOnChart(page) {
  return (await page.locator('[data-server] strong').allTextContents()).map(chartNumber);
}

function assertValue(displayed, expected) {
  const precision = expected >= 100 ? 1 : expected >= 10 ? 0.1 : expected >= 1 ? 0.01 : 0.001;
  assert.ok(Math.abs(displayed - expected) <= precision / 2 + 1e-9, `${displayed} vs ${expected}`);
}

function readJsonFences(relDocPath) {
  const txt = fs.readFileSync(path.join(docsDir, relDocPath), 'utf8');
  return [...txt.matchAll(/^```json\r?\n([\s\S]*?)^```/gm)].map((m) =>
    m[1].endsWith('\n') ? m[1].slice(0, -1) : m[1],
  );
}

function discoverDocsWithJsonFences() {
  const entries = [];
  for (const file of walkDocs(docsDir).sort()) {
    if (!file.endsWith('.md')) continue;
    const rel = path.relative(docsDir, file).split(path.sep).join('/');
    if (isRepoOnlyDoc(rel)) continue;
    const fences = readJsonFences(rel);
    if (fences.length > 0) {
      entries.push({
        rel,
        slug: rel.replace(/\.md$/, '').replace(/(^|\/)index$/, ''),
        fences,
      });
    }
  }
  return entries;
}

async function assertNoJsonTreeOverflow(page, label) {
  const pageOverflow = await page.evaluate(() => ({
    scroll: document.documentElement.scrollWidth,
    inner: window.innerWidth,
  }));
  assert.ok(
    pageOverflow.scroll <= pageOverflow.inner + 1,
    `${label}: document overflow ${JSON.stringify(pageOverflow)}`,
  );

  const violations = await page.evaluate(() => {
    const found = [];
    for (const [viewerIndex, viewer] of [...document.querySelectorAll('[data-json-viewer="ready"]')].entries()) {
      if (!viewer.checkVisibility()) continue;
      const toolbar = viewer.querySelector('.json-viewer-toolbar');
      if (toolbar && toolbar.checkVisibility() && toolbar.scrollWidth > toolbar.clientWidth + 2) {
        found.push({
          viewerIndex,
          where: 'toolbar',
          clientWidth: toolbar.clientWidth,
          scrollWidth: toolbar.scrollWidth,
        });
      }
      const tree = viewer.querySelector('.json-viewer-tree');
      if (!tree || !tree.checkVisibility()) continue;
      const treeRect = tree.getBoundingClientRect();
      if (tree.scrollWidth > tree.clientWidth + 2) {
        found.push({
          viewerIndex,
          where: 'tree',
          clientWidth: tree.clientWidth,
          scrollWidth: tree.scrollWidth,
        });
      }
      for (const el of tree.querySelectorAll('*')) {
        if (!el.checkVisibility()) continue;
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0) continue;
        if (el.clientWidth > 0 && el.scrollWidth > el.clientWidth + 2) {
          found.push({
            viewerIndex,
            where: `inner-scroll:${el.tagName}.${el.className?.toString().slice(0, 40)}`,
            clientWidth: el.clientWidth,
            scrollWidth: el.scrollWidth,
            text: el.textContent?.slice(0, 48),
          });
        } else if (rect.right > treeRect.right + 2) {
          found.push({
            viewerIndex,
            where: `inner-bounds:${el.tagName}.${el.className?.toString().slice(0, 40)}`,
            right: Math.round(rect.right),
            treeRight: Math.round(treeRect.right),
            text: el.textContent?.slice(0, 48),
          });
        }
      }
    }
    return found;
  });
  assert.deepEqual(violations, [], `${label}: JSON viewer overflow ${JSON.stringify(violations)}`);
}

async function assertAllTabsVisible(page, label) {
  const problems = await page.evaluate(() => {
    const issues = [];
    for (const list of document.querySelectorAll('[data-choice-tabs] [role="tablist"]')) {
      const listRect = list.getBoundingClientRect();
      if (list.scrollWidth > list.clientWidth + 2) {
        issues.push({
          where: 'tablist-scroll',
          group: list.closest('[data-choice-tabs]')?.getAttribute('data-choice-tabs'),
          clientWidth: list.clientWidth,
          scrollWidth: list.scrollWidth,
        });
      }
      for (const tab of list.querySelectorAll('[role="tab"]')) {
        const rect = tab.getBoundingClientRect();
        const text = tab.textContent?.trim();
        if (
          !tab.checkVisibility() ||
          rect.width <= 0 ||
          rect.height <= 0 ||
          rect.left < listRect.left - 1 ||
          rect.right > listRect.right + 1 ||
          rect.right > window.innerWidth + 1
        ) {
          issues.push({
            where: 'tab-clipped',
            text,
            rect: { left: Math.round(rect.left), right: Math.round(rect.right), width: Math.round(rect.width) },
            listRight: Math.round(listRect.right),
            innerWidth: window.innerWidth,
          });
        }
      }
    }
    return issues;
  });
  assert.deepEqual(problems, [], `${label}: tabs visibility issues ${JSON.stringify(problems)}`);
}

describe('json-tree parser', () => {
  test('parses every fenced JSON example across published docs without loss', () => {
    const docsWithJson = discoverDocsWithJsonFences();
    assert.ok(docsWithJson.length > 0, 'expected docs with JSON fences');
    let total = 0;
    for (const { rel, fences } of docsWithJson) {
      for (const raw of fences) {
        const parsed = parseJsonDocument(raw);
        assert.equal(parsed.ok, true, `${rel} failed to parse`);
        total += 1;
      }
    }
    assert.ok(total > 0);
  });

  test('parses progress-and-logging line-delimited messages cleanly', () => {
    const [raw] = readJsonFences('guides/progress-and-logging.md');
    const parsed = parseJsonDocument(raw);
    assert.equal(parsed.ok, true);
    assert.equal(parsed.mode, 'stream');
    assert.ok(parsed.messages.length >= 2);
    assert.equal(describeJsonMessage(parsed.messages[0], 0), '#1 · notifications/message');
    assert.equal(describeJsonMessage(parsed.messages[1], 1), '#2 · notifications/progress');
    assert.equal(
      describeJsonMessage(parsed.messages.at(-1), parsed.messages.length - 1),
      `#${parsed.messages.length} · response (id 5)`,
    );
  });

  test('preserves exact numbers, duplicate keys, Unicode, and long tokens without alteration', () => {
    const longToken = 'x'.repeat(240);
    const input = `{"big":9007199254740993,"negZero":-0,"dec":1.00,"sci":1e+25,"dup":1,"dup":2,"uni":"Grüße 🚀 … \\"quoted\\"\\nline2","tok":"${longToken}"}`;
    const parsed = parseJsonDocument(input);
    assert.equal(parsed.ok, true);
    assert.equal(parsed.mode, 'single');
    assert.equal(parsed.value.type, 'object');
    const entries = parsed.value.entries;
    assert.equal(entries[0].value.raw, '9007199254740993');
    assert.equal(entries[1].value.raw, '-0');
    assert.equal(entries[2].value.raw, '1.00');
    assert.equal(entries[3].value.raw, '1e+25');
    assert.equal(entries.filter((e) => e.key === 'dup').length, 2);
    assert.equal(entries[6].value.value, 'Grüße 🚀 … "quoted"\nline2');
    assert.equal(entries[7].value.value, longToken);
    assert.ok(collectJsonPaths(parsed).all.includes('root'));
  });

  test('rejects malformed, nonstandard ellipsis, and overly deep inputs for raw fallback', () => {
    const deep = '['.repeat(70) + ']'.repeat(70);
    const invalidInputs = [
      '',
      '   \n  ',
      '{unquoted: 1}',
      '{"trailing": 1,}',
      '{"leadingZero": 01}',
      '{"badNum": NaN}',
      '{"badNum": Infinity}',
      '{"a": 1} trailing',
      '[1, 2,]',
      '{"unterminated": "abc',
      '{"ctrl": "a\nb"}',
      '/* comment */ {"a": 1}',
      '{"id":5,"result":{"isError":false, ...}}',
      '{"a": ...}',
      '{..., "a": 1}',
      '{"ok": 1}\n{not valid}',
      deep,
    ];
    for (const sample of invalidInputs) {
      assert.equal(parseJsonDocument(sample).ok, false, `must reject: ${sample.slice(0, 40)}`);
    }
  });
});

describe('rehype build plugins', () => {
  test('rehypeJsonCapture + rehypeJsonWrap enhance valid JSON and leave malformed or non-JSON fences untouched', () => {
    const makePre = (lang, text) => ({
      type: 'element',
      tagName: 'pre',
      properties: {},
      children: [
        {
          type: 'element',
          tagName: 'code',
          properties: { className: [`language-${lang}`] },
          children: [{ type: 'text', value: `${text}\n` }],
        },
      ],
    });

    const tree = {
      type: 'root',
      children: [
        makePre('json', '{"a": 1}'),
        makePre('json', '{broken: json'),
        makePre('pascal', 'program hi; begin end.'),
      ],
    };

    rehypeJsonCapture()(tree);
    assert.equal(tree.children[0].tagName, 'div');
    assert.equal(tree.children[0].properties.dataJsonViewerRaw, '{"a": 1}');
    assert.equal(tree.children[1].tagName, 'pre', 'malformed JSON must stay a plain <pre>');
    assert.equal(tree.children[2].tagName, 'pre', 'Pascal block must stay untouched');

    // Simulate rehypeCode replacing the inner <pre> with a hast root fragment.
    const innerPre = tree.children[0].children[0];
    tree.children[0].children = [{ type: 'root', children: [innerPre] }];

    rehypeJsonWrap()(tree);
    assert.equal(tree.children[0].type, 'mdxJsxFlowElement');
    assert.equal(tree.children[0].name, 'JsonViewer');
    assert.equal(tree.children[0].attributes[0].value, '{"a": 1}');
    assert.equal(tree.children[0].children[0].properties.dataJsonRawPre, 'true');
    assert.equal(tree.children[1].tagName, 'pre');
    assert.equal(tree.children[2].tagName, 'pre');
  });

  test('rehypeGuideTabs throws if a required section or choice heading is missing', () => {
    const badTree = {
      type: 'root',
      children: [
        { type: 'element', tagName: 'h2', properties: { id: 'get-the-library' }, children: [] },
        { type: 'element', tagName: 'h3', properties: { id: 'wrong-heading' }, children: [] },
      ],
    };
    assert.throws(
      () => rehypeGuideTabs()(badTree, { path: '/repo/docs/guides/quick-start.md' }),
      /expected H3 headings/,
    );
  });
});

describe('exported site interactive UI (Playwright)', () => {
  let browser;

  before(async () => {
    assert.ok(fs.existsSync(path.join(outDir, 'index.html')), 'run `npm run build` before `npm test`');
    browser = await chromium.launch();
  });

  after(async () => {
    await browser?.close();
  });

  test('Benchmarks link to measured runs and preserve the selected comparison', async () => {
    const context = await browser.newContext();
    await wireRoutes(context);
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    try {
      await page.goto(siteUrl + '/', { waitUntil: 'networkidle' });
      const link = page.locator('section').filter({has: page.locator('h1')}).getByRole('link', { name: 'Benchmarks', exact: true });
      assert.equal(await link.getAttribute('href'), basePath + '/benchmarks/');
      await link.click();
      await page.getByRole('heading', { name: 'Time to first result' }).waitFor();
      const download = await page.getByRole('link', { name: /Standard runs/ }).getAttribute('href');
      const file = served(download);
      const rows = readCsvRows(file);
      assert.equal(rows.length, 2 * (24 + 12 + 6 * (6 + 2 * 8)) * 6);
      // Each build must complete the workload sizes described in the methods.
      const warm = { greet: 1000, search: 1000, events: 250, png: 150, large: 60, sequence: 50 };
      const ramp = { greet: 5000, search: 3000, events: 1000, png: 500 };
      for (const {platform, build, mode, task, load, run, ok, failed} of rows) {
        const expected = { cold: 1, warm: warm[task], ramp: ramp[task], rate: Number(load) * 5 };
        assert.equal(Number(ok) + Number(failed), expected[mode], [platform, build, mode, task, run].join('/'));
      }
      assert.equal(await page.getByRole('main').count(), 1);
      const status = page.locator('main [aria-live="polite"]');
      const workload = page.getByRole('combobox', { name: 'Workload', exact: true });
      const connections = page.getByRole('combobox', { name: 'Connections', exact: true });
      const metricChoice = page.getByRole('combobox', { name: 'Metric', exact: true });
      const measure = name => page.getByRole('button', {name, exact: true}).click();
      for (const [os, platform] of [['macOS', 'macos'], ['Linux', 'linux']]) {
        await measure(os);
        const values = rows.filter(row =>
          row.platform === platform && row.build === 'pascal324' && row.mode === 'cold' && row.task === 'greet'
        ).map(row => Number(row.first_ms)).sort((a,b) => a - b);
        assert.equal(values.length, 24);
        const cell = page.locator('[data-server="pascal324"] strong');
        const median = (values[11] + values[12]) / 2;
        const displayed = chartNumber(await cell.innerText());
        assertValue(displayed, median);
      }

      await measure('Tool calls');
      await workload.selectOption('large');
      const times = rows.filter(r => r.platform === 'linux' && r.build === 'pascal324' &&
        r.mode === 'warm' && r.task === 'large').map(r => Number(r.p50_ms)).sort((a, b) => a - b);
      assert.equal(times.length, 6);
      const result = page.locator('[data-server="pascal324"]');
      assertValue(parseFloat(await result.locator('strong').innerText()), (times[2] + times[3]) / 2);
      const range = (await result.locator(':scope > span:last-child').textContent()).match(/[\d.]+/g).map(Number);
      assert.equal(range.length, 2);
      assertValue(range[0], times[0]);
      assertValue(range[1], times[5]);
      const durations = await valuesOnChart(page);
      assert.equal(durations.length, 6);
      assert.deepEqual(durations, [...durations].sort((a, b) => a - b));
      await measure('Memory');
      assert.equal(await page.locator('[data-server]').count(), 6);
      await measure('HTTP load');
      const rates = await valuesOnChart(page);
      assert.equal(rates.length, 6);
      assert.deepEqual(rates, [...rates].sort((a, b) => b - a));
      const rps = rows.filter(r => r.platform === 'linux' && r.build === 'pascal324' &&
        r.mode === 'ramp' && r.task === 'greet' && r.load === '32' && r.policy === 'default')
        .map(r => Number(r.ok) / Number(r.seconds)).sort((a, b) => a - b);
      assert.equal(rps.length, 6);
      assertValue(chartNumber(await result.locator('strong').innerText()), (rps[2] + rps[3]) / 2);
      await measure('HTTP latency');
      assert.equal(await page.locator('[data-server]').count(), 6);
      await workload.selectOption('greet/1000');
      await connections.selectOption('fresh');
      await metricChoice.selectOption('p95');
      assert.equal(await status.textContent(),
        'Linux · HTTP latency · 1,000 greetings/s · 95th percentile · Always open new');
      await page.reload({ waitUntil: 'networkidle' });
      assert.equal(await workload.inputValue(), 'greet/1000');
      assert.equal(await connections.inputValue(), 'fresh');
      assert.equal(await page.getByRole('button', {name: 'Linux', exact: true}).getAttribute('aria-pressed'), 'true');
      assert.equal(await metricChoice.inputValue(), 'p95');
      assert.deepEqual(await page.locator('main tbody tr td:last-child').allTextContents(), Array(6).fill('0%'));
      for (const width of [769, 768, 767, 320]) {
        await page.setViewportSize({ width, height: 720 });
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
        const row = await page.locator('li[data-server]').first().ariaSnapshot();
        assert.equal(row.match(/Median/g)?.length, 1);
        assert.equal(row.match(/Range/g)?.length, 1);
      }
      for (const [mode, task, metric, title] of [
        ['Tool calls', 'sequence', 'p95', '95th percentile response time'],
        ['HTTP load', 'greet/32', 'rps', 'Successful calls per second'],
        ['Memory', 'startup', 'rss', 'Memory after first greeting'],
        ['Memory', 'large', 'peak', 'Peak resident memory'],
      ]) {
        await measure(mode);
        await workload.selectOption(task);
        await metricChoice.selectOption(metric);
        assert.ok(await page.getByRole('heading', { name: title }).isVisible());
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
      }
      await measure('Tool calls');
      assert.equal(await workload.inputValue(), 'large');
      await measure('Memory');
      assert.equal(await workload.inputValue(), 'large');
      assert.ok(!new URL(page.url()).searchParams.has('connections'));
      await measure('HTTP load');
      assert.equal(await connections.inputValue(), 'default');
      await page.goto(siteUrl + '/benchmarks/?os=bad&view=bogus&task=zzz&metric=rps&connections=fresh',
        { waitUntil: 'networkidle' });
      assert.equal(await status.textContent(), 'macOS · Startup · One tool');
      await measure('HTTP latency');
      assert.equal(await connections.inputValue(), 'default');
      assert.deepEqual(errors, []);
    } finally {
      await context.close();
    }
  });

  test('Streaming charts use the selected workload, concurrency and CSV, including after reload', async () => {
    const context = await browser.newContext({ viewport: { width: 375, height: 812 } });
    await wireRoutes(context);
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    try {
      await page.goto(siteUrl + '/benchmarks/?view=rate&connections=fresh&os=linux', { waitUntil: 'networkidle' });
      const download = page.getByRole('link', { name: /Streaming runs/ });
      const file = served(await download.getAttribute('href'));
      const csv = readCsvRows(file);
      assert.equal(csv.length, 2 * 6 * 8 * 6);
      const workload = page.getByRole('combobox', { name: 'Workload', exact: true });
      const metric = page.getByRole('combobox', { name: 'Metric', exact: true });
      await page.getByRole('button', { name: 'Streaming', exact: true }).click();
      assert.equal(await workload.inputValue(), 'first');
      assert.ok(!new URL(page.url()).searchParams.has('connections'));
      const cell = page.locator('[data-server="pascal324"] strong');
      const rows = (scenario, clients = '1') => csv.filter(r =>
        r.platform === 'linux' && r.build === 'pascal324' && r.scenario === scenario && r.clients === clients);
      const status = page.locator('main [aria-live="polite"]');
      const noOverflow = async () => assert.ok(await page.evaluate(() =>
        document.documentElement.scrollWidth <= window.innerWidth), 'Phone layout fits the screen');
      const tableCells = async () => (await page.locator('main tbody tr')
        .filter({ hasText: '3.2.4' }).locator('td').allTextContents()).map(s => Number(s.replaceAll(',', '')));
      const median = values => {
        assert.equal(values.length, 6);
        values.sort((a, b) => a - b);
        return (values[2] + values[3]) / 2;
      };
      const compare = async values => {
        assertValue(chartNumber(await cell.innerText()), median(values));
      };
      await compare(rows('paced').map(r => Number(r.first_p50_ms)));
      await page.getByRole('button', { name: 'macOS', exact: true }).click();
      const mac = csv.filter(r => r.platform === 'macos' && r.build === 'go' && r.scenario === 'paced')
        .map(r => Number(r.first_p50_ms));
      const result = page.locator('[data-server="go"]');
      assertValue(chartNumber(await result.locator('strong').innerText()), median(mac));
      const range = (await result.locator(':scope > span:last-child').textContent()).match(/[\d.]+/g).map(Number);
      assert.equal(range.length, 2);
      assertValue(range[0], Math.min(...mac));
      assertValue(range[1], Math.max(...mac));
      await page.getByRole('button', { name: 'Linux', exact: true }).click();
      await workload.selectOption('gap');
      await metric.selectOption('p99');
      await compare(rows('paced').map(r => Number(r.gap_p99_ms)));
      assert.ok(await page.getByText(/Pause · 20 ms/).isVisible());
      assert.deepEqual(await tableCells(), ['bunched', 'late'].map(key =>
        rows('paced').reduce((n, row) => n + Number(row[key]), 0)));
      await workload.selectOption('burst');
      assert.equal(await metric.inputValue(), 'eps');
      // Native selects can truncate their text without reporting scroll overflow.
      assert.ok(await metric.evaluate(select => {
        const width = select.offsetWidth;
        select.style.width = 'max-content';
        const natural = select.offsetWidth;
        select.style.removeProperty('width');
        return width >= natural;
      }), 'Events per second fits at phone width');
      const note = page.locator('main table + p');
      assert.match(await note.innerText(), /Throughput/);
      await page.setViewportSize({ width: 320, height: 640 });
      await noOverflow();
      const rates = await valuesOnChart(page);
      assert.equal(rates.length, 6);
      assert.deepEqual(rates, [...rates].sort((a, b) => b - a));
      const burst = clients => rows('burst', clients).map(r => r.events / r.seconds);
      await compare(burst('32'));
      const speeds = await tableCells();
      for (const [i, n] of ['1', '8', '32'].entries()) assertValue(speeds[i], median(burst(n)));
      await page.getByRole('combobox', { name: 'Clients', exact: true }).selectOption('8');
      assert.match(await status.textContent(), /Clients · 8/);
      await metric.selectOption('p95');
      assert.match(await note.innerText(), /Stream duration/);
      await metric.selectOption('peak');
      assert.match(await note.innerText(), /Peak memory/);
      await compare(rows('burst', '8').map(r => r.peak_kib / 1024));
      await workload.selectOption('mixed');
      await page.getByRole('combobox', { name: 'Open streams', exact: true }).selectOption('0');
      await page.reload({ waitUntil: 'networkidle' });
      assert.equal(await page.getByRole('combobox', { name: 'Open streams', exact: true }).inputValue(), '0');
      await noOverflow();
      assert.match(await status.textContent(), /Open streams · 0/);
      const latencies = await tableCells();
      const greeting = clients => rows('mixed', clients).map(r => Number(r.p99_ms));
      await compare(greeting('0'));
      for (const [i, n] of ['0', '8', '32'].entries()) assertValue(latencies[i], median(greeting(n)));
      await workload.selectOption('cancel');
      await noOverflow();
      assert.ok(!new URL(page.url()).searchParams.has('clients'));
      await compare(rows('cancel').map(r => Number(r.p50_ms)));
      assert.deepEqual((await page.locator('main thead th').allTextContents()).slice(-3),
        ['Cancelled', 'Interrupted', 'Completed']);
      for (const tr of await page.locator('main tbody tr').all()) {
        const values = await tr.locator('td').allTextContents();
        assert.equal(values.map(Number).reduce((a, b) => a + b), 144);
      }
      await page.goto(siteUrl + '/benchmarks/?view=stream&task=gap&metric=eps&clients=32', { waitUntil: 'networkidle' });
      assert.equal(await metric.inputValue(), 'p50');
      assert.equal(await page.getByRole('combobox').count(), 2);
      assert.deepEqual(errors, []);
    } finally {
      await context.close();
    }
  });

  test('Benchmark links catch up to the last choice when the browser limits history updates', async () => {
    const context = await browser.newContext();
    await wireRoutes(context);
    try {
      const page = await context.newPage();
      const errors = [];
      page.on('pageerror', error => errors.push(error.message));
      await page.goto(siteUrl + '/benchmarks/', { waitUntil: 'networkidle' });
      await page.evaluate(() => {
        const replace = window.history.replaceState.bind(window.history);
        let limited = true;
        window.history.replaceState = (...args) => {
          if (limited) throw new DOMException('Too many changes', 'SecurityError');
          replace(...args);
        };
        window.allowUpdates = () => { limited = false; };
      });

      await page.getByRole('button', { name: 'Linux', exact: true }).click();
      await page.getByRole('button', { name: 'Tool calls' }).click();
      await page.getByLabel('Workload').selectOption('large');
      assert.equal(await page.locator('[data-server]').count(), 6);
      await page.evaluate(() => window.allowUpdates());
      assert.deepEqual(errors, []);
      await page.waitForURL(url => url.searchParams.get('task') === 'large', { timeout: 5000 });
      await page.reload({ waitUntil: 'networkidle' });
      assert.equal(await page.getByRole('button', { name: 'Linux', exact: true }).getAttribute('aria-pressed'), 'true');
      assert.equal(await page.getByLabel('Workload').inputValue(), 'large');
    } finally {
      await context.close();
    }
  });

  for (const javaScriptEnabled of [false, true]) {
    test('Benchmark startup chart and download work with ' + (javaScriptEnabled ? 'failed scripts' : 'JavaScript off'), async () => {
      const context = await browser.newContext({ javaScriptEnabled, viewport: { width: 390, height: 844 } });
      await wireRoutes(context);
      try {
        const page = await context.newPage();
        if (javaScriptEnabled) await page.route('**/*.js', route => route.abort());
        await page.goto(siteUrl + '/benchmarks/?os=linux&view=warm&task=large');
        assert.ok(fs.statSync(path.resolve(websiteDir, '../tools/benchmarks/README.md')).isFile());
        const runner = page.getByRole('link', { name: 'Run the benchmarks', exact: true });
        assert.ok(await runner.isVisible());
        assert.equal(
          await runner.getAttribute('href'),
          'https://github.com/frostney/pascal-mcp-sdk/tree/main/tools/benchmarks',
        );
        assert.equal(await page.locator('[data-server]:visible').count(), 6);
        assert.equal(await page.getByRole('button', { name: 'Linux', exact: true }).count(), 0);
        assert.ok(await page.getByRole('link', { name: /Standard runs/ }).isVisible());
        assert.ok(await page.getByRole('link', { name: /Streaming runs/ }).isVisible());
        assert.ok(await page.getByText(/startup on macOS/i).isVisible());
      } finally {
        await context.close();
      }
    });
  }

  test('Copy Markdown and Open use the deployed project path exactly once', async () => {
    const context = await browser.newContext();
    await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: siteOrigin });
    await wireRoutes(context);
    const page = await context.newPage();
    try {
      for (const slug of ['guides/quick-start', 'guides/deployment', 'internals/architecture']) {
        const url = `${siteUrl}/docs/${slug}/`;
        const markdown = `${siteUrl}/llms.mdx/docs/${slug}/content.md`;
        const expected = fs.readFileSync(served(new URL(markdown).pathname), 'utf8');
        await page.goto(url, { waitUntil: 'networkidle' });
        const request = page.waitForRequest((req) => req.url().endsWith('/content.md'));
        await page.getByRole('button', { name: 'Copy Markdown' }).click();
        assert.equal((await request).url(), markdown);
        await page.waitForFunction(
          async (text) => (await navigator.clipboard.readText()) === text, expected,
          { timeout: 5000 },
        );

        await page.getByRole('button', { name: 'Open', exact: true }).click();
        const view = page.getByRole('link', { name: 'View as Markdown' });
        assert.equal(await view.evaluate((a) => a.href), markdown);
        for (const client of ['ChatGPT', 'Claude', 'Cursor', 'Scira AI']) {
          const link = page.getByRole('link', { name: `Open in ${client}` });
          const target = new URL(await link.getAttribute('href'));
          assert.ok([...target.searchParams.values()].some((q) => q.includes(url)), client);
        }
        assert.doesNotMatch(expected, /\*&#x2A;|&#x2A;\*/i);
      }
    } finally {
      await context.close();
    }
  });

  test('Back, Forward and reload restore all Quick Start choices', async () => {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    await wireRoutes(context);
    const page = await context.newPage();
    try {
      await page.goto(`${siteUrl}/docs/guides/quick-start/`, { waitUntil: 'networkidle' });
      const select = (value) => page.locator(`[data-choice-trigger="${value}"]`).first().click();
      const follow = (id) => page.locator(`#nd-toc a[href="#${id}"]`).click();
      const expectChoices = async (hash, tool, client) => {
        assert.equal(new URL(page.url()).hash, hash);
        const active = page.locator('[data-choice-tabs] [role="tab"][aria-selected="true"]');
        assert.deepEqual(await active.evaluateAll((tabs) =>
          tabs.map((tab) => tab.dataset.choiceTrigger)), [tool, 'records', tool, client], hash);
      };
      await select('plain-fpc');
      await select('records');
      await select('t3-code');
      await expectChoices('#t3-code', 'plain-fpc', 't3-code');
      await follow('build-with-lwpt');
      await expectChoices('#build-with-lwpt', 'lwpt', 't3-code');
      await select('codex');
      await page.goBack();
      await expectChoices('#t3-code', 'plain-fpc', 't3-code');
      await page.reload({ waitUntil: 'networkidle' });
      await expectChoices('#t3-code', 'plain-fpc', 't3-code');
      await page.goForward();
      await expectChoices('#codex', 'lwpt', 'codex');
      await follow('install-with-plain-fpc');
      await expectChoices('#install-with-plain-fpc', 'plain-fpc', 'codex');
      await page.reload({ waitUntil: 'networkidle' });
      await expectChoices('#install-with-plain-fpc', 'plain-fpc', 'codex');
      // Traversing new fragment entries must stay in the same document.
      await page.evaluate(() => { window.sameDocument = true; });
      await follow('antigravity');
      await follow('grok-bot');
      await page.goBack();
      await expectChoices('#antigravity', 'plain-fpc', 'antigravity');
      await page.goBack();
      await expectChoices('#install-with-plain-fpc', 'plain-fpc', 'codex');
      await page.goForward();
      await expectChoices('#antigravity', 'plain-fpc', 'antigravity');
      assert.equal(await page.evaluate(() => window.sameDocument), true);
      await page.keyboard.press('ControlOrMeta+k');
      await page.locator('[role="dialog"] input').fill('Grok Bot');
      await page.locator('[role="dialog"] button, [role="dialog"] a')
        .filter({ hasText: /Grok Bot/i }).first().click();
      await page.waitForURL(/#grok-bot$/);
      await expectChoices('#grok-bot', 'plain-fpc', 'grok-bot');
      await page.reload({ waitUntil: 'networkidle' });
      await expectChoices('#grok-bot', 'plain-fpc', 'grok-bot');
    } finally {
      await context.close();
    }
  });

  test('Scrolling through a record example keeps its heading in the table of contents', async () => {
    const context = await browser.newContext({
      viewport: { width: 1000, height: 547 },
      reducedMotion: 'reduce',
    });
    try {
      await wireRoutes(context);
      const page = await context.newPage();
      await page.goto(`${siteUrl}/docs/guides/schemas/`, { waitUntil: 'networkidle' });
      await page.getByRole('tab', { name: 'Annotated records', exact: true }).click();
      const heading = page.locator('#search-with-records');
      const selected = page.locator('a[data-active="true"][href="#search-with-records"]').first();
      await heading.evaluate((h) => window.scrollBy(0, h.getBoundingClientRect().top - 110));
      await selected.waitFor({ state: 'attached', timeout: 5000 });
      // The heading moves above the viewport. Wait for a real intersection
      // transition before checking the fallback title in the mobile bar.
      await heading.evaluate((h) => new Promise((resolve) => {
        const observer = new IntersectionObserver(([entry]) => {
          if (entry.isIntersecting) return;
          observer.disconnect();
          requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
        });
        observer.observe(h);
        window.scrollBy(0, h.getBoundingClientRect().bottom + 10);
      }));
      assert.equal(await selected.count(), 1);
      assert.ok(await page.getByRole('button', { name: /Search with records/ }).isVisible());
      assert.equal(await page.getByRole('heading', { name: /Search with the builder/ }).count(), 0);
    } finally {
      await context.close();
    }
  });

  test('Record examples open by URL and preserve the build and client choices', async () => {
    for (const javaScriptEnabled of [true, false]) {
      const context = await browser.newContext({ javaScriptEnabled, viewport: { width: 360, height: 800 } });
      try {
        await wireRoutes(context);
        const page = await context.newPage();
        await page.goto(`${siteUrl}/docs/guides/quick-start/#annotated-records`, { waitUntil: 'networkidle' });
        const record = page.locator('[data-choice-tabs="server-style"] [data-choice-value="records"]');
        assert.ok(await record.isVisible());
        assert.match(await record.innerText(), /RegisterText<TGreetArgs>/);
        if (javaScriptEnabled) {
          await page.getByRole('tab', { name: 'Plain FPC', exact: true }).first().click();
          await page.getByRole('tab', { name: 'T3 Code', exact: true }).click();
          assert.ok(await record.isVisible());
          await page.getByRole('tab', { name: 'Schema builder', exact: true }).click();
          assert.ok(page.url().endsWith('#schema-builder'));
          assert.equal(await page.locator('[data-choice-trigger="plain-fpc"][aria-selected="true"]').count(), 2);
          assert.ok(await page.locator('[data-choice-trigger="t3-code"][aria-selected="true"]').isVisible());
        }
        await page.goto(`${siteUrl}/docs/guides/schemas/#search-with-records`, { waitUntil: 'networkidle' });
        const group = page.locator('[data-choice-tabs="schema-style"]');
        assert.ok(await group.locator('[data-choice-value="records"]').isVisible());
        if (javaScriptEnabled) {
          await group.getByRole('tab', { name: 'TMCPArgs' }).click();
          assert.match(await group.innerText(), /class\(TMCPArgs\)/);
          await page.reload({ waitUntil: 'networkidle' });
          assert.ok(await group.locator('[data-choice-value="class"]').isVisible());
        } else {
          assert.equal(await group.locator('.choice-tabs-panel:visible').count(), 3);
        }
      } finally {
        await context.close();
      }
    }
  });

  test('Quick Start tabs: sync, independence, URL hash updates, reload from prior hash, back/forward, TOC, search, keyboard, copy, zoom, themes', async () => {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: siteOrigin });
    await wireRoutes(context);
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', (err) => errors.push(`pageerror: ${err.message}`));
    page.on('console', (msg) => {
      if (msg.type() === 'error') errors.push(`console.error: ${msg.text()}`);
    });

    await page.goto(`${siteUrl}/docs/guides/quick-start/`, { waitUntil: 'networkidle' });

    const installTabs = page.locator('[data-choice-tabs="build-tool"]').nth(0);
    const buildTabs = page.locator('[data-choice-tabs="build-tool"]').nth(1);
    const clientTabs = page.locator('[data-choice-tabs="client"]');

    // Visible labels + distinct icons on every tab, and zero clipped tabs.
    const triggerInfo = await page.locator('[data-choice-tabs] [role="tab"]').evaluateAll((els) =>
      els.map((el) => ({
        group: el.closest('[data-choice-tabs]')?.getAttribute('data-choice-tabs'),
        label: el.textContent?.trim(),
        svgMarkup: el.querySelector('svg[aria-hidden="true"]')?.outerHTML ?? '',
      })),
    );
    assert.ok(triggerInfo.length > 0);
    for (const t of triggerInfo) {
      assert.ok(t.label && t.label.length > 0, 'tab must have a visible label');
      assert.ok(t.svgMarkup.includes('<svg'), `tab "${t.label}" must have an icon`);
    }
    const clientTriggers = triggerInfo.filter((t) => t.group === 'client');
    const clientSvgs = new Set(clientTriggers.map((t) => t.svgMarkup));
    assert.equal(clientSvgs.size, clientTriggers.length, 'all client tabs must have distinct icons');
    await assertAllTabsVisible(page, 'quick-start 1280 light');

    // Sync Install <-> Build while Register stays independent.
    assert.equal(await installTabs.locator('[data-choice-trigger="lwpt"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="lwpt"]').getAttribute('data-state'), 'active');
    assert.equal(await clientTabs.locator('[data-choice-trigger="claude-code"]').getAttribute('data-state'), 'active');

    await installTabs.locator('[data-choice-trigger="plain-fpc"]').click();
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await clientTabs.locator('[data-choice-trigger="claude-code"]').getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#install-with-plain-fpc');

    await clientTabs.locator('[data-choice-trigger="antigravity"]').click();
    assert.equal(await clientTabs.locator('[data-choice-trigger="antigravity"]').getAttribute('data-state'), 'active');
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#antigravity');

    // Reload keeps page-local history.state choice and writes nothing to Web Storage.
    const storageCounts = await page.evaluate(() => ({
      local: Object.keys(localStorage).filter((k) => k.includes('build') || k.includes('client') || k.includes('choice')).length,
      session: Object.keys(sessionStorage).length,
    }));
    assert.deepEqual(storageCounts, { local: 0, session: 0 });

    await page.reload({ waitUntil: 'networkidle' });
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await clientTabs.locator('[data-choice-trigger="antigravity"]').getAttribute('data-state'), 'active');

    // Open a direct plain-FPC link -> link wins and switches BOTH Install & Build.
    await buildTabs.locator('[data-choice-trigger="lwpt"]').click();
    assert.equal(new URL(page.url()).hash, '#build-with-lwpt');
    await page.goto(`${siteUrl}/docs/guides/quick-start/#build-with-plain-fpc`, { waitUntil: 'networkidle' });
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await page.locator('#build-with-plain-fpc').isVisible(), true);

    // Reload from a deep-linked hash keeps plain-fpc, THEN switching tabs updates the URL hash
    // so reloading afterward keeps the newly chosen tab instead of reverting to the prior hash.
    await page.reload({ waitUntil: 'networkidle' });
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');

    await buildTabs.locator('[data-choice-trigger="lwpt"]').click();
    assert.equal(new URL(page.url()).hash, '#build-with-lwpt');
    await page.reload({ waitUntil: 'networkidle' });
    assert.equal(await installTabs.locator('[data-choice-trigger="lwpt"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="lwpt"]').getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#build-with-lwpt');

    // TOC click into inactive panel + back/forward across TOC hash jumps.
    await page.locator('#nd-toc a[href="#build-with-plain-fpc"]').click();
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');

    await page.locator('#nd-toc a[href="#t3-code"]').click();
    assert.equal(await clientTabs.locator('[data-choice-trigger="t3-code"]').getAttribute('data-state'), 'active');
    assert.equal(await page.locator('#t3-code').isVisible(), true);
    await page.goBack();
    assert.equal(new URL(page.url()).hash, '#build-with-plain-fpc');
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    await page.goForward();
    assert.equal(new URL(page.url()).hash, '#t3-code');
    assert.equal(await clientTabs.locator('[data-choice-trigger="t3-code"]').getAttribute('data-state'), 'active');

    // Search dialog jump into an inactive synced panel from Quick Start itself.
    await installTabs.locator('[data-choice-trigger="lwpt"]').click();
    await page.keyboard.press('ControlOrMeta+k');
    await page.locator('[role="dialog"] input').fill('Build with plain FPC');
    const searchMatch = page
      .locator('[role="dialog"] button, [role="dialog"] a')
      .filter({ hasText: /Build with plain FPC/i })
      .first();
    await searchMatch.waitFor({ state: 'visible', timeout: 5000 });
    await searchMatch.click();
    await page.waitForTimeout(150);
    assert.equal(await installTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');
    assert.equal(await buildTabs.locator('[data-choice-trigger="plain-fpc"]').getAttribute('data-state'), 'active');

    // Navigating away and returning via sidebar link starts clean (synchronization stays page-local).
    await page.locator(`#nd-sidebar a[href="${basePath}/docs/guides/tools/"]`).click();
    await page.locator('article#nd-page h1', { hasText: 'Tools' }).waitFor({ state: 'visible' });
    await page.locator(`#nd-sidebar a[href="${basePath}/docs/guides/quick-start/"]`).click();
    await page.locator('article#nd-page h1', { hasText: 'Quick Start' }).waitFor({ state: 'visible' });
    assert.equal(await installTabs.locator('[data-choice-trigger="lwpt"]').getAttribute('data-state'), 'active');
    assert.equal(await clientTabs.locator('[data-choice-trigger="claude-code"]').getAttribute('data-state'), 'active');

    // Cross-page search dialog jump from Tools into an inactive Quick Start panel (#t3-code).
    await page.locator(`#nd-sidebar a[href="${basePath}/docs/guides/tools/"]`).click();
    await page.locator('article#nd-page h1', { hasText: 'Tools' }).waitFor({ state: 'visible' });
    await page.keyboard.press('ControlOrMeta+k');
    await page.locator('[role="dialog"] input').fill('T3 Code');
    const crossPageMatch = page
      .locator('[role="dialog"] button, [role="dialog"] a')
      .filter({ hasText: /T3 Code/i })
      .first();
    await crossPageMatch.waitFor({ state: 'visible', timeout: 5000 });
    await crossPageMatch.click();
    await page.locator('article#nd-page h1', { hasText: 'Quick Start' }).waitFor({ state: 'visible' });
    await page.waitForTimeout(150);
    assert.equal(await clientTabs.locator('[data-choice-trigger="t3-code"]').getAttribute('data-state'), 'active');
    assert.equal(await page.locator('#t3-code').isVisible(), true);

    // Keyboard roving focus & activation in Register tabs updates URL hash too.
    const claudeTrigger = clientTabs.locator('[data-choice-trigger="claude-code"]');
    await claudeTrigger.focus();
    await page.keyboard.press('ArrowRight');
    assert.equal(await clientTabs.locator('[data-choice-trigger="codex"]').getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#codex');
    await page.keyboard.press('End');
    assert.equal(await clientTabs.locator('[data-choice-trigger="t3-code"]').getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#t3-code');
    await page.keyboard.press('Home');
    assert.equal(await claudeTrigger.getAttribute('data-state'), 'active');
    assert.equal(new URL(page.url()).hash, '#claude-code');

    // Copy command & copy direct panel anchor link.
    await installTabs.locator('[data-choice-trigger="plain-fpc"]').click();
    const expectedCmd = (
      await page.locator('[data-choice-anchor="install-with-plain-fpc"] pre code').first().innerText()
    ).trim();
    await page.locator('[data-choice-anchor="install-with-plain-fpc"] button[aria-label="Copy Text"]').click();
    const copiedCmd = await page.evaluate(() => navigator.clipboard.readText());
    assert.equal(copiedCmd.trim(), expectedCmd);
    await page.locator('#install-with-plain-fpc button[aria-label="Copy Anchor Link"]').click();
    const copiedAnchor = await page.evaluate(() => navigator.clipboard.readText());
    assert.ok(copiedAnchor.endsWith('#install-with-plain-fpc'), `unexpected anchor URL: ${copiedAnchor}`);

    // Real theme toggle (dark mode) & true 200% browser zoom (640 CSS px at 2x DPR).
    await page.locator('button[aria-label="Toggle Theme"]').click();
    await page.waitForTimeout(200);
    assert.equal(await page.evaluate(() => document.documentElement.classList.contains('dark')), true);
    await page.setViewportSize({ width: 640, height: 450 });
    const zoomOverflow = await page.evaluate(() => ({
      scroll: document.documentElement.scrollWidth,
      inner: window.innerWidth,
    }));
    assert.ok(zoomOverflow.scroll <= zoomOverflow.inner + 2, `zoom overflow: ${JSON.stringify(zoomOverflow)}`);
    await assertAllTabsVisible(page, 'quick-start 640 dark (200% zoom of 1280)');

    assert.deepEqual(errors, [], `unexpected runtime errors: ${errors.join('; ')}`);
    await context.close();
  });

  test('Interactive JSON viewer: default tree, expand/collapse, independence, stable toolbar, Raw JSON toggle, exact copy, JSONL, Unicode', async () => {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: siteOrigin });
    await wireRoutes(context);
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', (err) => errors.push(`pageerror: ${err.message}`));
    page.on('console', (msg) => {
      if (msg.type() === 'error') errors.push(`console.error: ${msg.text()}`);
    });

    // 1. first-conversation.md: independent JSON blocks + stable toggle/Copy positions.
    const fcSources = readJsonFences('guides/first-conversation.md');
    await page.goto(`${siteUrl}/docs/guides/first-conversation/`, { waitUntil: 'networkidle' });
    const fcViewers = page.locator('[data-json-viewer="ready"]');
    assert.equal(await fcViewers.count(), fcSources.length);

    const v0 = fcViewers.nth(0);
    const v1 = fcViewers.nth(1);
    assert.equal(await v0.getAttribute('data-json-mode'), 'interactive');
    assert.equal(await v1.getAttribute('data-json-mode'), 'interactive');

    const beforeRawRect = await v0.getByRole('button', { name: 'Raw JSON', exact: true }).boundingBox();
    const beforeCopyRect = await v0.getByRole('button', { name: 'Copy raw JSON', exact: true }).boundingBox();

    await v0.getByRole('button', { name: 'Raw JSON', exact: true }).click();
    assert.equal(await v0.getAttribute('data-json-mode'), 'raw');
    assert.equal(await v1.getAttribute('data-json-mode'), 'interactive');
    assert.equal(await v0.locator('.json-viewer-raw').isVisible(), true);
    assert.equal(await v0.locator('.json-viewer-tree').isVisible(), false);

    const afterRawRect = await v0.getByRole('button', { name: 'Raw JSON', exact: true }).boundingBox();
    const afterCopyRect = await v0.getByRole('button', { name: 'Copy raw JSON', exact: true }).boundingBox();
    assert.ok(Math.abs(beforeRawRect.x - afterRawRect.x) <= 1, 'Raw JSON button shifted horizontally');
    assert.ok(Math.abs(beforeCopyRect.x - afterCopyRect.x) <= 1, 'Copy button shifted horizontally');

    // Copy in Raw JSON mode matches exact original Markdown fence verbatim.
    await v0.getByRole('button', { name: 'Copy raw JSON', exact: true }).click();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), fcSources[0]);

    // Collapse/Expand in block 1 works independently and Copy in Interactive mode matches verbatim.
    await v1.getByRole('button', { name: 'Expand all', exact: true }).click();
    assert.equal(await v1.getByRole('button', { name: 'Collapse all', exact: true }).isVisible(), true);
    await v1.getByRole('button', { name: 'Collapse all', exact: true }).click();
    assert.ok((await v1.locator('.json-viewer-tree').textContent()).includes('{ 3 keys }'));
    await v1.getByRole('button', { name: 'Copy raw JSON', exact: true }).click();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), fcSources[1]);

    // 2. progress-and-logging.md: line-delimited messages + expand + exact copy.
    const [plSource] = readJsonFences('guides/progress-and-logging.md');
    await page.goto(`${siteUrl}/docs/guides/progress-and-logging/`, { waitUntil: 'networkidle' });
    const plViewer = page.locator('[data-json-viewer="ready"]').first();
    assert.ok((await plViewer.textContent()).includes('JSON · 6 messages'));
    assert.ok((await plViewer.textContent()).includes('#6 · response (id 5)'));
    assert.ok((await plViewer.locator('.json-viewer-tree').textContent()).includes('synced users.csv'));
    await plViewer.getByRole('button', { name: 'Expand all', exact: true }).click();
    assert.ok((await plViewer.locator('.json-viewer-tree').textContent()).includes('3 files synced'));
    await plViewer.getByRole('button', { name: 'Copy raw JSON', exact: true }).click();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), plSource);

    // 3. tools.md: Unicode, extreme integers, and ordinary Pascal code blocks preserved.
    const toolSources = readJsonFences('guides/tools.md');
    await page.goto(`${siteUrl}/docs/guides/tools/`, { waitUntil: 'networkidle' });
    const toolViewers = page.locator('[data-json-viewer="ready"]');
    assert.equal(await toolViewers.count(), toolSources.length);
    await toolViewers.nth(0).getByRole('button', { name: 'Expand all', exact: true }).click();
    assert.ok((await toolViewers.nth(0).locator('.json-viewer-tree').textContent()).includes('-2147483648'));
    assert.ok((await toolViewers.nth(1).locator('.json-viewer-tree').textContent()).includes('Grüße from Pascal MCP'));
    await toolViewers.nth(1).getByRole('button', { name: 'Copy raw JSON', exact: true }).click();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), toolSources[1]);
    const normalCopyButtons = await page.locator('figure.shiki button[aria-label="Copy Text"]').count();
    assert.ok(normalCopyButtons >= 1, 'expected Pascal code blocks preserved');

    // A browser can deny clipboard access even on HTTPS. Keep the full text available.
    await page.evaluate(() => Object.defineProperty(navigator, 'clipboard', { value: undefined }));
    const blocked = toolViewers.first();
    await blocked.getByRole('button', { name: 'Copy raw JSON', exact: true }).click();
    await blocked.getByRole('status').waitFor({ timeout: 2500 });
    assert.equal(await blocked.getAttribute('data-json-mode'), 'raw');
    assert.equal(await blocked.locator('pre').isVisible(), true);
    assert.equal((await blocked.locator('pre').textContent()).trimEnd(), toolSources[0].trimEnd());

    assert.deepEqual(errors, [], `unexpected runtime errors: ${errors.join('; ')}`);
    await context.close();
  });

  test('Responsive layout: zero inner JSON overflow (default & expanded) and all tabs visible at 320px, 390px, and 200% zoom', async () => {
    const docsWithJson = discoverDocsWithJsonFences();
    const cases = [
      { width: 320, height: 844, deviceScaleFactor: 1, colorScheme: 'light', label: '320 light' },
      { width: 390, height: 844, deviceScaleFactor: 1, colorScheme: 'dark', label: '390 dark' },
      { width: 640, height: 450, deviceScaleFactor: 2, colorScheme: 'light', label: '640 light (200% zoom)' },
      { width: 1280, height: 900, deviceScaleFactor: 1, colorScheme: 'dark', label: '1280 dark' },
    ];

    for (const c of cases) {
      const context = await browser.newContext({
        viewport: { width: c.width, height: c.height },
        deviceScaleFactor: c.deviceScaleFactor,
        colorScheme: c.colorScheme,
      });
      await wireRoutes(context);
      const page = await context.newPage();

      for (const { slug, fences } of docsWithJson) {
        const hash = slug === 'guides/quick-start' ? '#antigravity' : '';
        await page.goto(`${siteUrl}/docs/${slug}/${hash}`, { waitUntil: 'networkidle' });
        if (c.colorScheme === 'dark') {
          await page.evaluate(() => document.documentElement.classList.add('dark'));
        }

        if (slug === 'guides/quick-start') {
          await assertAllTabsVisible(page, `${slug} (${c.label})`);
        }

        await assertNoJsonTreeOverflow(page, `${slug} default (${c.label})`);

        // Expand every interactive JSON block on the page and verify zero inner overflow.
        const viewers = page.locator('[data-json-viewer="ready"]');
        assert.equal(await viewers.count(), fences.length, slug);
        for (const [i, fence] of fences.entries()) {
          const viewer = viewers.nth(i);
          const label = `${slug} example ${i + 1} (${c.label})`;
          assert.ok(await viewer.isVisible(), label);
          const expand = viewer.getByRole('button', { name: 'Expand all', exact: true });
          if (await expand.count()) await expand.click();
          const expected = collectJsonPaths(parseJsonDocument(fence)).all.length;
          assert.equal(await viewer.locator('button[aria-expanded="true"]').count(), expected, label);
          assert.equal(await viewer.locator('button[aria-expanded="false"]').count(), 0, label);
        }
        await assertNoJsonTreeOverflow(page, `${slug} expanded (${c.label})`);
      }

      await context.close();
    }
  });

  test('No-JS static fallback exposes all Quick Start panels and raw JSON to assistive tech without aria-hidden', async () => {
    const noJsCtx = await browser.newContext({
      javaScriptEnabled: false,
      viewport: { width: 390, height: 844 },
    });
    await wireRoutes(noJsCtx);
    const page = await noJsCtx.newPage();

    // Quick Start: all panels visible and accessible in the ARIA tree.
    await page.goto(`${siteUrl}/docs/guides/quick-start/`, { waitUntil: 'load' });
    const qsCheck = await page.evaluate(() => {
      const panels = [...document.querySelectorAll('.choice-tabs-panel')];
      return {
        total: panels.length,
        visible: panels.filter(
          (el) => getComputedStyle(el).display !== 'none' && el.getBoundingClientRect().height > 0,
        ).length,
        ariaHidden: panels.filter((el) => el.closest('[aria-hidden="true"]') !== null).length,
      };
    });
    assert.ok(qsCheck.total > 0);
    assert.equal(qsCheck.visible, qsCheck.total, 'all Quick Start panels must be visible without JS');
    assert.equal(qsCheck.ariaHidden, 0, 'no visible Quick Start panel may be aria-hidden');

    const qsAria = await page.locator('article#nd-page').ariaSnapshot();
    for (const expected of [
      'Install with lwpt',
      'Install with plain FPC',
      'Schema builder',
      'Annotated records',
      'Build with lwpt',
      'Build with plain FPC',
      'Claude Code',
      'Codex',
      'Grok Bot',
      'Antigravity',
      'T3 Code',
      'mcpServers',
    ]) {
      assert.ok(
        qsAria.includes(expected),
        `no-JS Quick Start ARIA snapshot missing "${expected}"`,
      );
    }

    // First Conversation & Progress and Logging: raw JSON visible and exposed in ARIA tree.
    for (const [slug, needle] of [
      ['guides/first-conversation', 'server/discover'],
      ['guides/progress-and-logging', 'synced users.csv'],
    ]) {
      await page.goto(`${siteUrl}/docs/${slug}/`, { waitUntil: 'load' });
      const jsonCheck = await page.evaluate(() => {
        const viewers = [...document.querySelectorAll('[data-json-viewer="ready"]')];
        return viewers.map((v) => {
          const toolbar = v.querySelector('.json-viewer-toolbar');
          const tree = v.querySelector('.json-viewer-tree');
          const raw = v.querySelector('.json-viewer-raw');
          return {
            toolbarHidden: toolbar ? getComputedStyle(toolbar).display === 'none' : false,
            treeHidden: tree ? getComputedStyle(tree).display === 'none' : false,
            rawVisible:
              raw !== null &&
              getComputedStyle(raw).display !== 'none' &&
              raw.getBoundingClientRect().height > 0,
            rawAriaHidden: raw !== null && raw.closest('[aria-hidden="true"]') !== null,
          };
        });
      });
      assert.ok(jsonCheck.length > 0);
      for (const row of jsonCheck) {
        assert.deepEqual(row, {
          toolbarHidden: true,
          treeHidden: true,
          rawVisible: true,
          rawAriaHidden: false,
        });
      }
      const aria = await page.locator('article#nd-page').ariaSnapshot();
      assert.ok(aria.includes(needle), `no-JS ${slug} ARIA snapshot missing "${needle}"`);
    }

    await noJsCtx.close();
  });
});
