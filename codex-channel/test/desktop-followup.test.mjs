import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { appendFileSync, existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { authorizeNotificationRelay, expirePendingPayload, observedDelivery, relayModel, runLocalRelayCommand, waitForNotificationGrant } from "../src/desktop-followup.js";

const digest = value => createHash("sha256").update(value).digest("hex");
const recordLine = (type, payload, at) => JSON.stringify({ type, payload, timestamp: new Date(at).toISOString() }) + "\n";
const at = Date.parse("2026-12-05T15:43:12Z");

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "ab-followup-test-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const relayId = randomUUID();
  const threadId = randomUUID();
  const turnId = randomUUID();
  const token = randomUUID();
  const broker = "Run the one fixed relay.";
  const prompt = "  exact <recipient> & literal &amp; Ω\n";
  const metadata = id => recordLine("session_meta", { id }, at - 50);
  const relayPath = join(root, "relay");
  const targetPath = join(root, "target");
  const base = join(root, "request");
  writeFileSync(targetPath, metadata(threadId));
  const relayStart = metadata(relayId) + recordLine("event_msg", { type: "task_started", turn_id: turnId }, at - 50);
  writeFileSync(relayPath, relayStart + recordLine("response_item", {
    type: "message", role: "user", content: [{ type: "input_text", text: broker }],
  }, at - 30) + recordLine("turn_context", { turn_id: turnId, model: "gpt-6.2-sol", effort: "low" }, at - 30));
  const identity = path => {
    const stat = statSync(path, { bigint: true });
    return `${stat.dev}:${stat.ino}`;
  };
  const record = {
    relayId, threadId, tokenHash: digest(token), relayPath, model: "gpt-6.2-sol", relayIdentity: identity(relayPath),
    target: { path: targetPath, identity: identity(targetPath), offset: Buffer.byteLength(metadata(threadId)) },
    deadline: at + 500, brokerHash: digest(broker), promptHash: digest(prompt),
  };
  writeFileSync(base + ".json", JSON.stringify(record), { mode: 0o600 });
  writeFileSync(base + ".payload", JSON.stringify({ prompt }), { mode: 0o600 });
  return { record, base, token, prompt, turnId };
}

test("the exact active Sol broker can review, then claim the exact payload once", { skip: process.platform === "win32" }, t => {
  const { record, base, token, prompt } = fixture(t);
  const sameRelay = { CODEX_THREAD_ID: record.relayId };
  assert.throws(() => runLocalRelayCommand(base, token, "claim", { CODEX_THREAD_ID: record.threadId }, () => at), /exact Agent Bridge relay/);
  assert.throws(() => runLocalRelayCommand(base, token, "claim", sameRelay, () => record.deadline), /no longer active/);
  assert.deepEqual(runLocalRelayCommand(base, token, "review", sameRelay, () => at), { threadId: record.threadId, prompt, deadline: record.deadline });
  assert.equal(runLocalRelayCommand(base, token, "claim", sameRelay, () => at).prompt, prompt);
  assert.throws(() => runLocalRelayCommand(base, token, "claim", sameRelay, () => at));
  assert.equal(runLocalRelayCommand(base, token, "accepted", sameRelay, () => at), null);
  assert.throws(() => runLocalRelayCommand(base, token, "accepted", sameRelay, () => at));
});

