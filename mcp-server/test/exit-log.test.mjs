// Exercises the emergency log with isolated files and no running Bridge.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { appendExitLog, EXIT_LOG_MAX_BYTES, rotateExitLog } from '../build/exit-log.js';

function logPath(t) {
  const directory = mkdtempSync(join(tmpdir(), 'bridge-exit-log-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  return join(directory, 'exit.log');
}

test('preserves an oversized pre-cap log and bounds subsequent generations', (t) => {
  const path = logPath(t);
  const legacy = Buffer.alloc(EXIT_LOG_MAX_BYTES * 2 + 1, 'L');
  writeFileSync(path, legacy);
  assert.equal(rotateExitLog(path), true);
  assert.deepEqual(readFileSync(path + '.pre-cap'), legacy);
  assert.equal(existsSync(path), false);

  for (const event of ['first', 'second']) {
    writeFileSync(path, Buffer.alloc(EXIT_LOG_MAX_BYTES, 'x'));
    appendExitLog(path, event, { transport_event: 'stdout.broken_pipe_exit' });
    assert.ok(statSync(path).size < EXIT_LOG_MAX_BYTES);
    assert.equal(statSync(path + '.1').size, EXIT_LOG_MAX_BYTES);
    assert.equal(JSON.parse(readFileSync(path, 'utf8')).event, event);
  }
  assert.deepEqual(readFileSync(path + '.pre-cap'), legacy);
});

test('retains the reason and valid JSON when context is too large', (t) => {
  const path = logPath(t);
  appendExitLog(path, 'fatal_transport_exit.enter', { error: '✅'.repeat(10_000) });
  const record = JSON.parse(readFileSync(path, 'utf8'));
  assert.equal(record.event, 'fatal_transport_exit.enter');
  assert.equal(record.context_omitted, 'record_too_large');
});

test('does not rotate over another child and recovers an abandoned lock', (t) => {
  const path = logPath(t);
  writeFileSync(path, Buffer.alloc(EXIT_LOG_MAX_BYTES));
  mkdirSync(path + '.rotating');
  appendExitLog(path, 'while_busy', {});
  assert.equal(statSync(path).size, EXIT_LOG_MAX_BYTES);
  const past = new Date(Date.now() - 120_000);
  utimesSync(path + '.rotating', past, past);
  rotateExitLog(path, 1);
  appendExitLog(path, 'next_write', {});
  assert.equal(JSON.parse(readFileSync(path, 'utf8')).event, 'next_write');
});
