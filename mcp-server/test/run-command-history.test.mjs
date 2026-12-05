import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { delimiter, join } from 'node:path';
import { test } from 'node:test';

test('remote command history records outcomes without retaining command contents', {
  skip: process.platform === 'win32',
}, async (t) => {
  const home = await mkdtemp(join(tmpdir(), 'bridge-command-history-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const bridgeHome = join(home, '.agent-bridge');
  const bin = join(home, 'bin');
  const key = join(home, 'fixture-key');
  const previousHome = process.env.HOME;
  const previousPath = process.env.PATH;
  t.after(() => {
    if (previousHome === undefined) delete process.env.HOME;
    else process.env.HOME = previousHome;
    if (previousPath === undefined) delete process.env.PATH;
    else process.env.PATH = previousPath;
  });
  process.env.HOME = home;
  process.env.PATH = [bin, previousPath].filter(Boolean).join(delimiter);
  await mkdir(bin);
  await mkdir(bridgeHome);
  await writeFile(key, 'Fixture key');
  await writeFile(join(bridgeHome, 'config'), [
    '[FixturePeer]', 'host=fixture.invalid', 'user=fixture', 'port=22', `key=${key}`,
    '[MissingKeyPeer]', 'host=fixture.invalid', 'user=fixture', 'port=22', `key=${key}.missing`,
  ].join('\n'));
  // The stub prints a known private value and returns a controlled exit code.
  // It never evaluates the supplied command or opens a real SSH connection.
  await writeFile(join(bin, 'ssh'), `#!/bin/sh
for argument; do last="$argument"; done
echo synthetic-private-output
case "$last" in
  *failure) exit 7 ;;
  *) exit 0 ;;
esac
`, { mode: 0o755 });

  const { registerTools } = await import('../build/tools.js');
  let run;
  registerTools({
    registerTool(name, _configuration, handler) {
      if (name === 'bridge_run_command') run = handler;
    },
    tool() {},
  });
  assert.ok(run);
  const results = await Promise.all([
    run({ machine: 'fixturepeer', command: 'synthetic-private-command success' }),
    run({ machine: 'FixturePeer', command: 'synthetic-private-command failure' }),
    run({ machine: 'MissingKeyPeer', command: 'synthetic-private-command never-started' }),
  ]);
  assert.deepEqual(results.map(result => result.isError), [false, true, true],
    results.map(result => result.content[0].text).join('\n'));
  assert.match(results[0].content[0].text, /synthetic-private-output/);
  assert.match(results[1].content[0].text, /exit code: 7/);
  assert.match(results[2].content[0].text, /SSH key not found/);

  const log = await readFile(join(bridgeHome, 'logs', 'agent-bridge.log'), 'utf8');
  assert.doesNotMatch(log, /synthetic-private|fixture-key/);
  const events = log.trim().split('\n').map(line => JSON.parse(line));
  const starts = events.filter(event => event.event === 'tool.bridge_run_command');
  assert.deepEqual(starts.map(event => event.context.machine), ['FixturePeer', 'FixturePeer', 'MissingKeyPeer']);
  assert.equal(new Set(starts.map(event => event.context.operation_id)).size, 3);
  for (const [index, exitCode] of [0, 7, undefined].entries()) {
    const { operation_id } = starts[index].context;
    assert.match(operation_id, /^[0-9a-f-]{36}$/);
    const terminal = events.filter(event => event.context?.operation_id === operation_id).slice(1);
    assert.equal(terminal.length, 1);
    assert.equal(terminal[0].event, `tool.bridge_run_command.${exitCode === undefined ? 'failed' : 'completed'}`);
    assert.equal(terminal[0].context.exit_code, exitCode);
    assert.ok(Number.isInteger(terminal[0].context.duration_ms) && terminal[0].context.duration_ms >= 0);
  }
});
