'use client';

import { FrameworkProvider } from 'fumadocs-core/framework';
import { ViewOptionsPopover } from 'fumadocs-ui/layouts/docs/page';
import { useParams, useRouter } from 'next/navigation';

// The Open menu builds external prompts from usePathname(). Next strips
// the project prefix. Scope the canonical URL to this menu so normal
// navigation keeps using the router's paths.
export function PageViewOptions({
  pageUrl,
  ...options
}: {
  pageUrl: string;
  markdownUrl: string;
  githubUrl: string;
}) {
  return (
    <FrameworkProvider usePathname={() => pageUrl} useParams={useParams} useRouter={useRouter}>
      <ViewOptionsPopover {...options} />
    </FrameworkProvider>
  );
}
