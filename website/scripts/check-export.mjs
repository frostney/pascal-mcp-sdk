// Post-build check of the static export (npm's postbuild hook, so it
// runs on every `npm run build`, locally and in pages.yml). The
// Markdown pipeline and the site's URLs can break without failing the
// build: tables, heading ids and every anchor were once lost because
// the fumadocs preset was not applied (issue #74), and llms.txt, the
// Markdown copies and the sitemap named URLs that 404 or redirect on
// GitHub Pages (issues #75, #76, #77). This fails the build unless
// each page's output is what its docs/ source says it should be,
// diagrams and terminal recordings included.
//
// Usage: node scripts/check-export.mjs [export dir, default out/]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { fromHtml } from 'hast-util-from-html';
import { fromMarkdown } from 'mdast-util-from-markdown';
import { gfmFromMarkdown } from 'mdast-util-gfm';
import { gfm } from 'micromark-extension-gfm';
import { chromium } from 'playwright';
import { visit } from 'unist-util-visit';
import { castSize, isLocalCast } from '../lib/remark-casts.mjs';
import { isRepoOnlyDoc, repoOnlyDocDirs } from '../lib/remark-repo-links.mjs';
import { parseJsonDocument } from '../lib/json-tree.mjs';
const edition = JSON.parse(fs.readFileSync(new URL('../lib/benchmark.json', import.meta.url), 'utf8'));

// Mirrors basePath, siteUrl, benchmarksRoute and docsContentRoute in lib/shared.ts.
const basePath = '/pascal-mcp-sdk';
const siteUrl = 'https://frostney.github.io/pascal-mcp-sdk';
const docsContentRoute = '/llms.mdx/docs';
const benchmarksUrl = `${siteUrl}/benchmarks/`;
const siteOrigin = new URL(siteUrl).origin;

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.resolve(process.argv[2] ?? path.join(here, '../out'));
const docsSource = path.resolve(here, '../../docs');
const failures = [];
const fail = (message) => failures.push(message);

const read = (file) => fs.readFileSync(file, 'utf8');
// A path relative to `from`, with / separators on every platform.
const rel = (from, file) => path.relative(from, file).split(path.sep).join('/');
const walk = (dir) =>
  fs.existsSync(dir)
    ? fs
        .readdirSync(dir, { withFileTypes: true })
        .flatMap((entry) =>
          entry.isDirectory() ? walk(path.join(dir, entry.name)) : [path.join(dir, entry.name)],
        )
    : [];
const decode = (text) =>
  text
    .replace(/&quot;/g, '"')
    .replace(/&#x27;|&#39;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&');
const ids = (html) => new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => decode(m[1])));
const parse = (markdown) =>
  fromMarkdown(markdown, { extensions: [gfm()], mdastExtensions: [gfmFromMarkdown()] });
// The URLs of a Markdown document's links, images and definitions.
function markdownUrls(markdown) {
  const urls = [];
  visit(parse(markdown), ['link', 'image', 'definition'], (node) => {
    urls.push(node.url);
  });
  return urls;
}
// The text of an mdast node, as a heading or a link label reads.
const flatten = (node) =>
  'value' in node ? node.value : (node.children ?? []).map(flatten).join('');
