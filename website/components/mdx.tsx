import { Pre } from 'fumadocs-ui/components/codeblock';
import defaultMdxComponents from 'fumadocs-ui/mdx';
import type { MDXComponents } from 'mdx/types';
import type { ComponentProps } from 'react';
import { cn } from '@/lib/cn';
import { ChoiceTab, ChoiceTabs, ChoiceTabsProvider } from './choice-tabs';
import { JsonViewer } from './json-viewer';
import { TerminalCast } from './terminal-cast';

type RawPreProps = ComponentProps<'pre'> & {
  'data-json-raw-pre'?: string;
  icon?: unknown;
  allowCopy?: unknown;
  keepBackground?: unknown;
};

function MdxPre({
  'data-json-raw-pre': isJsonRaw,
  icon,
  allowCopy,
  keepBackground,
  className,
  ...props
}: RawPreProps) {
  if (isJsonRaw) {
    return (
      <Pre
        {...props}
        className={cn('px-4 py-3.5 text-[0.8125rem] leading-6', className)}
      />
    );
  }
  return defaultMdxComponents.pre({
    className,
    ...(icon !== undefined ? { icon } : {}),
    ...(allowCopy !== undefined ? { allowCopy } : {}),
    ...(keepBackground !== undefined ? { keepBackground } : {}),
    ...props,
  } as ComponentProps<'pre'>);
}

export function getMDXComponents(components?: MDXComponents) {
  return {
    ...defaultMdxComponents,
    pre: MdxPre,
    // Injected by remark-casts for links to docs/casts/*.cast.
    TerminalCast,
    // Injected by rehype-json-viewer for valid fenced json examples.
    JsonViewer,
    // Injected by rehype-quick-start-tabs for Quick Start choice groups.
    ChoiceTabsProvider,
    ChoiceTabs,
    ChoiceTab,
    ...components,
  } satisfies MDXComponents;
}

export const useMDXComponents = getMDXComponents;

declare global {
  type MDXProvidedComponents = ReturnType<typeof getMDXComponents>;
}
