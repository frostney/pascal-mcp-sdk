import type { Metadata } from 'next';
import Link from 'next/link';
import { Download } from 'lucide-react';
import { basePath, benchmarkCsv, benchmarkDate, benchmarkEdition, benchmarksUrl, docsRoute, gitConfig, streamingCsv } from '@/lib/shared';
import { builds, repeats, streamLoads, streamPlan } from './cases';
import { Explorer } from './chart';
import { measurements } from './measurements';
import { streamMeasurements } from './stream-measurements';
import styles from './benchmarks.module.css';

export const metadata: Metadata = {
  title: 'MCP server benchmarks',
  description:
    `Compare Pascal MCP SDK ${benchmarkEdition} on two Free Pascal builds with TypeScript, Python, Go and Rust. Explore startup, tool calls, HTTP, streaming and memory on macOS and Linux.`,
  alternates: { canonical: benchmarksUrl },
};

export default function BenchmarksPage() {
  const results = { ...measurements(), ...streamMeasurements() };
  const loads = new Intl.ListFormat('en', { type: 'disjunction' });
  const source = `https://github.com/${gitConfig.user}/${gitConfig.repo}/tree/${benchmarkEdition}`;
  return (
    <div className={styles.page}>
      <p className={styles.edition}>Pascal MCP SDK {benchmarkEdition} · {benchmarkDate}</p>
      <h1>MCP server benchmarks</h1>
      <div className={styles.intro}>
        <p>
          Compare two Free Pascal builds with TypeScript, Python, Go and Rust.
          All six used the same client and inputs on each machine.{' '}
          <a href={`https://github.com/${gitConfig.user}/${gitConfig.repo}/tree/${gitConfig.branch}/tools/benchmarks`}>
            Run the benchmarks
          </a>{' '}locally.
        </p>
        <div className={styles.downloads}>
          <a href={`${basePath}${benchmarkCsv}`} download>
            <Download size={16} aria-hidden="true" /> <span className="sr-only">Download </span>Standard runs (CSV)
          </a>
          <a href={`${basePath}${streamingCsv}`} download>
            <Download size={16} aria-hidden="true" /> <span className="sr-only">Download </span>Streaming runs (CSV)
          </a>
        </div>
      </div>
      <Explorer results={results} />
      <section className={styles.methods} aria-labelledby="method">
        <h2 id="method">How to read the results</h2>
        <p>
          On both machines Rust returned the large PNG fastest. Both Pascal builds
          used less peak memory than any of the other servers for that call.
          In <strong>Tool calls</strong>, choose <strong>Large PNG</strong>, then switch
          to <strong>Memory</strong> to compare.
        </p>
        <p>
          Compare builds on one machine at a time. Timings include the application and transport.
          Both machines had other work running, especially the Linux host. Hardware and operating
          systems differ, so the results cannot isolate an OS effect. Treat small differences
          cautiously when ranges overlap.
        </p>
        <details>
          <summary>What ran on each machine?</summary>
          <p>
            All six servers used MCP 2026-07-28. A native Go client checked discovery, tool
            schemas, valid calls, expected errors and image bytes over stdio and local HTTP
            before timing. It checked responses throughout the run.
          </p>
          <p>
            Pascal used <a href={source}>SDK {benchmarkEdition}</a> with {builds.pascal324[1]}
            {' '}and <a href="https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18">{builds.pascal331[1]}</a>,
            both compiled with
            {' '}<code>-O3 -dPRODUCTION -CX -XX -Xs</code>. We kept <code>-O3</code> to match
            earlier measurements. The SDK <Link href={`${docsRoute}/guides/shipping`}>shipping guide</Link> uses <code>-O4</code>.
          </p>
          <p>
            The other servers used TypeScript {builds.typescript[1]} on Node.js 26.13.0,
            Python {builds.python[1]} on Python 3.13.18, Go {builds.go[1]} with Go 1.27.5
            and {builds.rust[1]} with Rust 1.100.1 in release mode.
          </p>
          <p>
            Python ran synchronous tools on worker threads in the standard suite.
            The streaming suite used async handlers on the event loop.
            The Python runs disabled bytecode cache writes. Startup includes compiling
            uncached imports. A server with precompiled dependencies can start faster.
          </p>
          <p>
            The TypeScript HTTP handler reused server instances. The Rust handler checked
            inputs and outputs itself. The recording and image workloads used synthetic data
            in memory. Image calls encoded existing PNGs without capturing a real screen.
          </p>
        </details>
        <details>
          <summary>How many runs and calls?</summary>
          <p>
            Each CSV row represents a new server process. We rotated the build order.
            Startup measures a single launch through the first greeting, including discovery
            and the tool list. Files could already be in the operating system cache.
          </p>
          <p>
            Tool calls used {repeats} processes per build and workload. Each process handled
            1,000 greetings or searches, 250 recording analyses, 150 medium images,
            60 large images or 50 three-call sequences after warmup. Sequence time adds
            the three round trips. All warm stdio tests loaded the seven tools and fixtures.
          </p>
          <p>
            Memory figures cover the server process. For standard runs we measured resident size after
            the first greeting for startup and after discovery and listing for repeated
            calls. The two operating systems account for memory differently. On Linux
            some live readings exceeded the peak reported at exit. We show the largest
            observed value and include both readings in the CSV for repeated calls.
          </p>
          <p>
            For repeated calls, we sorted successful timings in each run and used the
            observation at zero-based index <code>floor(p × (n − 1))</code> for percentile
            {' '}<code>p</code>. The dot shows the median of the {repeats} run values.
            For launch measurements it shows the median across all launches. We average the two middle values for
            an even number of runs.
          </p>
        </details>
        <details>
          <summary>How did the HTTP tests work?</summary>
          <p>
            The client and server ran on the same machine over loopback HTTP without TLS.
            Each HTTP load run kept the selected number of clients busy for a fixed batch
            of 5,000 greetings, 3,000 searches, 1,000 recording analyses or 500 image calls.
            Warmup added 10% before timing. We discarded incomplete HTTP runs when the
            macOS client ran out of ports. Both machines then used equal batches.
            On macOS we also spaced out batches to let client ports free up.
          </p>
          <p>
            Each build ran {repeats} batches per setting. Throughput divides successful calls
            by elapsed time including the last replies. These short batches measure bursts.
            The client also spends time checking each reply between requests.
          </p>
          <p>
            HTTP latency used a one-second warmup followed by five seconds at 200 or
            1,000 scheduled greetings per second, with up to 128 requests in flight.
            The chart measures from the actual request to the full reply. The CSV also
            reports scheduling delay and time from the scheduled start at the 99th percentile.
            Failed requests count separately and never enter latency percentiles.
          </p>
        </details>
        <details>
          <summary>How did we measure streaming?</summary>
          <p>
            Each tool call used a new loopback HTTP connection. The server sent
            {' '}<a href="https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http">server-sent events</a> (SSE).
            The client timed complete progress messages and checked their order, token, count and final reply.
            Each build ran {repeats} times per setting after a greeting and a short progress call.
          </p>
          <p>
            In each of {streamPlan.paced.calls} paced calls the handler sent {streamPlan.paced.updates} updates
            with a {streamPlan.pauseMs} ms pause after each.
            Time to first progress includes connecting. Gaps measure time between arrivals
            and include timer and scheduling delays on both sides.
          </p>
          <p>
            For throughput, {loads.format(streamLoads('burst'))} clients shared {streamPlan.burst.calls} calls, each sending {streamPlan.burst.updates} updates
            without a pause. For the greeting test, the client scheduled {streamPlan.mixed.greetings} calls
            at {streamPlan.mixed.ratePerSecond} per second with {loads.format(streamLoads('mixed'))} streams open. Each stream sent {streamPlan.mixed.updates} updates
            with {streamPlan.pauseMs} ms pauses. Greeting latency starts at the actual send.
          </p>
          <p>
            For cancellation the tool paused {streamPlan.pauseMs} ms after each update.
            The client closed {streamPlan.cancel.calls} responses after update {streamPlan.cancel.closeAfter}.
            Each handler reported its exit through a separate pipe. The timer includes
            delivery of the exit message. A handler that checks cancellation between updates
            may finish later than one whose sleep can be interrupted. The test measures
            handler exit. It cannot tell when the OS freed the socket or memory.
          </p>
        </details>
        <details>
          <summary>How do I use the CSVs?</summary>
          <p>
            For <strong>streaming</strong>, group rows by platform, build, scenario and clients.
            In <code>paced</code> and <code>burst</code>, <code>p50_ms</code> measures median stream duration.
            Paced runs also report first-event times and gaps. <code>bunched</code> counts gaps under {streamPlan.paced.bunchedMs} ms,
            and <code>late</code> counts gaps over {streamPlan.paced.lateMs} ms. For burst throughput divide <code>events</code> by <code>seconds</code>.
          </p>
          <p>
            In <code>mixed</code>, <code>clients</code> counts open streams. Latency measures greetings,
            with scheduling delay listed separately. In <code>cancel</code>, handlers either saw cancellation
            (<code>cancelled</code>), had delivery interrupted (<code>interrupted</code>) or finished all updates
            (<code>completed</code>). Timing includes all three outcomes.
            Streaming peak memory is the OS high-water mark at process exit, including startup.
          </p>
          <p>
            For <strong>standard runs</strong>, group rows by platform, build, mode, task, connection policy and load.
            The <code>cold</code> test measures launches and <code>warm</code> measures repeated stdio calls.
            Load means concurrent clients in <code>ramp</code> and scheduled calls per second
            in <code>rate</code>. For throughput, divide <code>ok</code> by <code>seconds</code> in
            each row, then take the median.
          </p>
          <p>
            Timings use milliseconds unless marked as seconds. Divide KiB by 1,024 for MiB.
            For startup, <code>peak_kib</code> is the larger of the reading after the
            first greeting and the OS high-water mark at exit.
            For repeated calls, it is the largest of the initial
            reading (<code>rss_kib</code>), the last reading (<code>after_kib</code>) and
            the OS high-water mark (<code>exit_peak_kib</code>).
            For HTTP reuse, divide the sum of <code>reused</code> by the sum of
            {' '}<code>acquisitions</code>. Blank fields do not apply to that test.
          </p>
        </details>
      </section>
    </div>
  );
}