// The text of a Markdown document's first H1.
function title(markdown) {
  const h1 = parse(markdown).children.find((node) => node.type === 'heading' && node.depth === 1);
  return h1 ? flatten(h1) : undefined;
}
// The recordings the terminal players in some HTML play, in order, as
// absolute URLs, each with the terminal size its box is reserved at:
// each player's caption links the file it plays, and its screen carries
// the size as --cast-cols and --cast-rows (components/terminal-cast.tsx).
// A player that does not link the player's licence reads as
// '(no licence link)', one without a reserved size as
// '<url> (no reserved size)'.
function recordings(html) {
  return [...html.matchAll(/<figure class="terminal-cast"[\s\S]*?<\/figure>/g)].map((m) => {
    const hrefs = [...m[0].matchAll(/<a\s[^>]*href="([^"]+)"/g)].map((a) => decode(a[1]));
    if (!hrefs.includes(`${basePath}/licenses/terminal-player.txt`)) return '(no licence link)';
    if (!hrefs[0]) return '(no link)';
    const screen = m[0].match(/<div\s[^>]*class="terminal-cast-screen"[^>]*>/)?.[0] ?? '';
    const style = Object.fromEntries(
      decode(screen.match(/\sstyle="([^"]*)"/)?.[1] ?? '')
        .split(';')
        .map((declaration) => declaration.split(':').map((part) => part.trim())),
    );
    const [cols, rows] = [style['--cast-cols'], style['--cast-rows']];
    const size = /^\d+$/.test(cols ?? '') && /^\d+$/.test(rows ?? '') ? `${cols}x${rows}` : '(no reserved size)';
    return `${new URL(hrefs[0], `${siteOrigin}/`).href} ${size}`;
  });
}
// A recording under docs/casts/: its absolute URL, and the player
// recordings() should list for it, sized from the header of the copy in
// the export, which is the file the player fetches.
function recording(castFile) {
  const fromCasts = rel(path.join(docsSource, 'casts'), castFile);
  const url = `${siteUrl}/docs-casts/${fromCasts}`;
  const exported = path.join(out, 'docs-casts', fromCasts);
  if (!fs.existsSync(exported)) return { url, player: `${url} (not in the export)` };
  const { cols, rows } = castSize(exported);
  return { url, player: `${url} ${cols}x${rows}` };
}
const sameSet = (where, actual, expected) => {
  const missing = [...expected].filter((url) => !actual.has(url));
  const extra = [...actual].filter((url) => !expected.has(url));
  if (missing.length > 0) fail(`${where}: missing ${missing.join(', ')}`);
  if (extra.length > 0) fail(`${where}: unexpected ${extra.join(', ')}`);
};

// The export file a site path is served from, exactly as GitHub Pages
// serves it: a directory only with its trailing slash (without it, the
// URL is a 301 to the slash). undefined when nothing is served there.
function served(sitePath) {
  if (sitePath !== basePath && !sitePath.startsWith(`${basePath}/`)) return undefined;
  const route = decodeURIComponent(sitePath.slice(basePath.length));
  const file = path.join(out, route.endsWith('/') || route === '' ? `${route}/index.html` : route);
  return fs.existsSync(file) && fs.statSync(file).isFile() ? file : undefined;
}

const idCache = new Map();
// Checks that a URL on this site leads to an exported file and, with a
// fragment, to an element with that id. `where` names the referrer.
function checkSiteUrl(url, where, ownIds = new Set()) {
  const parsed = new URL(url, `${siteOrigin}/`);
  if (parsed.origin !== siteOrigin) return;
  const fragment = decodeURIComponent(parsed.hash.slice(1));
  if (url.startsWith('#')) {
    if (fragment && !ownIds.has(fragment)) fail(`${where}: no element with id "${fragment}" for ${url}`);
    return;
  }
  const file = served(parsed.pathname);
  if (!file) {
    fail(`${where}: ${url} is not served by the export (missing, a redirect, or no basePath)`);
    return;
  }
  if (!fragment || !file.endsWith('.html')) return;
  if (!idCache.has(file)) idCache.set(file, ids(read(file)));
  if (!idCache.get(file).has(fragment)) fail(`${where}: no element with id "${fragment}" for ${url}`);
}

const htmlFiles = walk(out).filter((file) => file.endsWith('.html'));

// 1. Every href and src on every page is served, anchors included.
for (const file of htmlFiles) {
  const html = read(file);
  const where = rel(out, file);
  const own = ids(html);
  for (const [, raw] of html.matchAll(/\s(?:href|src)="([^"]*)"/g)) {
    const url = decode(raw);
    if (url.startsWith('//')) continue;
    if (/^[a-z][a-z0-9+.-]*:/i.test(url) && !url.startsWith(`${siteOrigin}/`)) continue;
    checkSiteUrl(url, where, own);
  }
}

// The docs pages: every Markdown file under docs/ is one, at the route
// its path gives (docs/guides/tools.md is /docs/guides/tools/), except
// the repo-only records (docs/adr/), which lib/source.ts leaves off
// the site.
const pages = walk(docsSource)
  .filter((file) => file.endsWith('.md') && !isRepoOnlyDoc(rel(docsSource, file)))
  .map((source) => {
    const slug = rel(docsSource, source)
      .replace(/\.md$/, '')
      .replace(/(^|\/)index$/, '');
    return {
      source,
      slug,
      html: path.join(out, 'docs', slug, 'index.html'),
      url: `${siteUrl}/docs/${slug ? `${slug}/` : ''}`,
      copy: path.join(out, docsContentRoute, slug, 'content.md'),
      copyPath: `${basePath}${docsContentRoute}/${slug ? `${slug}/` : ''}content.md`,
    };
  });
