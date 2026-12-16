export interface JsonObjectEntry {
  key: string;
  rawKey: string;
  value: JsonNode;
}

export type JsonNode =
  | { type: 'object'; entries: JsonObjectEntry[] }
  | { type: 'array'; items: JsonNode[] }
  | { type: 'string'; value: string; raw: string }
  | { type: 'number'; raw: string }
  | { type: 'boolean'; raw: 'true' | 'false' }
  | { type: 'null'; raw: 'null' };

export type ParsedJsonDocument =
  | { ok: false }
  | { ok: true; mode: 'single'; value: JsonNode }
  | { ok: true; mode: 'stream'; messages: JsonNode[] };

export function parseJsonDocument(raw: string): ParsedJsonDocument;
export function describeJsonMessage(node: JsonNode, index: number): string;
export function collectJsonPaths(
  doc: Extract<ParsedJsonDocument, { ok: true }>,
): { all: string[]; initial: string[] };
