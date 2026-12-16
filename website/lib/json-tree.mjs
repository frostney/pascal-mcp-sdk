// Standard JSON and line-delimited JSON (JSONL) tree builder for
// documentation examples.
//
// Validates syntax with native JSON.parse, then performs a minimal token
// walk over the validated input so source literals (large integers, -0,
// trailing decimal zeros, scientific notation, raw strings, and duplicate
// keys) are preserved verbatim without inventing or rounding data.
// Unsupported, malformed, or overly deep inputs return `{ ok: false }` so
// callers fall back to the original raw code block.

const MAX_DEPTH = 64;
const JSON_TOKEN_RE =
  /"(?:\\.|[^"\\])*"|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null|[{}\[\]:,]/g;

function parseSingle(input) {
  try {
    JSON.parse(input);
  } catch {
    return null;
  }

  const tokens = input.match(JSON_TOKEN_RE);
  if (!tokens) return null;
  let pos = 0;

  function readValue(depth) {
    if (depth > MAX_DEPTH || pos >= tokens.length) return null;
    const tok = tokens[pos++];

    if (tok === '{') {
      const entries = [];
      if (tokens[pos] === '}') {
        pos += 1;
        return { type: 'object', entries };
      }
      while (pos < tokens.length) {
        const rawKey = tokens[pos++];
        pos += 1; // ':'
        const value = readValue(depth + 1);
        if (!value) return null;
        entries.push({ key: JSON.parse(rawKey), rawKey, value });
        const sep = tokens[pos++];
        if (sep === '}') return { type: 'object', entries };
      }
      return null;
    }

    if (tok === '[') {
      const items = [];
      if (tokens[pos] === ']') {
        pos += 1;
        return { type: 'array', items };
      }
      while (pos < tokens.length) {
        const value = readValue(depth + 1);
        if (!value) return null;
        items.push(value);
        const sep = tokens[pos++];
        if (sep === ']') return { type: 'array', items };
      }
      return null;
    }

    if (tok[0] === '"') return { type: 'string', value: JSON.parse(tok), raw: tok };
    if (tok === 'true' || tok === 'false') return { type: 'boolean', raw: tok };
    if (tok === 'null') return { type: 'null', raw: 'null' };
    return { type: 'number', raw: tok };
  }

  const node = readValue(0);
  return node && pos === tokens.length ? node : null;
}

/**
 * Parse a standard JSON value or multi-line JSONL stream while preserving
 * exact source literals.
 */
export function parseJsonDocument(raw) {
  if (typeof raw !== 'string' || raw.trim().length === 0) {
    return { ok: false };
  }

  const single = parseSingle(raw);
  if (single) {
    return { ok: true, mode: 'single', value: single };
  }

  const lines = raw
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter((line) => line.length > 0);
  if (lines.length < 2) {
    return { ok: false };
  }

  const messages = [];
  for (const line of lines) {
    const parsed = parseSingle(line);
    if (!parsed) return { ok: false };
    messages.push(parsed);
  }
  return { ok: true, mode: 'stream', messages };
}

/**
 * Short label for one message in a JSONL stream (e.g. JSON-RPC method or
 * response id) without mutating the underlying data.
 */
export function describeJsonMessage(node, index) {
  const number = `#${index + 1}`;
  if (node.type !== 'object') return `Message ${number}`;

  const findProp = (name) => node.entries.find((entry) => entry.key === name)?.value;
  const method = findProp('method');
  const id = findProp('id');
  const idBadge = id ? ` (id ${id.type === 'string' ? id.value : id.raw ?? '…'})` : '';

  if (method?.type === 'string') return `${number} · ${method.value}${idBadge}`;
  if (findProp('error')) return `${number} · error${idBadge}`;
  if (findProp('result')) return `${number} · response${idBadge}`;
  return `Message ${number}`;
}

/**
 * Collect every collapsible node path in a parsed document along with the
 * shallow subset expanded by default.
 */
export function collectJsonPaths(doc) {
  const all = [];
  const initial = [];

  function walk(node, path, depth, defaultMaxDepth) {
    if (node.type === 'object' && node.entries.length > 0) {
      all.push(path);
      if (depth < defaultMaxDepth) initial.push(path);
      node.entries.forEach((entry, index) => {
        walk(entry.value, `${path}.p${index}`, depth + 1, defaultMaxDepth);
      });
    } else if (node.type === 'array' && node.items.length > 0) {
      all.push(path);
      if (depth < defaultMaxDepth) initial.push(path);
      node.items.forEach((item, index) => {
        walk(item, `${path}.i${index}`, depth + 1, defaultMaxDepth);
      });
    }
  }

  if (doc.mode === 'single') {
    walk(doc.value, 'root', 0, 3);
  } else {
    doc.messages.forEach((message, index) => {
      walk(message, `m${index}`, 0, 2);
    });
  }

  return { all, initial };
}