if (pages.length === 0) fail(`no Markdown files under ${docsSource}`);

// The repo-only records reach no page, Markdown copy or other file.
const leaked = walk(out).filter((file) =>
  rel(out, path.dirname(file))
    .split('/')
    .some((part) => repoOnlyDocDirs.includes(part)),
);
if (leaked.length > 0) fail(`repo-only docs reached the export: ${leaked.map((file) => rel(out, file)).join(', ')}`);

// asciinema-player (Apache-2.0) and the Solid runtime it bundles
// (MIT) ship in the site's JavaScript, so the export carries both
// licences, and each player links them (the link itself is checked
// with every other href in step 1).
const playerLicense = path.join(out, 'licenses', 'terminal-player.txt');
const notices = fs.existsSync(playerLicense) ? read(playerLicense) : '';
if (!notices.includes('Apache License') || !/MIT License[\s\S]*Ryan Carniato/.test(notices)) {
  fail('licenses/terminal-player.txt: the asciinema-player or Solid licence is missing from the export');
}

// The home page plays the hero recording.
const home = path.join(out, 'index.html');
const hero = recording(path.join(docsSource, 'casts', 'hero.cast')).player;
const homePlayers = fs.existsSync(home) ? recordings(read(home)) : [];
if (homePlayers.join(', ') !== hero) {
  fail(`index.html: plays ${homePlayers.join(', ') || 'no recording'}, expected ${hero}`);
}
// The pages with a terminal player, whose reserved boxes step 11
// measures.
const playerPages = homePlayers.length > 0 ? [{ url: `${siteUrl}/`, where: 'index.html' }] : [];

function checkCanonical(html, where, expected) {
  // The canonical link names the page by the URL it is served at.
  const attribute = (tag, name) => tag.match(new RegExp(`\\s${name}="([^"]*)"`))?.[1];
  const canonicals = [...html.matchAll(/<link\s[^>]*>/g)]
    .map((m) => m[0])
    .filter((tag) => attribute(tag, 'rel') === 'canonical')
    .map((tag) => decode(attribute(tag, 'href') ?? ''));
  if (canonicals.length !== 1 || canonicals[0] !== expected) {
    fail(`${where}: canonical ${canonicals.join(', ') || '(none)'}, expected ${expected}`);
  }
}

const benchmarkPage = path.join(out, 'benchmarks/index.html');
if (fs.existsSync(benchmarkPage)) checkCanonical(read(benchmarkPage), rel(out, benchmarkPage), benchmarksUrl);
else fail('benchmarks/index.html: missing from the export');
for (const suffix of ['.csv', '-streaming.csv']) {
  const name = 'benchmarks/' + edition.version + suffix;
  const file = path.join(out, name);
  const input = path.resolve(here, '../public', name);
  if (!fs.existsSync(file) || !fs.readFileSync(file).equals(fs.readFileSync(input))) {
    fail(name + ' missing or changed in the export');
  }
}

// The llms.txt section a page is listed under: the title in the
// meta.json of its top-level docs/ folder, or of docs/ itself.
function sectionTitle(slug) {
  const folder = slug.includes('/') ? slug.split('/')[0] : '';
  const meta = path.join(docsSource, folder, 'meta.json');
  return fs.existsSync(meta) ? JSON.parse(read(meta)).title : undefined;
}

