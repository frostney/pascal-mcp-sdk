import Link from 'next/link';
import type { Metadata } from 'next';
import { codeToHtml } from 'shiki';
import { LogoMark } from '@/components/logo';
import { TerminalCast } from '@/components/terminal-cast';
import { castSize, docsCast } from '@/lib/remark-casts.mjs';
import { basePath, benchmarksRoute, gitConfig, siteUrl } from '@/lib/shared';

export const metadata: Metadata = {
  title: { absolute: 'pascal-mcp-sdk — Build an MCP server in Pascal' },
  description:
    'Write a tool in Free Pascal and call it from Claude Code, Codex, Grok Bot, Antigravity or T3 Code. Start with lwpt or plain FPC.',
  alternates: { canonical: `${siteUrl}/` },
};

const QUICK_START = `Server.RegisterTool('greet', 'Greet someone by name',
  ObjectSchema.AddString('name', 'Who to greet'), Greet);
RunMCPStdioServer(Server);`;

// The visible questions also supply the FAQPage structured data.
const FAQ = [
  {
    q: 'What do I need to ship?',
    a: 'A native executable for each target platform. The SDK uses only packages included with Free Pascal and runs on Linux, macOS and Windows.',
  },
  {
    q: 'Which transport should I use?',
    a: 'Start with stdio when a client can launch your program. Use Streamable HTTP when you host it yourself. Provide TLS and authentication at the proxy.',
  },
  {
    q: 'Which MCP versions work?',
    a: 'Both transports support 2026-07-28. Stdio also accepts the classic initialize handshake for 2024-11-05, 2025-06-18 and 2025-11-25.',
  },
];

function jsonLd() {
  return {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'SoftwareApplication',
        name: 'pascal-mcp-sdk',
        alternateName: 'FreePascal MCP server library',
        description:
          'A Model Context Protocol server library for Free Pascal.',
        // The URL the home page is served at (with the trailing slash).
        url: `${siteUrl}/`,
        applicationCategory: 'DeveloperApplication',
        operatingSystem: 'Linux, macOS, Windows',
        license: 'https://opensource.org/license/mit',
        codeRepository: `https://github.com/${gitConfig.user}/${gitConfig.repo}`,
        sameAs: [`https://github.com/${gitConfig.user}/${gitConfig.repo}`],
        programmingLanguage: 'Pascal',
        offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
      },
      {
        '@type': 'FAQPage',
        mainEntity: FAQ.map(({ q, a }) => ({
          '@type': 'Question',
          name: q,
          acceptedAnswer: { '@type': 'Answer', text: a },
        })),
      },
    ],
  };
}

export default async function HomePage() {
  const github = `https://github.com/${gitConfig.user}/${gitConfig.repo}`;
  const quickStartHtml = await codeToHtml(QUICK_START, {
    lang: 'pascal',
    themes: { light: 'github-light', dark: 'github-dark' },
    defaultColor: false,
  });
  return (
    <div className="flex flex-col items-center px-4 py-12 gap-10">
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd()) }}
      />
      <section className="flex flex-col items-center text-center gap-5 max-w-2xl">
        <div className="text-fd-primary">
          <LogoMark size={72} />
        </div>
        <h1 className="text-4xl font-bold text-balance">Build an MCP server in Pascal</h1>
        <p className="text-lg text-fd-muted-foreground text-balance">
          Write a tool in Free Pascal and call it from Claude Code, Codex,
          Grok Bot, Antigravity or T3 Code.
        </p>
        <div className="flex flex-wrap justify-center gap-3">
          <Link
            href="/docs/guides/quick-start"
            className="rounded-full bg-fd-primary px-5 py-2.5 font-medium text-fd-primary-foreground"
          >
            Build your first server
          </Link>
          <Link href="/docs" className="rounded-full border px-5 py-2.5 font-medium">
            Documentation
          </Link>
          <Link href={benchmarksRoute} className="rounded-full border px-5 py-2.5 font-medium">
            Benchmarks
          </Link>
          <a
            href={github}
            className="rounded-full border px-5 py-2.5 font-medium"
          >
            GitHub
          </a>
        </div>
      </section>

      <section className="w-full max-w-2xl">
        <h2 className="text-xl font-semibold mb-3 text-center">
          Give your client a greeting tool
        </h2>
        <div
          className="landing-code rounded-lg border text-left text-sm overflow-x-auto [&>pre]:p-4 [&>pre]:m-0 [&>pre]:bg-transparent"
          dangerouslySetInnerHTML={{ __html: quickStartHtml }}
        />
        <p className="mt-3 text-sm text-fd-muted-foreground">
          The SDK checks the required <code>name</code> argument before calling{' '}
          <code>Greet</code>.{' '}
          <Link href="/docs/guides/quick-start#write-your-own-server" className="underline">
            See the complete program
          </Link>
        </p>
        <TerminalCast
          src={`${basePath}/docs-casts/hero.cast`}
          {...castSize(docsCast('hero.cast'))}
          label="Compile the Quick Start server and call greet to get Hello, Ada!"
        />
      </section>

      <section className="w-full max-w-2xl">
        <h2 className="text-xl font-semibold mb-3 text-center">Install the SDK</h2>
        <div className="rounded-lg border bg-fd-card p-4 text-sm flex flex-col gap-3">
          <p>
            SDK 6.0.0 supports FPC 3.2.2, 3.2.4 and{' '}
            <a
              href="https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18"
              className="underline"
            >
              3.3.1 build 18 from fpc-toolchain
            </a>
            .
          </p>
          <p>
            Add the SDK to an existing lwpt project.{' '}
            Upgrading from{' '}
            <Link href="/docs/guides/shipping#upgrading-from-5x" className="underline">SDK 5.x</Link>
            {' '}or{' '}
            <Link href="/docs/guides/shipping#upgrading-from-4x" className="underline">SDK 4.x</Link>?
          </p>
          <code className="rounded bg-fd-muted p-2">
            lwpt add{' '}
            <span className="inline-block max-w-full [overflow-wrap:anywhere]">
              {gitConfig.user}/{gitConfig.repo}@^6.0
            </span>
          </code>
          <Link href="/docs/guides/quick-start#get-the-library" className="underline">
            Start from an empty folder with lwpt or plain FPC
          </Link>
        </div>
      </section>

      <section className="w-full max-w-2xl">
        <h2 className="text-xl font-semibold mb-3 text-center">
          Frequently asked questions
        </h2>
        <div className="flex flex-col gap-4">
          {FAQ.map(({ q, a }) => (
            <details key={q} className="rounded-lg border bg-fd-card p-4 text-sm">
              <summary className="font-medium cursor-pointer">{q}</summary>
              <p className="mt-2 text-fd-muted-foreground">{a}</p>
            </details>
          ))}
        </div>
        <p className="mt-4 text-sm text-center">
          <Link href="/docs/reference/protocol-coverage" className="underline">Protocol coverage</Link>
          {' · '}
          <Link href="/docs/guides/deployment" className="underline">Deploy over HTTPS</Link>
        </p>
      </section>

      <footer className="w-full max-w-2xl border-t pt-6 text-center text-xs text-fd-muted-foreground">
        pascal-mcp-sdk is a community SDK for the Model Context
        Protocol and is not affiliated with or endorsed by the MCP
        project. Model Context Protocol and MCP are trademarks of LF
        Projects, LLC.
      </footer>
    </div>
  );
}
