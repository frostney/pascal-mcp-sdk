import { pageTitle, source } from '@/lib/source';
import { createFromSource } from 'fumadocs-core/search/server';
import {
  defaultStringifier,
  remarkStructureDefaultOptions,
  structure,
  type StructureOptions,
} from 'fumadocs-core/mdx-plugins/remark-structure';

export const revalidate = false;

// A whole code fence gets clipped in the search dialog. Index each Pascal
// routine separately under its heading, keeping ordinary prose unchanged.
const stringify = defaultStringifier({});
const referenceOptions: StructureOptions = {
  types: [...remarkStructureDefaultOptions.types, 'code'],
  stringify(node, ctx) {
    if (node.type !== 'code') return stringify.call(this, node, ctx);
    if (node.lang !== 'pascal') return '';
    const names = new Set<string>();
    // A declaration can include the owner, e.g. TMCPSession.SetCancellationPoll.
    const declaration = /^\s*(?:function|procedure)\s+(?:[A-Za-z_]\w*\.)*([A-Za-z_]\w*)\b/gm;
    for (const [, name] of node.value.matchAll(declaration)) {
      names.add(name);
    }
    for (const name of names) ctx.addContent({ heading: undefined, content: '`' + name + '`' });
    return '';
  },
};

// The docs come straight from the repository's Markdown files.
export const { staticGET: GET } = createFromSource(source, {
  // https://docs.orama.com/docs/orama-js/supported-languages
  language: 'english',
  buildIndex: async (page) => ({
    title: pageTitle(page),
    description: page.data.description,
    url: page.url,
    id: page.url,
    structuredData: structure(
      await page.data.getText('processed'),
      [],
      page.url.startsWith('/docs/reference/') ? referenceOptions : undefined,
    ),
  }),
});
