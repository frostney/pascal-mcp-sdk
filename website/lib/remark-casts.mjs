// Terminal recordings in the docs: a paragraph consisting of a single
// relative link to a `.cast` file under docs/casts/ becomes the self-hosted
// asciinema player on the site, while GitHub renders the same
// markdown as an ordinary link to the recording file.
//
//   [Watch: the quick start in a terminal](../casts/quick-start.cast)
//
// Runs BEFORE remark-repo-links, which would otherwise try to route
// the .cast path as a docs page. The cast files themselves are synced
// into public/docs-casts/ by scripts/sync-docs-assets.mjs, mirroring
// the docs-images flow (and like there, the served URL carries the
// Next basePath explicitly). The page's Markdown copy, read outside
// the site, keeps the link, with the recording's absolute URL (see
// stringifyAbsoluteLinks in remark-repo-links.mjs).
import fs from 'node:fs';
import path from 'node:path';
import { visit } from 'unist-util-visit';

// Mirror basePath and the origin of siteUrl in lib/shared.ts.
const basePath = '/pascal-mcp-sdk';
const siteOrigin = 'https://frostney.github.io';

function findRepoRoot(dir) {
  let current = dir;
  while (!fs.existsSync(path.join(current, 'lwpt.toml'))) {
    const parent = path.dirname(current);
    if (parent === current) throw new Error('repo root not found');
    current = parent;
  }
  return current;
}

// The terminal size a recording was made at, from its header line, as
// the player reads it for the header's version: asciicast v3's
// `term.cols` and `term.rows`, v2's `width` and `height`. The site
// reserves the player's box from it before the player loads
// (components/terminal-cast.tsx), so a recording without one fails the
// build here rather than jumping on the page.
export function castSize(file) {
  const header = JSON.parse(fs.readFileSync(file, 'utf8').split('\n', 1)[0]);
  const [cols, rows] =
    header.version === 3
      ? [header.term?.cols, header.term?.rows]
      : header.version === 2
        ? [header.width, header.height]
        : [];
  if (!(Number.isInteger(cols) && cols > 0 && Number.isInteger(rows) && rows > 0)) {
    throw new Error(`${file}: its header gives no asciicast v2 or v3 terminal size`);
  }
  return { cols, rows };
}

// A recording under docs/casts/, from the website's build directory.
export const docsCast = (name) => path.join(findRepoRoot(process.cwd()), 'docs', 'casts', name);

// A JSX attribute whose value is a number literal, as MDX compiles it.
const numberAttribute = (name, value) => ({
  type: 'mdxJsxAttribute',
  name,
  value: {
    type: 'mdxJsxAttributeValueExpression',
    value: String(value),
    data: {
      estree: {
        type: 'Program',
        sourceType: 'module',
        comments: [],
        body: [{ type: 'ExpressionStatement', expression: { type: 'Literal', value, raw: String(value) } }],
      },
    },
  },
});

// A link that names a scheme or a host is not a recording in this
// repository: it stays an ordinary link.
export function isLocalCast(url) {
  return url.endsWith('.cast') && !/^[a-z][a-z0-9+.-]*:/i.test(url) && !url.startsWith('//');
}

// The text of a link label, emphasis and code included.
const labelText = (node) =>
  'value' in node ? node.value : (node.children ?? []).map(labelText).join('');

export function remarkCasts() {
  return (tree, file) => {
    visit(tree, 'paragraph', (node, index, parent) => {
      if (!parent || index === undefined) return;
      if (node.children.length !== 1) return;
      const [link] = node.children;
      if (link.type !== 'link' || !isLocalCast(link.url)) return;

      const filePath = file.path ?? file.history[0];
      const repoRoot = findRepoRoot(path.dirname(filePath));
      const resolved = path.resolve(path.dirname(filePath), link.url);
      if (!fs.existsSync(resolved)) {
        throw new Error(
          `broken cast "${link.url}" in ${path.relative(repoRoot, filePath)}: ` +
            `${path.relative(repoRoot, resolved)} does not exist`,
        );
      }
      const fromCasts = path.relative(path.join(repoRoot, 'docs', 'casts'), resolved);
      if (fromCasts.startsWith('..')) {
        throw new Error(
          `cast "${link.url}" in ${path.relative(repoRoot, filePath)} ` +
            'must live under docs/casts/ to be served by the site',
        );
      }

      const label = labelText(link) || 'Terminal session';
      const src = `${basePath}/docs-casts/${fromCasts.split(path.sep).join('/')}`;
      // The page now depends on the recording's header: a changed
      // recording rebuilds it rather than reusing its cached output.
      file.data._compiler?.addDependency(resolved);
      const { cols, rows } = castSize(resolved);
      parent.children[index] = {
        type: 'mdxJsxFlowElement',
        name: 'TerminalCast',
        attributes: [
          { type: 'mdxJsxAttribute', name: 'src', value: src },
          { type: 'mdxJsxAttribute', name: 'label', value: label },
          numberAttribute('cols', cols),
          numberAttribute('rows', rows),
        ],
        children: [],
        data: { absoluteUrl: `${siteOrigin}${src}`, label },
      };
    });
  };
}
