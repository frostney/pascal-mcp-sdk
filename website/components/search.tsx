'use client';
import {
  SearchDialog,
  SearchDialogClose,
  SearchDialogContent,
  SearchDialogHeader,
  SearchDialogIcon,
  SearchDialogInput,
  SearchDialogList,
  SearchDialogOverlay,
  type SearchItemType,
  type SharedProps,
} from 'fumadocs-ui/components/dialog/search';
import { useDocsSearch } from 'fumadocs-core/search/client';
import { staticClient } from 'fumadocs-core/search/client/orama-static';
import { useI18n } from 'fumadocs-ui/contexts/i18n';
import { useCallback } from 'react';
import { CHOICE_TABS_SYNC_HASH_EVENT } from '@/components/choice-tabs';
import { basePath } from '@/lib/shared';

function normalizePath(pathname: string): string {
  return pathname.endsWith('/') ? pathname : `${pathname}/`;
}

export default function DefaultSearchDialog(props: SharedProps) {
  const { locale } = useI18n(); // (optional) for i18n
  const { search, setSearch, query } = useDocsSearch({
    client: staticClient({
      locale,
      // The default resolves against the site root; the exported
      // index lives under the GitHub Pages base path.
      from: `${basePath}/api/search`,
    }),
  });

  // SearchDialogList navigates with Next's router.push(), which updates
  // location.hash asynchronously via history.pushState without firing
  // hashchange on same-page jumps. Pass the selected item's hash directly
  // so ChoiceTabs activates and syncs the target panel immediately.
  const handleSelect = useCallback((item: SearchItemType) => {
    if (item.type === 'action' || item.external || !item.url.includes('#')) return;
    const [rawPath, rawHash] = item.url.split('#');
    if (!rawHash) return;
    const targetPath = normalizePath(
      rawPath.startsWith(basePath) ? rawPath : `${basePath}${rawPath}`,
    );
    if (targetPath === normalizePath(window.location.pathname)) {
      window.dispatchEvent(
        new CustomEvent(CHOICE_TABS_SYNC_HASH_EVENT, { detail: { hash: `#${rawHash}` } }),
      );
    }
  }, []);

  return (
    <SearchDialog
      search={search}
      onSearchChange={setSearch}
      isLoading={query.isLoading}
      onSelect={handleSelect}
      {...props}
    >
      <SearchDialogOverlay />
      <SearchDialogContent>
        <SearchDialogHeader>
          <SearchDialogIcon />
          <SearchDialogInput />
          <SearchDialogClose />
        </SearchDialogHeader>
        <SearchDialogList items={query.data !== 'empty' ? query.data : null} />
      </SearchDialogContent>
    </SearchDialog>
  );
}