for (const page of pages) {
  const where = rel(out, page.html);
  if (!fs.existsSync(page.html)) {
    fail(`${where}: missing from the export for ${rel(docsSource, page.source)}`);
    continue;
  }
  const html = read(page.html);
  // The page's article and its table of contents, as fumadocs-ui's
  // docs layout renders them.
  const articleStart = html.indexOf('<article id="nd-page"');
  const article = articleStart < 0 ? '' : html.slice(articleStart, html.indexOf('</article>', articleStart));
  if (articleStart < 0) fail(`${where}: no <article id="nd-page">`);
  const tocStart = html.indexOf('<div id="nd-toc"');
  const toc = tocStart < 0 ? '' : html.slice(tocStart);

  // 2. The tables of the page's source render as tables.
  let tables = 0;
  visit(parse(read(page.source)), 'table', () => {
    tables += 1;
  });
  const rendered = (article.match(/<table[\s>]/g) ?? []).length;
  if (rendered !== tables) fail(`${where}: ${tables} table(s) in its source, ${rendered} rendered`);

  // Each Mermaid fence of the source renders as one light and one dark
  // SVG (lib/rehype-mermaid-dual.mjs), and no fence is left as code.
  // Each valid JSON fence renders as an interactive <JsonViewer>
  // (lib/rehype-json-viewer.mjs) with no leftover capture markers.
  // Each paragraph that is a lone link to a .cast file renders as the
  // terminal player (lib/remark-casts.mjs); the player's link to the
  // recording is checked with every other href in step 1.
  let fences = 0;
  let validJsonFences = 0;
  page.castUrls = [];
  const castPlayers = [];
  visit(parse(read(page.source)), ['code', 'paragraph'], (node) => {
    if (node.type === 'code' && node.lang === 'mermaid') fences += 1;
    if (node.type === 'code' && node.lang === 'json' && parseJsonDocument(node.value).ok) {
      validJsonFences += 1;
    }
    const [only] = node.type === 'paragraph' && node.children.length === 1 ? node.children : [];
    if (only?.type === 'link' && isLocalCast(only.url)) {
      const { url, player } = recording(path.resolve(path.dirname(page.source), only.url));
      page.castUrls.push(url);
      castPlayers.push(player);
    }
  });
  const jsonViewers = (article.match(/data-json-viewer="ready"/g) ?? []).length;
  if (jsonViewers !== validJsonFences) {
    fail(`${where}: ${validJsonFences} valid JSON fence(s) in its source, ${jsonViewers} JsonViewer(s) rendered`);
  }
  if (article.includes('data-json-viewer-raw=')) {
    fail(`${where}: leftover data-json-viewer-raw marker in rendered HTML`);
  }
  const expectedTabs = {
    'guides/quick-start': { 'build-tool': 2, 'server-style': 1, client: 1 },
    'guides/schemas': { 'schema-style': 1 },
  }[page.slug];
  if (expectedTabs) {
    for (const [group, count] of Object.entries(expectedTabs)) {
      const actual = article.split(`data-choice-tabs="${group}"`).length - 1;
      if (actual !== count) fail(`${where}: expected ${count} ${group} groups, found ${actual}`);
    }
    const triggers = (article.match(/data-choice-trigger="/g) ?? []).length;
    const panels = (article.match(/data-choice-value="/g) ?? []).length;
    if (triggers === 0 || panels !== triggers) {
      fail(`${where}: ChoiceTabs trigger/panel mismatch (${triggers} triggers, ${panels} panels)`);
    }
  }
  const light = (article.match(/\sid="mermaid-light-\d+"/g) ?? []).length;
  const dark = (article.match(/\sid="mermaid-dark-\d+"/g) ?? []).length;
  if (light !== fences || dark !== fences) {
    fail(`${where}: ${fences} Mermaid fence(s) in its source, ${light} light and ${dark} dark SVG(s) rendered`);
  }
  if (article.includes('language-mermaid')) fail(`${where}: a Mermaid fence rendered as code`);
  const sized = (article.match(/<svg\s[^>]*id="mermaid-(?:light|dark)-\d+"[^>]*--mermaid-width:[0-9.]+px/g) ?? []).length;
  if (sized !== 2 * fences) fail(`${where}: ${2 * fences - sized} diagram(s) without --mermaid-width (lib/rehype-mermaid-dual.mjs)`);
  const players = recordings(article);
  if (players.join(', ') !== castPlayers.join(', ')) {
    fail(`${where}: its source plays ${castPlayers.join(', ') || 'no recording'}, its players ${players.join(', ') || 'none'}`);
  }
  if (players.length > 0) playerPages.push({ url: page.url, where });

  // 3. Every heading has an id, and the table of contents lists every
  // h2 and h3 and links only to the article's headings.
  const headings = [...article.matchAll(/<h([1-6])(\s[^>]*)?>/g)];
  const withoutId = headings.filter((m) => m[1] !== '1' && !/\sid="/.test(m[2] ?? '')).length;
  if (withoutId > 0) fail(`${where}: ${withoutId} heading(s) without an id`);
  const headingIds = (depths) =>
    new Set([...article.matchAll(new RegExp(`<h[${depths}]\\s[^>]*id="([^"]+)"`, 'g'))].map((m) => decode(m[1])));
  const tocIds = headingIds('23');
  if (tocIds.size > 0 && tocStart < 0) fail(`${where}: ${tocIds.size} h2/h3 heading(s) but no table of contents`);
  if (tocStart >= 0) {
    const linked = new Set([...toc.matchAll(/<a(?:\s[^>]*?)?\shref="#([^"]+)"/g)].map((m) => decode(m[1])));
    const articleHeadings = headingIds('1-6');
    const missing = [...tocIds].filter((id) => !linked.has(id));
    const stray = [...linked].filter((id) => !articleHeadings.has(id));
    if (missing.length > 0) fail(`${where}: table of contents lacks ${missing.join(', ')}`);
    if (stray.length > 0) fail(`${where}: table of contents links to non-headings ${stray.join(', ')}`);
  }

  checkCanonical(html, where, page.url);

  // llmstxt.org's link relations: the page's Markdown copy as its
  // text/markdown alternate, and the llms.txt that describes it, as
  // <link> elements of the head the HTML parser builds: a link in the
  // body, in a <template>, commented out, or pushed out of the head by
  // other markup does not count.
  // The parser runs without scripting, so it recovers markup from an
  // invalid <noscript> in the head into the head; a browser with
  // scripting would not. Such a head fails.
  const parseErrors = [];
  const document = fromHtml(html, { onerror: (error) => parseErrors.push(error.ruleId ?? error.reason) });
  if (parseErrors.some((id) => String(id).includes('disallowed-content-in-noscript-in-head'))) {
    fail(`${where}: the head has markup a <noscript> may not contain, which hides what follows it`);
  }
  const element = (nodes, name) => nodes.find((n) => n.type === 'element' && n.tagName === name);
  const head = element(element(document.children, 'html')?.children ?? [], 'head');
  const links = (head?.children ?? []).filter((n) => n.type === 'element' && n.tagName === 'link');
  const relOf = (link) => [].concat(link.properties.rel ?? []);
  const hrefsOf = (test) => links.filter(test).map((link) => String(link.properties.href ?? ''));
  const alternates = hrefsOf((link) => relOf(link).includes('alternate') && link.properties.type === 'text/markdown');
  const copyUrl = `${siteOrigin}${page.copyPath}`;
  if (alternates.length !== 1 || alternates[0] !== copyUrl) {
    fail(`${where}: text/markdown alternate ${alternates.join(', ') || '(none)'}, expected ${copyUrl}`);
  }
  const describedBy = hrefsOf((link) => relOf(link).includes('describedby'));
  if (describedBy.length !== 1 || describedBy[0] !== `${siteUrl}/llms.txt`) {
    fail(`${where}: describedby ${describedBy.join(', ') || '(none)'}, expected ${siteUrl}/llms.txt`);
  }

  // 4. Fumadocs adds the project prefix to both action URLs. The browser
  // tests also check the actual outgoing request and the menu links.
  const actionUrls = [...html.matchAll(/\\?"markdownUrl\\?":\\?"([^"\\]+)\\?"/g)].map((m) => m[1]);
  const actionPath = page.copyPath.slice(basePath.length);
  if (actionUrls.length !== 2 || actionUrls.some((url) => url !== actionPath)) {
    fail(`${where}: page actions name ${actionUrls.join(', ') || 'no Markdown copy'}, expected ${actionPath} on both`);
  }

  // 5. The JSON-LD names the page by the URL it is served at.
  const script = html.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/);
  if (!script) fail(`${where}: no JSON-LD`);
  else {
    const data = JSON.parse(script[1]);
    if (data.url !== page.url) fail(`${where} JSON-LD: url ${data.url}, expected ${page.url}`);
    if (data.isPartOf?.url !== `${siteUrl}/docs/`) fail(`${where} JSON-LD: isPartOf.url ${data.isPartOf?.url}`);
  }

  // 6. The page's Markdown copy starts with its URL, then its source's
  // H1.
  page.title = title(read(page.source));
  if (!fs.existsSync(page.copy)) fail(`${rel(out, page.copy)}: missing from the export`);
  else {
    page.copyText = read(page.copy);
    if (!page.copyText.startsWith(`URL: ${page.url}\n`)) {
      fail(`${rel(out, page.copy)}: does not start with "URL: ${page.url}"`);
    }
    const copyTitle = title(page.copyText.slice(page.copyText.indexOf('\n') + 1));
    if (copyTitle !== page.title) fail(`${rel(out, page.copy)}: H1 "${copyTitle}", its source's is "${page.title}"`);
    // Each recording the source plays is a link in the copy.
    const copyUrls = new Set(markdownUrls(page.copyText));
    const lost = page.castUrls.filter((url) => !copyUrls.has(url));
    if (lost.length > 0) fail(`${rel(out, page.copy)}: lacks the recording link ${lost.join(', ')}`);
  }
}

// 7. llms.txt, llms-full.txt and the Markdown copies are read outside
// the site: every link in them is absolute, and the ones to this site
// are served. (Each copy's URL line is checked against its page above.)
const markdownFiles = [
  path.join(out, 'llms.txt'),
  path.join(out, 'llms-full.txt'),
  ...walk(path.join(out, docsContentRoute)).filter((file) => file.endsWith('.md')),
];
for (const file of markdownFiles) {
  const where = rel(out, file);
  if (!fs.existsSync(file)) {
    fail(`${where}: missing from the export`);
    continue;
  }
  const text = read(file);
  for (const url of markdownUrls(text)) {
    if (!/^[a-z][a-z0-9+.-]*:/i.test(url)) fail(`${where}: ${url} is not an absolute URL`);
    else if (url.startsWith(`${siteOrigin}/`)) checkSiteUrl(url, where);
  }
  // The site's own components, such as the terminal player, stay on
  // the site: a copy carries the Markdown its docs/ source has.
  visit(parse(text), 'html', (node) => {
    if (/^<[A-Z]/.test(node.value)) fail(`${where}: site component in the Markdown: ${node.value.slice(0, 60)}`);
  });
}

// 8. llms.txt has a list item per page, under an H2 (the format's file
// lists), that starts with a link to that page's copy labelled with its
// title, and one for llms-full.txt; nothing is linked before the first
// H2.
const llms = path.join(out, 'llms.txt');
if (fs.existsSync(llms)) {
  const tree = parse(read(llms));
  const firstH2 = tree.children.findIndex((node) => node.type === 'heading' && node.depth === 2);
  const loose = [];
  for (const node of firstH2 < 0 ? tree.children : tree.children.slice(0, firstH2)) {
    visit(node, ['link', 'definition'], (link) => {
      loose.push(link.url);
    });
  }
  if (loose.length > 0) fail(`llms.txt: links before the first H2: ${loose.join(', ')}`);
  // Each entry is listed under the H2 that owns it: the nearest heading
  // above its list, which must be an H2.
  const listed = new Set();
  let heading;
  for (const node of tree.children.slice(firstH2)) {
    if (node.type === 'heading') heading = node;
    if (node.type !== 'list') continue;
    const section = heading?.depth === 2 ? flatten(heading) : `(under an H${heading?.depth})`;
    for (const item of node.children) {
      const lead = item.children[0]?.type === 'paragraph' ? item.children[0].children[0] : undefined;
      if (lead?.type === 'link') listed.add(`${section}: ${flatten(lead)} -> ${lead.url}`);
      else fail(`llms.txt: a list item that does not start with a link: "${flatten(item).slice(0, 60)}"`);
    }
  }
  const rootSection = sectionTitle('');
  sameSet(
    'llms.txt',
    listed,
    new Set([
      ...pages.map(
        (page) => `${sectionTitle(page.slug)}: ${page.title} -> ${siteOrigin}${page.copyPath}`,
      ),
      `${rootSection}: MCP server benchmarks -> ${benchmarksUrl}`,
      `${rootSection}: Standard runs (CSV) -> ${benchmarksUrl}${edition.version}.csv`,
      `${rootSection}: Streaming runs (CSV) -> ${benchmarksUrl}${edition.version}-streaming.csv`,
      `${rootSection}: All of the documentation in one file -> ${siteUrl}/llms-full.txt`,
    ]),
  );
}

// llms-full.txt is every page's Markdown copy, each once, joined by a
// blank line, and nothing else.
const full = path.join(out, 'llms-full.txt');
if (fs.existsSync(full) && pages.every((page) => page.copyText !== undefined)) {
  const text = read(full);
  const absent = pages.filter((page) => !text.includes(page.copyText)).map((page) => page.url);
  if (absent.length > 0) fail(`llms-full.txt: lacks the Markdown copy of ${absent.join(', ')}`);
  else {
    const joined = [...pages]
      .sort((a, b) => text.indexOf(a.copyText) - text.indexOf(b.copyText))
      .map((page) => page.copyText)
      .join('\n\n');
    if (text !== joined) fail("llms-full.txt: is not exactly the pages' Markdown copies joined by blank lines");
  }
}

// 9. The sitemap lists the home, benchmark and docs pages by the URL each
// is served at.
const sitemap = path.join(out, 'sitemap.xml');
if (!fs.existsSync(sitemap)) fail('sitemap.xml: missing from the export');
else {
  const locs = [...read(sitemap).matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => decode(m[1]));
  sameSet('sitemap.xml', new Set(locs), new Set([`${siteUrl}/`, benchmarksUrl, ...pages.map((page) => page.url)]));
  for (const loc of locs) checkSiteUrl(loc, 'sitemap.xml');
}

// 10. Every search result leads to a page and section of the export.
// The static index names pages by route; the search dialog navigates
// with Next's router, which adds the basePath and the trailing slash.
const search = path.join(out, 'api/search');
if (!fs.existsSync(search)) fail('api/search: missing from the export');
else {
  const entries = Object.values(JSON.parse(read(search)).docs.docs);
  if (entries.length === 0) fail('api/search: no entries');
  // A working URL alone does not make a routine in a code block searchable.
  for (const page of pages.filter((p) => p.slug.startsWith('reference/'))) {
    const routines = new Set(entries
      .filter((doc) => doc.page_id === `/docs/${page.slug}`)
      .map((doc) => doc.content));
    visit(parse(read(page.source)), 'code', (node) => {
      if (node.lang !== 'pascal') return;
      for (const line of node.value.split('\n')) {
        const [kind, qualified] = line.trim().split(/[\s(:;]+/, 2);
        if (!['function', 'procedure'].includes(kind) || !qualified) continue;
        const name = qualified.split('.').at(-1);
        if (!routines.has('`' + name + '`')) fail(`api/search: ${name} missing from ${page.slug}`);
      }
    });
  }
  // A qualified declaration must lead to the method's section, even
  // when its owner or a namesake also occurs elsewhere in the reference.
  for (const [section, methods] of [
    ['introspection-and-the-sans-io-seam', ['SetCancellationPoll', 'IsActiveRequestId', 'CancelsActiveRequest']],
    ['long-lived-requests', ['ShuttingDown', 'Cancelled']],
  ]) {
    const url = `/docs/reference/server#${section}`;
    for (const name of methods) {
      if (!entries.some((doc) => doc.url === url && doc.content === '`' + name + '`'))
        fail(`api/search: ${name} missing from ${url}`);
    }
  }
  for (const entry of new Set(entries.map((doc) => doc.url))) {
    const [route, fragment] = entry.split('#');
    checkSiteUrl(`${basePath}${route.replace(/\/?$/, '/')}${fragment ? `#${fragment}` : ''}`, `api/search ${entry}`);
  }
}

// 11. Each terminal player's box is reserved before the player loads
// (issue #143). Chromium renders each page with a player from the
// export with JavaScript off, so the player never mounts, at a phone's
// and a laptop's window width. Each .terminal-cast-screen must already
// be as tall as asciinema-player 3 draws its terminal at that width
// (app/global.css): (rows + 7/6) / (cols + 2.5) x 20/9 of the width,
// plus the 32 px control bar. Anything in the stylesheets that drops,
// overrides or invalidates that height fails here.
if (playerPages.length > 0) {
  const browser = await chromium.launch();
  try {
    for (const width of [390, 1280]) {
      const context = await browser.newContext({ javaScriptEnabled: false, viewport: { width, height: 800 } });
      // Serve the export as GitHub Pages would, and nothing else.
      await context.route('**/*', async (route) => {
        const url = new URL(route.request().url());
        const file = url.origin === siteOrigin ? served(url.pathname) : undefined;
        await (file ? route.fulfill({ path: file }) : route.abort());
      });
      const page = await context.newPage();
      for (const { url, where } of playerPages) {
        await page.goto(url, { waitUntil: 'load' });
        const boxes = await page.$$eval('.terminal-cast-screen', (screens) =>
          screens.map((screen) => {
            const style = getComputedStyle(screen);
            const { width: boxWidth, height } = screen.getBoundingClientRect();
            const [cols, rows] = ['--cast-cols', '--cast-rows'].map((name) => Number(style.getPropertyValue(name)));
            return { boxWidth, height, cols, rows };
          }),
        );
        if (boxes.length === 0) fail(`${where}: no .terminal-cast-screen at a ${width} px window`);
        for (const { boxWidth, height, cols, rows } of boxes) {
          const expected = ((boxWidth * (rows + 7 / 6)) / (cols + 2.5)) * (20 / 9) + 32;
          if (!(Math.abs(height - expected) <= 1)) {
            fail(
              `${where}: at a ${width} px window its terminal player's box is ${height.toFixed(1)} px tall ` +
                `before the player loads, ${expected.toFixed(1)} px expected (app/global.css)`,
            );
          }
        }
      }
      // Also verify static / no-JS fallbacks and assistive-tech visibility
      // for Quick Start choice panels and interactive JSON viewers at both
      // phone and desktop widths.
      await page.goto(`${siteUrl}/docs/guides/quick-start/`, { waitUntil: 'load' });
      const noJsQuickStart = await page.evaluate(() => {
        const panels = [...document.querySelectorAll('.choice-tabs-panel')];
        return {
          totalPanels: panels.length,
          hiddenLists: [...document.querySelectorAll('.choice-tabs-list')].every(
            (el) => getComputedStyle(el).display === 'none',
          ),
          visiblePanels: panels.filter(
            (el) => getComputedStyle(el).display !== 'none' && el.getBoundingClientRect().height > 0,
          ).length,
          ariaHiddenPanels: panels.filter((el) => el.closest('[aria-hidden="true"]') !== null).length,
        };
      });
      if (
        !noJsQuickStart.hiddenLists ||
        noJsQuickStart.totalPanels === 0 ||
        noJsQuickStart.visiblePanels !== noJsQuickStart.totalPanels ||
        noJsQuickStart.ariaHiddenPanels > 0
      ) {
        fail(
          `docs/guides/quick-start/index.html: no-JS fallback at ${width} px ` +
            `(${JSON.stringify(noJsQuickStart)})`,
        );
      }

      await page.goto(`${siteUrl}/docs/guides/progress-and-logging/`, { waitUntil: 'load' });
      const noJsJson = await page.evaluate(() => {
        const viewer = document.querySelector('[data-json-viewer="ready"]');
        if (!viewer) return null;
        const toolbar = viewer.querySelector('.json-viewer-toolbar');
        const tree = viewer.querySelector('.json-viewer-tree');
        const raw = viewer.querySelector('.json-viewer-raw');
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
      if (
        !noJsJson?.toolbarHidden ||
        !noJsJson.treeHidden ||
        !noJsJson.rawVisible ||
        noJsJson.rawAriaHidden
      ) {
        fail(
          `docs/guides/progress-and-logging/index.html: JSON no-JS fallback failed at ${width} px ` +
            `(${JSON.stringify(noJsJson)})`,
        );
      }
      await context.close();
    }
  } finally {
    await browser.close();
  }
}

if (failures.length > 0) {
  console.error(`check-export: ${failures.length} problem(s) in ${out}`);
  for (const failure of failures) console.error(`  - ${failure}`);
  process.exit(1);
}
console.log(
  `check-export: ${htmlFiles.length} pages, ${pages.length} of them docs pages, and ` +
    `${markdownFiles.length} Markdown files OK (links, anchors, tables, heading ids, ` +
    'tables of contents, diagrams, recordings and their reserved boxes, page actions, JSON-LD, ' +
    'llms files, sitemap, search)',
);
