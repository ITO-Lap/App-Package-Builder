import { test } from 'node:test';
import * as assert from 'node:assert';
import { JobManager } from './jobs';
import { JobEvent } from '../shared/ipc';

function run(command: string, args: string[]): Promise<JobEvent[]> {
  return new Promise(resolve => {
    const events: JobEvent[] = [];
    const jm = new JobManager(e => { events.push(e); if (e.kind !== 'log') resolve(events); });
    jm.start({ jobId: 'j', name: 'Test job', command, args });
  });
}

test('successful job reports done', async () => {
  const ev = await run(process.execPath, ['-e', 'console.log("hi")']);
  assert.ok(ev.some(e => e.kind === 'log' && e.line === 'hi'));
  assert.strictEqual(ev.at(-1)?.kind, 'done');
});

test('non-zero exit reports an error with a message', async () => {
  const ev = await run(process.execPath, ['-e', 'process.exit(3)']);
  assert.strictEqual(ev.at(-1)?.kind, 'error');
  assert.match(ev.at(-1)?.message ?? '', /exit code 3/);
});

test('missing tool reports a clear error', async () => {
  const ev = await run('definitely-not-a-real-tool-xyz', []);
  assert.strictEqual(ev.at(-1)?.kind, 'error');
  assert.match(ev.at(-1)?.message ?? '', /Could not start/);
});
