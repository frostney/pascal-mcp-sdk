import http from 'node:http';
import { setTimeout as wait } from 'node:timers/promises';
import { createMcpHandler, McpServer, preloadSchemas } from '@modelcontextprotocol/server';
import { localhostHostValidation, localhostOriginValidation, toNodeHandler } from '@modelcontextprotocol/node';
import * as z from 'zod/v4';

const text = (value) => ({ content: [{ type: 'text', text: value }] });
const idle = [];
const pooled = new WeakSet();
const greet = z.object({ name: z.string() });
const progress = z.object({ count: z.int(), pause: z.int(), trial: z.int() });

async function stream({ count, pause, trial }, { mcpReq }) {
  let outcome = 'interrupted';
  try {
    for (let progress = 1; progress <= count; progress++) {
      mcpReq.signal.throwIfAborted();
      await mcpReq.notify({
        method: 'notifications/progress',
        params: { progressToken: mcpReq._meta.progressToken, progress, total: count, message: 'tick' }
      });
      if (pause) await wait(pause, undefined, { signal: mcpReq.signal });
    }
    outcome = 'completed';
    return text('done');
  } finally {
    if (trial) console.log('exit', trial, mcpReq.signal.aborted ? 'cancelled' : outcome);
  }
}

// Use the same bounded idle pool as the non-streaming HTTP benchmark.
function factory() {
  while (idle.length) {
    const candidate = idle.pop();
    pooled.delete(candidate);
    if (!candidate.server.transport) return candidate;
  }
  const instance = new McpServer({ name: 'stream', version: '1' });
  instance.registerTool('greet', { description: 'Greet a person', inputSchema: greet },
    async ({name}) => text('Hello, ' + name + '!'));
  instance.registerTool('progress', { description: 'Send progress updates', inputSchema: progress }, stream);
  instance.server.onclose = () => {
    if (!instance.server.transport && idle.length < 128 && !pooled.has(instance)) {
      pooled.add(instance);
      idle.push(instance);
    }
  };
  return instance;
}

preloadSchemas();
const serve = toNodeHandler(createMcpHandler(factory, { legacy: 'reject' }));
const host = localhostHostValidation();
const origin = localhostOriginValidation();
http.createServer((req, res) => {
  if (req.url === '/mcp' && host(req, res) && origin(req, res)) return void serve(req, res);
  if (!res.writableEnded) res.writeHead(404).end();
}).listen(Number(process.argv[2]), '127.0.0.1');
