// Build-time rehype plugins that enhance valid fenced `json` blocks with
// the interactive <JsonViewer> while preserving Shiki's syntax-highlighted
// raw <pre> for the Raw JSON toggle, static/no-JS fallback, and malformed
// or unsupported examples.
//
// Two passes bracket the fumadocs rehype preset:
//   1. rehypeJsonCapture (before rehypeCode): captures the exact raw text
//      of each `language-json` code fence before Shiki splits tokens into
//      <span>s. Invalid/unsupported JSON is left completely untouched so
//      it renders as a normal CodeBlock.
//   2. rehypeJsonWrap (after rehypeCode): wraps each captured Shiki <pre>
//      in <JsonViewer raw={...}> and marks the <pre> with
//      `data-json-raw-pre="true"` so components/mdx.tsx renders <Pre>
//      directly without a redundant outer CodeBlock frame or copy button.
import { visit } from 'unist-util-visit';
import { parseJsonDocument } from './json-tree.mjs';

function extractText(node) {
  if (!node) return '';
  if (node.type === 'text') return node.value ?? '';
  if (Array.isArray(node.children)) return node.children.map(extractText).join('');
  return '';
}

function getJsonCode(pre) {
  if (pre.type !== 'element' || pre.tagName !== 'pre') return null;
  const code = pre.children?.find((child) => child.type === 'element' && child.tagName === 'code');
  if (!code) return null;
  const classes = code.properties?.className;
  if (!Array.isArray(classes) || !classes.includes('language-json')) return null;
  return code;
}

function findPre(nodes) {
  if (!Array.isArray(nodes)) return null;
  for (const child of nodes) {
    if (child.type === 'element' && child.tagName === 'pre') return child;
    if (child.type === 'root') {
      const nested = findPre(child.children);
      if (nested) return nested;
    }
  }
  return null;
}

export function rehypeJsonCapture() {
  return (tree) => {
    visit(tree, 'element', (node, index, parent) => {
      if (!parent || index === undefined) return;
      const code = getJsonCode(node);
      if (!code) return;

      // remark-rehype appends one trailing newline to fenced code text;
      // strip only that single parser-added newline so `raw` matches the
      // Markdown fence verbatim (same text Shiki's CopyButton copies).
      const extracted = extractText(code);
      const raw = extracted.endsWith('\n') ? extracted.slice(0, -1) : extracted;
      if (!parseJsonDocument(raw).ok) return;

      parent.children[index] = {
        type: 'element',
        tagName: 'div',
        properties: { dataJsonViewerRaw: raw },
        children: [node],
      };
      return 'skip';
    });
  };
}

export function rehypeJsonWrap() {
  return (tree) => {
    visit(tree, 'element', (node, index, parent) => {
      if (!parent || index === undefined) return;
      const raw = node.properties?.dataJsonViewerRaw;
      if (node.tagName !== 'div' || typeof raw !== 'string') return;

      const pre = findPre(node.children);
      if (!pre) return;

      pre.properties = {
        ...(pre.properties ?? {}),
        dataJsonRawPre: 'true',
      };

      parent.children[index] = {
        type: 'mdxJsxFlowElement',
        name: 'JsonViewer',
        attributes: [{ type: 'mdxJsxAttribute', name: 'raw', value: raw }],
        children: [pre],
      };
      return 'skip';
    });
  };
}
