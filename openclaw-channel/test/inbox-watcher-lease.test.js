// Run with node --test to check ownership and delivery in disposable OpenClaw inboxes. — GPT-6.3 Astra
import test from "node:test";
import assert from "node:assert/strict";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { startInboxWatcher } from "../src/inbox-watcher.js";

test("startInboxWatcher leases delivery across watcher instances", async () => {
  const root = mkdtempSync(join(tmpdir(), "ab-openclaw-watch-"));
  const inboxRoot = join(root, "inbox");
  const ledgerPath = join(root, "delivered");
  const archiveRoot = join(root, "archive");
  const leasePath = join(root, "locks", "openclaw.watcher-lock.json");
  const targetDir = join(inboxRoot, "openclaw", "default");
  const seen = [];
  const logger = { info() {}, warn() {}, error() {}, debug() {} };
  const targets = {
    default: {
      openclaw_channel: "telegram",
      account: "default",
      peer_id: "6164541473",
    },
  };

  const stop1 = startInboxWatcher({
    inboxRoot,
    ledgerPath,
    archiveRoot,
    leasePath,
    pollIntervalMs: 500,
    logger,
    targets,
    onMessage: (msg) => {
      seen.push(`first:${msg.id}`);
    },
  });
  const stop2 = startInboxWatcher({
    inboxRoot,
    ledgerPath,
    archiveRoot,
    leasePath,
    pollIntervalMs: 500,
    logger,
    targets,
    onMessage: (msg) => {
      seen.push(`second:${msg.id}`);
    },
  });

  try {
    assert.equal(existsSync(leasePath), true);
    writeMessage(targetDir, "msg-one");
    await waitFor(() => seen.includes("first:msg-one"));
    assert.equal(seen.includes("second:msg-one"), false);

    stop1();
    writeMessage(targetDir, "msg-two");
    await waitFor(() => seen.includes("second:msg-two"));
    assert.equal(seen.includes("first:msg-two"), false);
  } finally {
    stop1();
    stop2();
    rmSync(root, { recursive: true, force: true });
  }
});

test("recheck expiry after a busy dispatch without recording a false delivery", async () => {
  const root = mkdtempSync(join(tmpdir(), "ab-openclaw-expiry-"));
  const inboxRoot = join(root, "inbox");
  const ledgerPath = join(root, "delivered");
  const dir = join(inboxRoot, "openclaw", "default");
  const seen = [];
  const stop = startInboxWatcher({
    inboxRoot, ledgerPath, leasePath: join(root, "locks", "watcher.json"),
    archiveRoot: join(root, "archive"), pollIntervalMs: 500,
    targets: { default: {} }, logger: {},
    onMessage(msg) {
      seen.push(msg.id);
      if (msg.id === "msg-1") {
        writeMessage(dir, "msg-2", { timestamp: Date.now() - 1500, ttl: 1 });
        writeMessage(dir, "msg-3", { timestamp: Date.now() - 1500, ttl: 0 });
      }
    },
  });
  try {
    writeMessage(dir, "msg-1");
    await waitFor(() => seen.includes("msg-3") && !existsSync(join(dir, "msg-2.json")));
    assert.deepEqual(seen, ["msg-1", "msg-3"]);
    assert.ok(!readFileSync(ledgerPath, "utf8").includes("msg-2"));
  } finally {
    stop();
    rmSync(root, { recursive: true, force: true });
  }
});

function writeMessage(targetDir, id, extra = {}) {
  writeFileSync(
    join(targetDir, `${id}.json`),
    JSON.stringify({
      id,
      from: "MacBookPro",
      to: "Mac-Mini",
      type: "message",
      content: "hello",
      timestamp: new Date().toISOString(),
      target: "openclaw/default",
      fromTarget: "claude-code",
      ...extra,
    }),
  );
}

async function waitFor(predicate, timeoutMs = 2500) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  assert.equal(predicate(), true);
}
