// Exercise the Tasks extension with an actual client and both transports.
// mcpconformance supplies slow_compute and a task that waits for two answers.
import assert from 'node:assert/strict';
import { EventEmitter, once } from 'node:events';
import { Client, specTypeSchemas, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import {
  CreateTaskResultV2Schema,
  DetailedTaskV2Schema,
  GetTaskResultV2Schema,
  TaskStatusNotificationV2Schema,
  TaskSubscriptionAcknowledgedNotificationsV2Schema,
  UpdateTaskResultV2Schema,
} from '@modelcontextprotocol/ext-tasks/core/v2';
import { fatal, printPackageVersions, report } from './battery.mjs';
import { freePort, startDemo, stopChild } from './demo-http.mjs';

const fixture = process.argv[2];
const extension = 'io.modelcontextprotocol/tasks';
const options = { timeout: 5000 };

function taskClient() {
  return new Client(
    { name: 'tasks-interop', version: '1.0.0' },
    {
      versionNegotiation: { mode: { pin: '2026-07-28' } },
      capabilities: { elicitation: {} },
      extensions: [{
        id: extension,
        setup(ctx) {
          ctx.capability({});
          ctx.acceptResultType('tools/call', 'task');
        },
      }],
    },
  );
}

async function run(client, transport) {
  const statuses = [];
  const updates = new EventEmitter();
  const states = (id) => statuses.filter((item) => item.taskId === id).map((item) => item.status);
  async function until(id, status) {
    const signal = AbortSignal.timeout(10000);
    while (!states(id).includes(status)) await once(updates, 'status', { signal });
  }
  const errors = [];
  client.onerror = (error) => errors.push(error);
  client.fallbackNotificationHandler = async (notification) => {
    if (notification.method !== 'notifications/tasks') return;
    const { params } = TaskStatusNotificationV2Schema.parse(notification);
    statuses.push(params);
    updates.emit('status');
  };
  await client.connect(transport);
  const discover = client.getDiscoverResult() ?? await client.discover();
  assert.ok(discover.capabilities.extensions?.[extension]);

  // Record ordered frames and complete replies so the core client and
  // the Tasks schemas can be checked independently against the same data.
  const receive = transport.onmessage;
  const frames = [];
  let response;
  transport.onmessage = (message, ...rest) => {
    if (message.method === 'notifications/subscriptions/acknowledged' ||
        message.method === 'notifications/tasks') frames.push(message);
    if (message.result) response = message.result;
    return receive.call(transport, message, ...rest);
  };

  async function start(name, args) {
    const task = await client.request({
      method: 'tools/call', params: { name, arguments: args },
    }, CreateTaskResultV2Schema, options);
    assert.equal(task.resultType, 'task');
    return task.taskId;
  }

  const compute = await start('slow_compute', { seconds: 2, label: 'pascal' });
  const waiting = await start('multi_input', {});
  const taskIds = [compute, waiting];
  const sub = await client.listen({ taskIds: [...taskIds, 'unknown'] }, options);
  try {
    assert.equal(frames[0]?.method, 'notifications/subscriptions/acknowledged');
    const filter = TaskSubscriptionAcknowledgedNotificationsV2Schema
      .parse(frames[0].params.notifications);
    assert.deepEqual(filter.taskIds, taskIds);
    const core = specTypeSchemas.SubscriptionsAcknowledgedNotification.parse(frames[0]);
    assert.deepEqual(sub.honoredFilter, core.params.notifications);

    // This task cannot finish until we answer. It proves the live transition
    // even if slow_compute already completed before the stream opened.
    await until(waiting, 'input_required');
    const answer = { action: 'accept', content: { confirm: true } };
    // The client consumes resultType before validating the payload. Check
    // the complete envelope separately for each sequential request.
    response = undefined;
    await client.request({
      method: 'tasks/update',
      params: { taskId: waiting, inputResponses: { first: answer, second: answer } },
    }, specTypeSchemas.EmptyResult, options);
    UpdateTaskResultV2Schema.parse(response);
    await until(waiting, 'completed');
    await until(compute, 'completed');

    response = undefined;
    const result = await client.request({
      method: 'tasks/get', params: { taskId: compute },
    }, DetailedTaskV2Schema, options);
    const wire = GetTaskResultV2Schema.parse(response);
    assert.equal(wire.taskId, compute);
    assert.equal(wire.status, 'completed');
    assert.equal(result.status, 'completed');
    assert.equal(result.result.content[0].text, 'Computed pascal');
  } finally {
    await sub.close();
  }
  assert.equal(await sub.closed, 'local');
  assert.equal(frames.length, statuses.length + 1);
  const meta = 'io.modelcontextprotocol/subscriptionId';
  const id = frames[0].params._meta[meta];
  assert.ok(id);
  for (const frame of frames.slice(1)) {
    assert.equal(frame.method, 'notifications/tasks');
    assert.equal(frame.params._meta[meta], id);
    assert.ok(taskIds.includes(frame.params.taskId));
  }
  const observed = states(waiting);
  if (observed[0] === 'working') observed.shift();
  assert.deepEqual(observed, ['input_required', 'working', 'completed']);
  const slow = states(compute);
  assert.deepEqual(slow, slow[0] === 'working' ? ['working', 'completed'] : ['completed']);
  assert.deepEqual(errors, []);
}

async function battery(label, transport) {
  const client = taskClient();
  try {
    await run(client, transport);
    console.log('ok    ' + label + ' tasks: acknowledged IDs, input, working, completed, result, local close');
  } finally {
    await client.close();
  }
}

if (!fixture) {
  console.error('usage: node tasks-interop.mjs <path-to-mcpconformance>');
  process.exit(2);
}
printPackageVersions('@modelcontextprotocol/client', '@modelcontextprotocol/ext-tasks');
try {
  await battery('stdio', new StdioClientTransport({ command: fixture }));
  const port = await freePort();
  const child = await startDemo(fixture, port);
  try {
    const url = new URL('http://127.0.0.1:' + port + '/mcp');
    await battery('HTTP', new StreamableHTTPClientTransport(url));
  } finally {
    await stopChild(child);
  }
} catch (error) {
  fatal(error);
}
process.exitCode = report('tasks-interop', 'ALL TASKS CHECKS PASSED');
