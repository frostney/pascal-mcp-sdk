'use client';

// Self-hosted asciinema player (Apache-2.0; no CDN — the bundle ships
// with the site, the .cast files are committed real recordings under
// docs/casts/, synced into public/docs-casts/). Client-only: the
// player touches window/DOM, so it mounts in useEffect — which never
// runs during the static export — and disposes on unmount (required
// for React StrictMode double-mounting).
//
// Because the player arrives after the page has rendered, its box is
// reserved from the start: `cols` and `rows`, the recording's terminal
// size read from its header at build time, size .terminal-cast-screen
// in app/global.css, and the player fits itself into that box
// (`fit: 'both'`). Nothing on the page moves when it appears.
import { type CSSProperties, useEffect, useRef } from 'react';
import 'asciinema-player/dist/bundle/asciinema-player.css';
import { basePath } from '@/lib/shared';

// The player's licences (asciinema-player and the Solid runtime it
// bundles), written into the export by scripts/sync-docs-assets.mjs.
const playerLicense = `${basePath}/licenses/terminal-player.txt`;

export function TerminalCast({
  src,
  label,
  cols,
  rows,
}: {
  src: string;
  label?: string;
  cols: number;
  rows: number;
}) {
  const containerRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const container = containerRef.current;
    if (!container) return;
    let player: { dispose(): void } | undefined;
    let cancelled = false;
    void import('asciinema-player').then((AsciinemaPlayer) => {
      if (cancelled || !container) return;
      player = AsciinemaPlayer.create(src, container, {
        theme: 'pascal-mcp-sdk',
        terminalFontFamily:
          "ui-monospace, SFMono-Regular, Menlo, Consolas, 'Liberation Mono', monospace",
        fit: 'both',
        idleTimeLimit: 2,
        poster: 'npt:0:2',
      }) as { dispose(): void };
    });
    return () => {
      cancelled = true;
      player?.dispose();
    };
  }, [src]);

  return (
    <figure className="terminal-cast" aria-label={label ?? 'Terminal session'}>
      <div
        ref={containerRef}
        className="terminal-cast-screen"
        style={{ '--cast-cols': cols, '--cast-rows': rows } as CSSProperties}
      />
      {label ? (
        <figcaption className="text-center text-xs text-fd-muted-foreground mt-1">
          {label} —{' '}
          <a href={src} className="underline">
            .cast file
          </a>
          {' · '}
          <a href={playerLicense} className="underline">
            player licences
          </a>
        </figcaption>
      ) : null}
    </figure>
  );
}
