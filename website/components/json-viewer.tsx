'use client';

import {
  Braces,
  Check,
  ChevronDown,
  ChevronRight,
  ChevronsDownUp,
  ChevronsUpDown,
  Code2,
  Copy,
} from 'lucide-react';
import { Fragment, type ReactNode, useCallback, useId, useMemo, useState } from 'react';
import {
  collectJsonPaths,
  describeJsonMessage,
  type JsonNode,
  parseJsonDocument,
} from '@/lib/json-tree.mjs';
import { cn } from '@/lib/cn';

function countSummary(node: Extract<JsonNode, { type: 'object' | 'array' }>): string {
  if (node.type === 'object') {
    const n = node.entries.length;
    return `{ ${n === 1 ? '1 key' : `${n} keys`} }`;
  }
  const n = node.items.length;
  return `[ ${n === 1 ? '1 item' : `${n} items`} ]`;
}

function renderWrappable(text: string): ReactNode {
  const parts = text.split(/([/.])/);
  if (parts.length <= 1) return text;
  const out: ReactNode[] = [];
  for (let i = 0; i < parts.length; i += 2) {
    const seg = parts[i];
    const sep = parts[i + 1];
    if (sep) {
      out.push(
        <Fragment key={i}>
          {seg}
          {sep}
          <wbr />
        </Fragment>,
      );
    } else if (seg) {
      out.push(seg);
    }
  }
  return out;
}

function PrimitiveValue({ node }: { node: Exclude<JsonNode, { type: 'object' | 'array' }> }) {
  switch (node.type) {
    case 'string':
      return <span className="json-value-string">{renderWrappable(node.raw)}</span>;
    case 'number':
      return <span className="json-value-number tabular-nums">{node.raw}</span>;
    case 'boolean':
      return <span className="json-value-boolean font-medium">{node.raw}</span>;
    case 'null':
      return <span className="json-value-null italic">{node.raw}</span>;
  }
}

function JsonNodeView({
  node,
  path,
  expanded,
  onToggle,
  keyLabel,
  arrayIndex,
  isRoot = false,
}: {
  node: JsonNode;
  path: string;
  expanded: ReadonlySet<string>;
  onToggle: (path: string) => void;
  keyLabel?: string;
  arrayIndex?: number;
  isRoot?: boolean;
}) {
  const prefix =
    keyLabel !== undefined ? (
      <>
        <span className="json-key font-medium">{renderWrappable(keyLabel)}</span>
        <span className="text-fd-muted-foreground select-none">: </span>
      </>
    ) : arrayIndex !== undefined ? (
      <span className="text-fd-muted-foreground tabular-nums select-none text-xs mr-1.5">
        [{arrayIndex}]
      </span>
    ) : null;

  if (node.type !== 'object' && node.type !== 'array') {
    return (
      <div className="min-w-0 py-0.5 leading-5 sm:leading-6 break-words">
        {prefix}
        <PrimitiveValue node={node} />
      </div>
    );
  }

  const isEmpty = node.type === 'object' ? node.entries.length === 0 : node.items.length === 0;
  if (isEmpty) {
    return (
      <div className="min-w-0 py-0.5 leading-5 sm:leading-6 break-words">
        {prefix}
        <span className="text-fd-muted-foreground">{node.type === 'object' ? '{}' : '[]'}</span>
      </div>
    );
  }

  const isOpen = expanded.has(path);
  const openToken = node.type === 'object' ? '{' : '[';
  const closeToken = node.type === 'object' ? '}' : ']';
  const toggleLabel = keyLabel
    ? `${isOpen ? 'Collapse' : 'Expand'} ${keyLabel}`
    : arrayIndex !== undefined
      ? `${isOpen ? 'Collapse' : 'Expand'} item ${arrayIndex}`
      : `${isOpen ? 'Collapse' : 'Expand'} ${node.type}`;

  return (
    <div className={cn('min-w-0', !isRoot && 'py-0.5')}>
      <div className="flex items-start gap-1 leading-5 sm:leading-6">
        <button
          type="button"
          onClick={() => onToggle(path)}
          aria-expanded={isOpen}
          aria-label={toggleLabel}
          className="mt-0.5 sm:mt-1 inline-flex size-4 shrink-0 items-center justify-center rounded text-fd-muted-foreground transition-colors hover:bg-fd-accent hover:text-fd-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring"
        >
          {isOpen ? (
            <ChevronDown className="size-3.5" aria-hidden="true" />
          ) : (
            <ChevronRight className="size-3.5" aria-hidden="true" />
          )}
        </button>
        <div className="min-w-0 flex-1 break-words">
          {prefix}
          {isOpen ? (
            <span className="text-fd-muted-foreground select-none">{openToken}</span>
          ) : (
            <button
              type="button"
              onClick={() => onToggle(path)}
              className="inline-flex align-baseline items-center whitespace-nowrap rounded px-1.5 py-0 text-[0.7rem] sm:text-xs text-fd-muted-foreground bg-fd-secondary/80 hover:bg-fd-accent hover:text-fd-foreground transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring"
            >
              {countSummary(node)}
            </button>
          )}
        </div>
      </div>

      {isOpen ? (
        <>
          <div className="min-w-0 ml-1.5 border-l border-fd-border pl-2 sm:ml-2 sm:pl-4">
            {node.type === 'object'
              ? node.entries.map((entry, index) => (
                  <JsonNodeView
                    key={`${path}.p${index}`}
                    node={entry.value}
                    path={`${path}.p${index}`}
                    expanded={expanded}
                    onToggle={onToggle}
                    keyLabel={entry.rawKey}
                  />
                ))
              : node.items.map((item, index) => (
                  <JsonNodeView
                    key={`${path}.i${index}`}
                    node={item}
                    path={`${path}.i${index}`}
                    expanded={expanded}
                    onToggle={onToggle}
                    arrayIndex={index}
                  />
                ))}
          </div>
          <div className="pl-4 sm:pl-5 text-fd-muted-foreground select-none leading-5 sm:leading-6">
            {closeToken}
          </div>
        </>
      ) : null}
    </div>
  );
}

