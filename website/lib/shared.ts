import edition from './benchmark.json';

export const appName = 'pascal-mcp-sdk';
// Mirrors next.config.mjs basePath (GitHub Pages project site).
export const basePath = '/pascal-mcp-sdk';
// Canonical deployed origin + basePath — used for metadataBase,
// sitemap, robots, and JSON-LD.
export const siteUrl = 'https://frostney.github.io/pascal-mcp-sdk';
export const docsRoute = '/docs';
export const benchmarksRoute = '/benchmarks';
export const benchmarksUrl = `${siteUrl}${benchmarksRoute}/`;
export const benchmarkEdition = edition.version;
export const benchmarkDate = edition.date;
export const benchmarkCsv = `${benchmarksRoute}/${benchmarkEdition}.csv`;
export const streamingCsv = `${benchmarksRoute}/${benchmarkEdition}-streaming.csv`;
export const docsImageRoute = '/og/docs';
export const docsContentRoute = '/llms.mdx/docs';
export const description =
  'A FreePascal-native MCP (Model Context Protocol) server library with zero third-party dependencies.';

export const gitConfig = {
  user: 'frostney',
  repo: 'pascal-mcp-sdk',
  branch: 'main',
};
