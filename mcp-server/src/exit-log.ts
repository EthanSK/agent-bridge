// Keeps Agent Bridge's emergency exit breadcrumbs available even if its
// normal logger or stdio has failed. The MCP server calls this synchronously.
import { appendFileSync, mkdirSync, renameSync, rmdirSync, statSync } from 'node:fs';
import { dirname } from 'node:path';

export const EXIT_LOG_MAX_BYTES = 2 * 1024 * 1024;
const EXIT_RECORD_MAX_BYTES = 4096;
const ABANDONED_ROTATION_MS = 60_000;

/** Preserve the pre-cap log once, then retain one previous generation. — GPT-6.2 Sol */
export function rotateExitLog(path: string, incomingBytes = 0): boolean {
  const lock = path + '.rotating';
  try {
    const size = () => statSync(path, { throwIfNoEntry: false })?.size ?? 0;
    if (size() + incomingBytes <= EXIT_LOG_MAX_BYTES) return true;
    try {
      mkdirSync(lock, { mode: 0o700 });
    } catch {
      // Another child rotates this shared file. Recover an abandoned lock
      // on a later write without delaying an exiting process.
      const modified = statSync(lock, { throwIfNoEntry: false })?.mtimeMs;
      if (modified !== undefined && Date.now() - modified > ABANDONED_ROTATION_MS) {
        rmdirSync(lock);
      }
      return false;
    }
    try {
      const currentSize = size();
      if (currentSize + incomingBytes <= EXIT_LOG_MAX_BYTES) return true;
      const archive = path + '.pre-cap';
      const hadLegacyArchive = statSync(archive, { throwIfNoEntry: false }) !== undefined;
      const destination = currentSize > 2 * EXIT_LOG_MAX_BYTES && !hadLegacyArchive
        ? archive
        : path + '.1';
      renameSync(path, destination);
      return true;
    } finally {
      rmdirSync(lock);
    }
  } catch {
    return false;
  }
}

/** Write a complete, small JSON record without falling back to stdio. — GPT-6.2 Sol */
export function appendExitLog(path: string, event: string, context: Record<string, unknown>): void {
  try {
    const metadata = {
      ts: new Date().toISOString(),
      event,
      pid: process.pid,
      ppid: process.ppid,
      uptime_ms: Math.floor(process.uptime() * 1000),
    };
    let line = JSON.stringify({ ...metadata, ...context }) + '\n';
    if (Buffer.byteLength(line) > EXIT_RECORD_MAX_BYTES) {
      line = JSON.stringify({ ...metadata, context_omitted: 'record_too_large' }) + '\n';
    }
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    if (rotateExitLog(path, Buffer.byteLength(line))) {
      appendFileSync(path, line, { mode: 0o600 });
    }
  } catch {
    // The log is best effort and must never prevent exit or lease cleanup.
  }
}