export function JsonViewer({
  raw,
  children,
}: {
  raw: string;
  children?: ReactNode;
}) {
  const parsed = useMemo(() => parseJsonDocument(raw), [raw]);
  const paths = useMemo(
    () => (parsed.ok ? collectJsonPaths(parsed) : { all: [] as string[], initial: [] as string[] }),
    [parsed],
  );
  const [viewMode, setViewMode] = useState<'interactive' | 'raw'>('interactive');
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set(paths.initial));
  const [copied, setCopied] = useState(false);
  const [copyBlocked, setCopyBlocked] = useState(false);
  const regionId = useId();

  const togglePath = useCallback((path: string) => {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(path)) next.delete(path);
      else next.add(path);
      return next;
    });
  }, []);

  const allExpanded = paths.all.length > 0 && paths.all.every((path) => expanded.has(path));

  const toggleAll = useCallback(() => {
    setExpanded(() => (allExpanded ? new Set<string>() : new Set(paths.all)));
  }, [allExpanded, paths.all]);

  const handleCopy = useCallback(async () => {
    try {
      await navigator.clipboard.writeText(raw);
      setCopyBlocked(false);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    } catch {
      setCopied(false);
      setCopyBlocked(true);
      setViewMode('raw');
    }
  }, [raw]);

  if (!parsed.ok) {
    return (
      <figure
        dir="ltr"
        data-json-viewer="fallback"
        className="my-4 overflow-hidden rounded-xl border border-fd-border bg-fd-card shadow-sm not-prose text-sm"
      >
        <div className="overflow-x-auto">
          {children ?? <pre className="p-4 text-[0.8125rem]">{raw}</pre>}
        </div>
      </figure>
    );
  }

  const label =
    parsed.mode === 'stream' ? `JSON · ${parsed.messages.length} messages` : 'JSON';

  return (
    <figure
      dir="ltr"
      data-json-viewer="ready"
      data-json-mode={viewMode}
      aria-labelledby={regionId}
      className="json-viewer my-4 overflow-hidden rounded-xl border border-fd-border bg-fd-card shadow-sm not-prose text-sm"
    >
      <div className="json-viewer-toolbar flex flex-wrap items-center justify-between gap-x-1.5 sm:gap-x-2 gap-y-1.5 border-b border-fd-border bg-fd-secondary/60 px-2 py-1.5 sm:px-3 sm:py-2">
        <span
          id={regionId}
          className="inline-flex min-w-0 items-center gap-1 text-xs font-medium text-fd-muted-foreground"
        >
          <Braces className="hidden min-[360px]:inline size-3.5 shrink-0" aria-hidden="true" />
          <span className="truncate">{label}</span>
        </span>

        <div className="ml-auto flex shrink-0 items-center gap-1 sm:gap-1.5">
          {viewMode === 'interactive' && paths.all.length > 0 ? (
            <button
              type="button"
              onClick={toggleAll}
              aria-label={allExpanded ? 'Collapse all' : 'Expand all'}
              title={allExpanded ? 'Collapse all' : 'Expand all'}
              className="inline-flex h-7 items-center justify-center gap-1 rounded-md border border-fd-border bg-fd-card px-1.5 sm:px-2 text-xs font-medium text-fd-muted-foreground transition-colors hover:bg-fd-accent hover:text-fd-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring"
            >
              {allExpanded ? (
                <>
                  <ChevronsDownUp className="size-3.5 shrink-0" aria-hidden="true" />
                  <span className="hidden sm:inline">Collapse all</span>
                </>
              ) : (
                <>
                  <ChevronsUpDown className="size-3.5 shrink-0" aria-hidden="true" />
                  <span className="hidden sm:inline">Expand all</span>
                </>
              )}
            </button>
          ) : null}

          <div
            role="group"
            aria-label="JSON display mode"
            className="inline-flex h-7 shrink-0 items-center rounded-md border border-fd-border bg-fd-background p-0.5 text-[11px] sm:text-xs"
          >
            <button
              type="button"
              aria-pressed={viewMode === 'interactive'}
              onClick={() => {
                setCopyBlocked(false);
                setViewMode('interactive');
              }}
              className={cn(
                'inline-flex h-6 items-center gap-1 whitespace-nowrap rounded px-1.5 sm:px-2 font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring',
                viewMode === 'interactive'
                  ? 'bg-fd-primary text-fd-primary-foreground shadow-xs'
                  : 'text-fd-muted-foreground hover:text-fd-foreground',
              )}
            >
              <Braces className="hidden sm:inline size-3 shrink-0" aria-hidden="true" />
              <span>Interactive</span>
            </button>
            <button
              type="button"
              aria-pressed={viewMode === 'raw'}
              onClick={() => setViewMode('raw')}
              className={cn(
                'inline-flex h-6 items-center gap-1 whitespace-nowrap rounded px-1.5 sm:px-2 font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring',
                viewMode === 'raw'
                  ? 'bg-fd-primary text-fd-primary-foreground shadow-xs'
                  : 'text-fd-muted-foreground hover:text-fd-foreground',
              )}
            >
              <Code2 className="hidden sm:inline size-3 shrink-0" aria-hidden="true" />
              <span>Raw JSON</span>
            </button>
          </div>

          <button
            type="button"
            onClick={() => void handleCopy()}
            aria-label={copied ? 'Copied raw JSON' : 'Copy raw JSON'}
            title={copied ? 'Copied raw JSON' : 'Copy raw JSON'}
            className="inline-flex h-7 items-center justify-center gap-1 rounded-md border border-fd-border bg-fd-card px-1.5 sm:px-2 text-xs font-medium text-fd-muted-foreground transition-colors hover:bg-fd-accent hover:text-fd-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-fd-ring"
          >
            {copied ? (
              <>
                <Check
                  className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400"
                  aria-hidden="true"
                />
                <span className="hidden sm:inline">Copied</span>
              </>
            ) : (
              <>
                <Copy className="size-3.5 shrink-0" aria-hidden="true" />
                <span className="hidden sm:inline">Copy</span>
              </>
            )}
          </button>
        </div>
      </div>

      <div
        className="json-viewer-tree font-mono text-xs sm:text-[0.8125rem] max-h-[600px] overflow-y-auto overflow-x-hidden px-2.5 py-2.5 sm:px-4 sm:py-3"
        data-hidden={viewMode !== 'interactive' ? 'true' : undefined}
      >
        {parsed.mode === 'single' ? (
          <JsonNodeView
            node={parsed.value}
            path="root"
            expanded={expanded}
            onToggle={togglePath}
            isRoot
          />
        ) : (
          <div className="space-y-2.5 sm:space-y-3">
            {parsed.messages.map((message, index) => (
              <div
                key={`m${index}`}
                className="min-w-0 rounded-lg border border-fd-border/80 bg-fd-secondary/30 px-2 py-2 sm:px-3 sm:py-2"
              >
                <div className="mb-1 text-xs font-sans font-medium text-fd-muted-foreground [overflow-wrap:anywhere]">
                  {describeJsonMessage(message, index)}
                </div>
                <JsonNodeView
                  node={message}
                  path={`m${index}`}
                  expanded={expanded}
                  onToggle={togglePath}
                  isRoot
                />
              </div>
            ))}
          </div>
        )}
      </div>

      {copyBlocked && (
        <div role="status" className="px-4 pt-3 text-sm">
          Clipboard access is unavailable. Select and copy the JSON below.
        </div>
      )}
      <div
        className="json-viewer-raw overflow-x-auto max-h-[600px] overflow-y-auto fd-scroll-container"
        data-hidden={viewMode !== 'raw' ? 'true' : undefined}
      >
        {children ?? (
          <pre className="px-4 py-3.5 font-mono text-[0.8125rem] leading-6">
            <code>{raw}</code>
          </pre>
        )}
      </div>
    </figure>
  );
}
