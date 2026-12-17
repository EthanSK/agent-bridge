/**
 * The Claude watcher checks for the exact channel event after a push.
 * A plain-text reply needn't call a tool. A different tool call or push
 * proves nothing about this message. Found and fixed by GPT-6.3 Astra.
 */
import { closeSync, fstatSync, openSync, readFileSync, readSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { STARTUP_PPID } from './bootstrap-ppid.js';
import type { BridgeMessage } from './inbox.js';

export type ReceiptCursor = { project: string; sessionId: string; offset: number };

const root = process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude');

/** Scope the read to new events in the parent session, including after a lease handover. — GPT-6.3 Astra */
export function captureReceiptCursor(): ReceiptCursor | undefined {
  try {
    const session = JSON.parse(readFileSync(join(root, 'sessions', STARTUP_PPID + '.json'), 'utf8'));
    if (session.pid !== STARTUP_PPID || !session.cwd || typeof session.cwd !== 'string') return;
    const project = session.cwd.replace(/[^a-zA-Z0-9]/g, '-');
    const cursor = { project, sessionId: session.sessionId, offset: 0 };
    const path = transcriptPath(cursor);
    if (!path) return;
    try { cursor.offset = statSync(path).size; } catch (err) {
      if (!(err instanceof Error) || !('code' in err) || err.code !== 'ENOENT') return;
    }
    return cursor;
  } catch { return; }
}

/** A receipt confirms input only. Never retain, log or parse ordinary conversation content. — GPT-6.3 Astra */
export function hasChannelReceipt(cursor: ReceiptCursor, msg: Pick<BridgeMessage, 'id' | 'from' | 'target'>): boolean {
  const path = transcriptPath(cursor);
  if (!path) return false;
  let fd: number | undefined;
  try {
    fd = openSync(path, 'r');
    const size = fstatSync(fd).size;
    if (size <= cursor.offset) return false;
    // Read forward from the push. Jumping to the tail lost receipts when a
    // large tool result followed a short message. Found and fixed by GPT-6.3 Astra.
    const limit = 1024 * 1024;
    const buffer = Buffer.alloc(Math.min(limit, size - cursor.offset));
    const length = readSync(fd, buffer, 0, buffer.length, cursor.offset);
    if (!length) return false;
    const lastNewline = buffer.lastIndexOf(10, length - 1);
    if (lastNewline < 0) {
      // Wait for a partial record, but don't stall forever on an oversized one.
      if (length === limit) cursor.offset += length;
      return false;
    }
    cursor.offset += lastNewline + 1;
    for (const line of buffer.toString('utf8', 0, lastNewline).split('\n')) {
      if (!line.includes(msg.id) || !line.includes('<channel ')) continue;
      let event;
      try { event = JSON.parse(line); } catch { continue; }
      if (event?.type !== 'user' || event.isMeta !== true || event.isSidechain ||
          event.sessionId !== cursor.sessionId || event.origin?.kind !== 'channel' ||
          !['agent-bridge', 'plugin:agent-bridge:agent-bridge'].includes(event.origin.server)) continue;
      const content = event.message?.content;
      if (typeof content !== 'string' || !content.startsWith('<channel ') || !content.includes('>')) continue;
      const header = content.slice(0, content.indexOf('>'));
      if (header.includes(' message_id="' + msg.id + '"') &&
          header.includes(' from="' + msg.from + '"') &&
          header.includes(' target="' + msg.target + '"')) return true;
    }
  } catch { return false; }
  finally { if (fd !== undefined) closeSync(fd); }
  return false;
}

function transcriptPath(cursor: ReceiptCursor): string | undefined {
  if (!cursor || typeof cursor.project !== 'string' || !/^[a-zA-Z0-9-]+$/.test(cursor.project) ||
      typeof cursor.sessionId !== 'string' || !/^[0-9a-f-]{36}$/i.test(cursor.sessionId) ||
      !Number.isSafeInteger(cursor.offset) || cursor.offset < 0) return;
  return join(root, 'projects', cursor.project, cursor.sessionId + '.jsonl');
}
