'use client';

// Accessible synchronized and independent choice tabs for docs pages.
// One page-level <ChoiceTabsProvider> owns state, history/URL anchor sync,
// and page event listeners (no global mutable stores or duplicate listeners).
// Inactive panels stay mounted and use CSS display:none (no aria-hidden) so
// heading anchors, TOC, search, and @media (scripting: none) remain accessible.
import { Bot, Code2, Layers, Orbit, Package, Terminal, Wrench } from 'lucide-react';
import {
  type ComponentType,
  createContext,
  type KeyboardEvent,
  type ReactNode,
  useCallback,
  useContext,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { cn } from '@/lib/cn';

export interface ChoiceTabItem {
  value: string;
  label: string;
  icon: string;
  anchorId: string;
}

type AnchorMap = Record<string, { groupKey: string; value: string }>;

const ICONS: Record<string, ComponentType<{ className?: string; 'aria-hidden'?: boolean }>> = {
  package: Package,
  wrench: Wrench,
  terminal: Terminal,
  code: Code2,
  bot: Bot,
  orbit: Orbit,
  layers: Layers,
};

export const CHOICE_TABS_SYNC_HASH_EVENT = 'choice-tabs:sync-hash';

const ChoiceTabsPageContext = createContext<{
  values: Record<string, string>;
  select: (groupKey: string, value: string, anchorId?: string) => void;
} | null>(null);
const ChoiceTabsGroupContext = createContext<{ activeValue: string; baseId: string } | null>(null);

function parseJson<T>(raw: string, fallback: T): T {
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

function readHistoryChoices(
  defaults: Record<string, string>,
  validByGroup: Map<string, Set<string>>,
): Record<string, string> {
  const next = { ...defaults };
  if (typeof window === 'undefined') return next;
  const saved = (window.history.state as { __choiceTabs?: unknown } | null)?.__choiceTabs;
  if (!saved || typeof saved !== 'object') return next;
  for (const [key, val] of Object.entries(saved as Record<string, unknown>)) {
    if (typeof val === 'string' && validByGroup.get(key)?.has(val)) {
      next[key] = val;
    }
  }
  return next;
}

function writeHistoryState(choices: Record<string, string>, anchorId?: string) {
  if (typeof window === 'undefined') return;
  try {
    const prev =
      window.history.state && typeof window.history.state === 'object'
        ? (window.history.state as Record<string, unknown>)
        : {};
    const url = anchorId
      ? `${window.location.pathname}${window.location.search}#${encodeURIComponent(anchorId)}`
      : undefined;
    window.history.replaceState({ ...prev, __choiceTabs: choices }, '', url);
  } catch {
    // Ignore history write restrictions in constrained browsing contexts.
  }
}

function resolveHashTarget(
  rawHash: string,
  anchors: AnchorMap,
): { groupKey: string; value: string; target: HTMLElement | null } | null {
  const trimmed = rawHash.startsWith('#') ? rawHash.slice(1) : rawHash;
  if (!trimmed || typeof document === 'undefined') return null;
  let hashId = trimmed;
  try {
    hashId = decodeURIComponent(trimmed);
  } catch {
    // Keep raw fragment if percent-decoding fails.
  }

  const target = document.getElementById(hashId);
  if (Object.hasOwn(anchors, hashId)) return { ...anchors[hashId], target };
  const panel = target?.closest<HTMLElement>('[data-choice-group][data-choice-value]');
  const groupKey = panel?.dataset.choiceGroup;
  const value = panel?.dataset.choiceValue;
  return groupKey && value ? { groupKey, value, target } : null;
}

function scrollIntoViewDeferred(target: HTMLElement | null) {
  if (target) window.requestAnimationFrame(() => target.scrollIntoView({ block: 'start' }));
}

const withSlash = (pathname: string) => (pathname.endsWith('/') ? pathname : `${pathname}/`);

export function ChoiceTabsProvider({
  anchors: rawAnchors,
  defaults: rawDefaults,
  children,
}: {
  anchors: string;
  defaults: string;
  children: ReactNode;
}) {
  const anchors = useMemo(() => parseJson<AnchorMap>(rawAnchors, {}), [rawAnchors]);
  const defaults = useMemo(() => parseJson<Record<string, string>>(rawDefaults, {}), [rawDefaults]);
  const validByGroup = useMemo(() => {
    const map = new Map<string, Set<string>>();
    for (const [k, v] of Object.entries(defaults)) map.set(k, new Set([v]));
    for (const { groupKey, value } of Object.values(anchors)) {
      const set = map.get(groupKey) ?? new Set<string>();
      set.add(value);
      map.set(groupKey, set);
    }
    return map;
  }, [anchors, defaults]);

  const [values, setValues] = useState<Record<string, string>>(defaults);
  const valuesRef = useRef<Record<string, string>>(defaults);

  const commit = useCallback((next: Record<string, string>) => {
    valuesRef.current = next;
    setValues(next);
  }, []);

  const select = useCallback(
    (groupKey: string, value: string, anchorId?: string) => {
      if (!validByGroup.get(groupKey)?.has(value)) return;
      const next = { ...valuesRef.current, [groupKey]: value };
      commit(next);
      writeHistoryState(next, anchorId);
    },
    [commit, validByGroup],
  );

  // Restore page-local history state on mount; direct URL hash always wins
  // for its group and reveals/scrolls the linked panel before paint.
  useLayoutEffect(() => {
    const next = readHistoryChoices(defaults, validByGroup);
    const match = resolveHashTarget(window.location.hash, anchors);
    if (match) next[match.groupKey] = match.value;
    commit(next);
    if (match) scrollIntoViewDeferred(match.target);
  }, [anchors, commit, defaults, validByGroup]);

  // Single set of page-level listeners for hash, history, TOC/link clicks, and search.
  useEffect(() => {
    const applyHash = (rawHash: string): boolean => {
      const match = resolveHashTarget(rawHash, anchors);
      if (!match) return false;
      commit({ ...valuesRef.current, [match.groupKey]: match.value });
      scrollIntoViewDeferred(match.target);
      return true;
    };

    const onHashChange = () => {
      applyHash(window.location.hash);
    };
    const onPopState = () => {
      if (!applyHash(window.location.hash)) {
        commit(readHistoryChoices(defaults, validByGroup));
      }
    };
    const onDocumentClick = (event: MouseEvent) => {
      if (event.defaultPrevented || event.button !== 0) return;
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const href = (event.target as Element | null)?.closest?.('a[href]')?.getAttribute('href');
      if (!href || !href.includes('#')) return;
      try {
        const url = new URL(href, window.location.href);
        if (
          url.origin === window.location.origin &&
          withSlash(url.pathname) === withSlash(window.location.pathname)
        ) {
          applyHash(url.hash);
        }
      } catch {
        // Ignore malformed hrefs.
      }
    };
    const onCustomSync = (event: Event) => {
      const hash = (event as CustomEvent<{ hash?: string }>).detail?.hash;
      if (hash) applyHash(hash);
    };

    window.addEventListener('hashchange', onHashChange);
    window.addEventListener('popstate', onPopState);
    window.addEventListener(CHOICE_TABS_SYNC_HASH_EVENT, onCustomSync);
    document.addEventListener('click', onDocumentClick, true);
    return () => {
      window.removeEventListener('hashchange', onHashChange);
      window.removeEventListener('popstate', onPopState);
      window.removeEventListener(CHOICE_TABS_SYNC_HASH_EVENT, onCustomSync);
      document.removeEventListener('click', onDocumentClick, true);
    };
  }, [anchors, commit, defaults, validByGroup]);

  const contextValue = useMemo(() => ({ values, select }), [values, select]);
  return (
    <ChoiceTabsPageContext.Provider value={contextValue}>
      {children}
    </ChoiceTabsPageContext.Provider>
  );
}

export function ChoiceTabs({
  groupKey,
  sync,
  ariaLabel,
  items: rawItems,
  children,
}: {
  groupKey: string;
  sync?: string;
  ariaLabel?: string;
  items: string;
  children: ReactNode;
}) {
  const baseId = useId();
  const pageCtx = useContext(ChoiceTabsPageContext);
  const triggerRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const parsedItems = useMemo(() => parseJson<ChoiceTabItem[]>(rawItems, []), [rawItems]);

  const defaultValue = parsedItems[0]?.value ?? '';
  const [localValue, setLocalValue] = useState(defaultValue);
  const activeValue = pageCtx ? (pageCtx.values[groupKey] ?? defaultValue) : localValue;

  const choose = useCallback(
    (item: ChoiceTabItem) => {
      if (pageCtx) pageCtx.select(groupKey, item.value, item.anchorId);
      else setLocalValue(item.value);
    },
    [groupKey, pageCtx],
  );

  const handleKeyDown = useCallback(
    (event: KeyboardEvent<HTMLButtonElement>, currentIndex: number) => {
      const count = parsedItems.length;
      if (count === 0) return;
      const nextIndex =
        event.key === 'ArrowRight'
          ? (currentIndex + 1) % count
          : event.key === 'ArrowLeft'
            ? (currentIndex - 1 + count) % count
            : event.key === 'Home'
              ? 0
              : event.key === 'End'
                ? count - 1
                : -1;
      if (nextIndex === -1) return;
      event.preventDefault();
      choose(parsedItems[nextIndex]);
      triggerRefs.current[nextIndex]?.focus();
    },
    [choose, parsedItems],
  );

  const groupContext = useMemo(() => ({ activeValue, baseId }), [activeValue, baseId]);

  return (
    <div
      data-choice-tabs={groupKey}
      data-choice-sync={sync === 'true' ? 'true' : 'false'}
      className="choice-tabs my-5 overflow-hidden rounded-xl border border-fd-border bg-fd-card shadow-sm"
    >
      <div
        role="tablist"
        aria-label={ariaLabel ?? 'Options'}
        aria-orientation="horizontal"
        className="choice-tabs-list flex flex-wrap items-center gap-1.5 border-b border-fd-border bg-fd-secondary/50 p-2 sm:px-3 sm:py-2 not-prose"
      >
        {parsedItems.map((item, index) => {
          const Icon = ICONS[item.icon] ?? Terminal;
          const isActive = activeValue === item.value;
          return (
            <button
              key={item.value}
              ref={(el) => {
                triggerRefs.current[index] = el;
              }}
              type="button"
              role="tab"
              id={`${baseId}-tab-${item.value}`}
              aria-selected={isActive}
              aria-controls={`${baseId}-panel-${item.value}`}
              tabIndex={isActive ? 0 : -1}
              data-state={isActive ? 'active' : 'inactive'}
              data-choice-trigger={item.value}
              data-choice-anchor={item.anchorId}
              onClick={() => choose(item)}
              onKeyDown={(event) => handleKeyDown(event, index)}
              className={cn(
                'inline-flex min-h-8 sm:min-h-9 items-center gap-1.5 rounded-lg border px-2.5 py-1.5 text-xs sm:text-sm font-medium transition-colors',
                'focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-indigo-500 focus-visible:ring-offset-1',
                isActive
                  ? 'border-indigo-600 bg-indigo-600/10 text-fd-foreground font-semibold shadow-xs dark:border-indigo-400 dark:bg-indigo-400/15'
                  : 'border-fd-border/60 bg-fd-card/70 text-fd-muted-foreground hover:border-fd-border hover:bg-fd-card hover:text-fd-foreground',
              )}
            >
              <Icon
                className={cn(
                  'size-3.5 sm:size-4 shrink-0',
                  isActive && 'text-indigo-600 dark:text-indigo-400',
                )}
                aria-hidden={true}
              />
              <span>{item.label}</span>
            </button>
          );
        })}
      </div>
      <ChoiceTabsGroupContext.Provider value={groupContext}>
        {children}
      </ChoiceTabsGroupContext.Provider>
    </div>
  );
}

export function ChoiceTab({
  groupKey,
  value,
  anchorId,
  children,
}: {
  groupKey: string;
  value: string;
  anchorId: string;
  children: ReactNode;
}) {
  const ctx = useContext(ChoiceTabsGroupContext);
  const isActive = ctx ? ctx.activeValue === value : true;

  return (
    <div
      role="tabpanel"
      id={ctx ? `${ctx.baseId}-panel-${value}` : undefined}
      aria-labelledby={ctx ? `${ctx.baseId}-tab-${value}` : undefined}
      tabIndex={isActive ? 0 : undefined}
      data-state={isActive ? 'active' : 'inactive'}
      data-hidden={!isActive ? 'true' : undefined}
      data-choice-group={groupKey}
      data-choice-value={value}
      data-choice-anchor={anchorId}
      className="choice-tabs-panel bg-fd-card p-3.5 sm:p-5 outline-none prose-no-margin focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-indigo-500"
    >
      {children}
    </div>
  );
}