test("a notification claim requires a live, exact H Chat grant", { skip: process.platform === "win32" }, async t => {
  const f = fixture(t);
  const notification = { eventID: randomUUID(), instance: randomUUID(), requestId: randomUUID() };
  const record = { ...f.record, notification };
  writeFileSync(f.base + ".json", JSON.stringify(record));
  const claimed = runLocalRelayCommand(f.base, f.token, "claim", { CODEX_THREAD_ID: f.record.relayId }, () => at);
  const grant = {
    eventID: notification.eventID, instance: notification.instance, bridgeRequestID: notification.requestId,
    relayThreadID: f.record.relayId, threadID: f.record.threadId, messageSHA256: digest(f.prompt), sendBeforeWall: f.record.deadline / 1000,
  };
  await authorizeNotificationRelay(f.base, record, "claim", async request => {
    assert.equal(request.operation, "notificationReply.authorizeBridgeSend");
    assert.deepEqual(request.arguments, { eventID: grant.eventID, instance: grant.instance,
      bridgeRequestID: grant.bridgeRequestID, relayThreadID: grant.relayThreadID, stage: "claim" });
    return { state: "confirmed", result: grant };
  }, () => at);
  assert.equal((await waitForNotificationGrant(f.base, claimed, "claim", () => at)).prompt, f.prompt);
  assert.equal(existsSync(f.base + ".claim-grant"), false);
  await authorizeNotificationRelay(f.base, record, "claim", async () => ({
    state: "confirmed", result: { ...grant, messageSHA256: digest("another reply") },
  }), () => at);
  await assert.rejects(waitForNotificationGrant(f.base, claimed, "claim", () => at), /No live authorization/);
  assert.equal(existsSync(f.base + ".denied"), true);
});

test("the relay will not claim after another user input appears", { skip: process.platform === "win32" }, t => {
  const { record, base, token } = fixture(t);
  appendFileSync(record.relayPath, recordLine("event_msg", { type: "user_message", message: "User takeover" }, at));
  assert.throws(() => runLocalRelayCommand(base, token, "claim", { CODEX_THREAD_ID: record.relayId }, () => at), /no longer active/);
});

test("expiry removes the private payload and leaves both chat histories intact", { skip: process.platform === "win32" }, async t => {
  const { record, base, token } = fixture(t);
  let now = at;
  await expirePendingPayload(base, randomUUID(), () => now);
  assert.equal(existsSync(base + ".payload"), true);
  await expirePendingPayload(base, token, () => now, async ms => {
    assert.equal(existsSync(base + ".payload"), true);
    now += ms;
  });
  assert.equal(now, record.deadline);
  assert.equal(existsSync(base + ".payload"), false);
  for (const file of [base + ".json", record.relayPath, record.target.path]) assert.equal(existsSync(file), true);
});

test("readback distinguishes a new turn from delivery inside an existing turn and decodes one XML layer", t => {
  const { record, turnId } = fixture(t);
  const claim = { at };
  const other = randomUUID();
  const output = `<codex_delegation>\n  <source_thread_id>${record.relayId}</source_thread_id>\n  <input>  exact &lt;recipient&gt; &amp; literal &amp;amp; Ω\n</input>\n</codex_delegation>`;
  const delivery = (actor, activeTurn, payload) => recordLine("event_msg", {
    type: "item_completed", thread_id: actor, turn_id: activeTurn,
    item: { type: "FunctionCallOutput", name: "send_message_to_thread", namespace: "codex_app", output: payload },
  }, at + 20);
  appendFileSync(record.target.path, delivery(other, turnId, output) + delivery(record.threadId, turnId, output.replace(record.relayId, other)));
  assert.equal(observedDelivery(record, claim), null);
  appendFileSync(record.target.path, recordLine("event_msg", { type: "task_started", turn_id: turnId }, at + 10));
  const secondBaseline = statSync(record.target.path).size;
  appendFileSync(record.target.path, delivery(record.threadId, turnId, output));
  assert.equal(observedDelivery(record, null), null);
  assert.deepEqual(observedDelivery(record, claim), { turnId, delivery: "newTurn" });
  assert.deepEqual(observedDelivery({ ...record, target: { ...record.target, offset: secondBaseline } }, claim), { turnId, delivery: "existingTurn" });
  appendFileSync(record.target.path, delivery(record.threadId, turnId, output));
  assert.throws(() => observedDelivery(record, claim), /Multiple exact messages/);
});

test("selection uses the latest available Sol with low reasoning, across catalogue pages", async () => {
  const model = (id, extra = {}) => ({ model: id, supportedReasoningEfforts: [{ reasoningEffort: "low" }], ...extra });
  assert.equal(await relayModel(async (_, { cursor }) => cursor
    ? { data: [model("gpt-10-sol"), model("gpt-12-sol", { hidden: true }), model("gpt-11-sol", { supportedReasoningEfforts: [] })] }
    : { data: [model("gpt-6.2-sol"), model("gpt-10-astra")], nextCursor: "next" }), "gpt-10-sol");
});
