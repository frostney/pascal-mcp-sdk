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
  type SharedProps,
} from 'fumadocs-ui/components/dialog/search';
import { useDocsSearch } from 'fumadocs-core/search/client';
import { staticClient } from 'fumadocs-core/search/client/orama-static';
import { useI18n } from 'fumadocs-ui/contexts/i18n';
import { FrameworkProvider } from 'fumadocs-core/framework';
import { useParams, usePathname, useRouter } from 'next/navigation';
import { basePath } from '@/lib/shared';

// Same-page results behave like the table of contents. Native fragment
// navigation dispatches the history events used to save the tab choices.
function useSearchRouter() {
  const router = useRouter();
  return {
    refresh: router.refresh,
    push(href: string) {
      const to = new URL(href, window.location.href);
      const path = to.pathname.startsWith(basePath) ? to.pathname : basePath + to.pathname;
      if (
        to.hash && to.origin === window.location.origin &&
        path.replace(/\/$/, '') === window.location.pathname.replace(/\/$/, '') &&
        to.search === window.location.search
      ) {
        window.location.assign(to.hash);
        return;
      }
      router.push(href);
    },
  };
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

  return (
    <FrameworkProvider useRouter={useSearchRouter} usePathname={usePathname} useParams={useParams}>
      <SearchDialog
        search={search}
        onSearchChange={setSearch}
        isLoading={query.isLoading}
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
    </FrameworkProvider>
  );
}
