import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { Readable } from "node:stream";
import test from "node:test";
import { runInNewContext } from "node:vm";
import { dispatchAgentControl, dispatchNotificationFollowup, receiveControl } from "../src/agent-control.js";
import { CodexRpcError } from "../src/app-server-client.js";
import { bindAlias, getBinding } from "../src/bindings.js";
import { dispatchCodex } from "../src/codex-control.js";
import { assertFreshRequest, assertValidRequest, parseReceipt, readControlInput, receipt } from "../src/control-protocol.js";
import { AliasDelivery } from "../src/delivery.js";
import { dispatchHelloChat, nativeCodexControl, parseKey } from "../src/native-control.js";
import { inboxRoot, serviceLeasePath } from "../src/paths.js";

const THREAD = "0199aaaa-bbbb-4ccc-8ddd-eeeeffff0001";
const OTHER_THREAD = "0199aaaa-bbbb-4ccc-8ddd-eeeeffff0002";
const PINNED = "0199aaaa-bbbb-4ccc-8ddd-eeeeffff0003";

function request(operation, args = {}) {
  return { version: 1, id: randomUUID(), expiresAt: Date.now() / 1000 + 60, operation, arguments: args };
}

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "ab-control-test-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return { root, env: { HOME: root, CODEX_HOME: root, AGENT_BRIDGE_HOME: root, CODEX_THREAD_ID: OTHER_THREAD } };
}

function receiverLease(env, exactThreadQueue = 1) {
  const path = serviceLeasePath(env);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, JSON.stringify({ pid: process.pid, updatedAt: Date.now(), token: "fixture", exactThreadQueue }));
}

test("protocol accepts fractional Unix expiry and canonical UUID correlation, rejects wrong ID and invalid UTF-8", async () => {
  const input = { ...request("capabilities"), id: randomUUID().toUpperCase() };
  assertValidRequest(input);
  assertFreshRequest(input);
  assert.throws(() => assertFreshRequest({ ...input, expiresAt: Date.now() / 1000 - 0.1 }), /expiry/);
  assert.throws(() => assertFreshRequest({ ...input, expiresAt: Date.now() / 1000 + 121 }), /expiry/);
  assert.throws(() => assertValidRequest({ ...input, arguments: [] }), /version 1/);
  const answer = receipt(input.id.toLowerCase(), "confirmed", { unicode: "🗣️" });
  assert.deepEqual(parseReceipt(Buffer.from(JSON.stringify(answer)), input.id), answer);
  assert.throws(() => parseReceipt(Buffer.from(JSON.stringify(answer)), randomUUID()), /uncorrelated/);
  await assert.rejects(readControlInput(Readable.from([Buffer.from([0xff])])), /UTF-8/i);
  await assert.rejects(readControlInput(Readable.from([Buffer.alloc(65_537)])), /64 KiB/);
});

test("SSH uses pairing and fixed shell text, preserves the full input and classifies a lost response without retry", async t => {
  const { root, env } = fixture(t);
  const key = join(root, "pair-key");
  writeFileSync(key, "fixture");
  const input = request("settings.patch", { text: "'; $(touch nope)\n😀" });
  const calls = [];
  const result = await dispatchAgentControl("Other-Mac", "hchat", input, {
    env,
    resolvePeer: () => ({ host: "mac.lan", internetHost: "100.1.2.3", internetPort: 2222, identityFile: key, user: "ethan" }),
    run: async (bin, argv, { input: bytes }) => {
      calls.push({ bin, argv, bytes });
      throw new Error("link dropped after write");
    },
  });
  assert.equal(result.state, "unknown");
  assert.equal(result.id, input.id);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].bin, "ssh");
  for (const setting of [
    "PreferredAuthentications=publickey", "PubkeyAuthentication=yes",
    "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "ControlPath=none",
  ]) {
    assert.ok(calls[0].argv.includes(setting), setting);
  }
  assert.ok(calls[0].argv.includes("ethan@100.1.2.3"));
  assert.ok(calls[0].argv.includes("2222"));
  assert.ok(!calls[0].argv.join(" ").includes("touch nope"));
  assert.deepEqual(JSON.parse(calls[0].bytes).request, input);
});

test("local control directly dispatches and the receiving side never launches an older Hello Chat", async t => {
  const { env } = fixture(t);
  const input = request("capabilities");
  const binaries = [];
  const result = await dispatchAgentControl("local", "hchat", input, {
    env,
    run: () => assert.fail("local call entered SSH"),
    receive: payload => receiveControl(payload, {
      env,
      hchat: parsed => dispatchHelloChat(parsed, {
        platform: "darwin",
        run: async (bin, args) => {
          binaries.push(bin);
          assert.ok(args.includes("HChatAgentControlProtocol"));
          assert.ok(args.includes("integer"));
          return { code: 1, output: Buffer.alloc(0) };
        },
      }),
    }),
  });
  assert.equal(result.state, "unavailable");
  assert.deepEqual(binaries, ["/usr/bin/plutil"]);
});

test("only the local application intake can select the H Chat authorizer", async t => {
  const { env } = fixture(t);
  const input = request("desktop.submit", { threadId: THREAD, prompt: "Exact notification reply" });
  const payload = { request: input, eventID: randomUUID(), instance: randomUUID() };
  const result = await dispatchNotificationFollowup(payload, { env, async codex(given, options) {
    assert.deepEqual(given, input);
    assert.deepEqual(options.notification, { eventID: payload.eventID, instance: payload.instance, requestId: input.id });
    return receipt(input.id, "confirmed");
  } });
  assert.equal(result.state, "confirmed");
  assert.equal((await receiveControl({ adapter: "codex", sender: "pairedHost", ...payload }, {
    env, codex: () => assert.fail("remote control may not select a notification authorizer"),
  })).state, "invalid");
});

test("marked Hello Chat receives unchanged stdin and a lowercase receipt correlates uppercase IDs", async () => {
  const input = { ...request("status"), id: randomUUID().toUpperCase() };
  const result = await dispatchHelloChat(input, {
    platform: "darwin",
    checkExecutable() {},
    run: async (bin, args, options) => {
      if (bin.endsWith("plutil")) {
        const info = { HChatAgentControlProtocol: "1", CFBundleIdentifier: "com.ethansk.HeyChat", CFBundleExecutable: "HelloChat" };
        return { code: 0, output: Buffer.from(info[args[1]]) };
      }
      assert.equal(bin, "/Applications/HelloChat.app/Contents/MacOS/HelloChat");
      assert.deepEqual(args, ["--agent-control-v1"]);
      assert.deepEqual(JSON.parse(options.input), input);
      return { code: 0, output: Buffer.from(JSON.stringify(receipt(input.id.toLowerCase(), "confirmed", { live: false }))) };
    },
  });
  assert.equal(result.state, "confirmed");
});

test("one correlated Codex rename survives a concurrent replay, a later replay and a changed-body conflict", async t => {
  const { env } = fixture(t);
  const input = request("rename", { threadId: THREAD, title: "new name" });
  let knownName = "old name";
  let writes = 0;
  let releaseRename;
  let sawRename;
  const started = new Promise(resolve => { sawRename = resolve; });
  const done = new Promise(resolve => { releaseRename = resolve; });
  const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => {},
    request: async (method, params) => {
      assert.equal(params.threadId, THREAD);
      if (method === "thread/name/set") {
        writes += 1;
        sawRename();
        await done;
        knownName = params.name;
      }
      return { thread: { id: THREAD, name: knownName } };
    } }) };
  const original = dispatchCodex(input, options);
  await started;
  assert.equal((await dispatchCodex(input, options)).state, "unknown");
  assert.equal((await dispatchCodex({ ...input, arguments: { ...input.arguments, title: "different" } }, options)).state, "conflict");
  releaseRename();
  assert.equal((await original).state, "confirmed");
  assert.deepEqual(await dispatchCodex(input, options), await original);
  assert.equal(writes, 1);
});

test("create validates catalogue settings and queues only to the returned exact thread using safe policy", async t => {
  const { root, env } = fixture(t);
  const workspace = join(root, "workspace");
  mkdirSync(workspace);
  receiverLease(env);
  const calls = [];
  const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => calls.push(["close"]),
    request: async (method, params) => {
      calls.push([method, params]);
      if (method === "model/list") return { data: [{ id: "selected", model: "selected", supportedReasoningEfforts: [{ reasoningEffort: "high" }], serviceTiers: [{ id: "fast" }] }] };
      if (method === "thread/start") return { thread: { id: THREAD, source: "vscode" }, model: "selected", reasoningEffort: "high", serviceTier: "fast" };
      return {};
    } }) };
  const args = { cwd: workspace, sandbox: "read-only", title: "owned fixture", prompt: "Test", model: "selected", effort: "high", speed: "fast" };
  assert.equal((await dispatchCodex(request("create", { ...args, effort: "invalid" }), options)).state, "invalid");
  assert.ok(calls.every(([method]) => method !== "thread/start"));
  const input = request("create", args);
  const output = await dispatchCodex(input, options);
  assert.equal(output.state, "accepted", JSON.stringify(output));
  assert.equal(output.result.threadId, THREAD);
  assert.equal(output.result.desktopVerified, false);
  const alias = output.result.alias;
  assert.equal(getBinding(alias, { env }).threadId, THREAD);
  assert.equal(getBinding(alias, { env }).policy.sandbox, "read-only");
  const wire = JSON.parse(readFileSync(join(inboxRoot(env), "codex", alias, `${output.result.messageId}.json`), "utf8"));
  assert.equal(wire.expectedThreadId, THREAD);
  assert.equal(wire.queueOnly, true);
  assert.deepEqual(wire.creationSettings, { model: "selected", effort: "high", serviceTier: "fast" });
  assert.deepEqual(calls.find(([method]) => method === "thread/start")[1], { cwd: realpathSync(workspace), ephemeral: false,
    approvalPolicy: "never", sandbox: "read-only", model: "selected", config: { model_reasoning_effort: "high" }, serviceTier: "fast" });
  assert.deepEqual(await dispatchCodex(input, options), output);
  assert.equal(calls.filter(([method]) => method === "thread/start").length, 1);
});

test("follow-up rejects an old receiver and checks the exact binding again after staging or alias replacement", async t => {
  const { env } = fixture(t);
  const alias = "review";
  const { binding } = bindAlias({ alias, threadId: THREAD, policy: { steering: true }, env });
  receiverLease(env, 0);
  const args = { alias, threadId: THREAD, text: "follow up" };
  assert.equal((await dispatchCodex(request("queue", args), { env })).state, "unavailable");
  receiverLease(env);
  assert.equal((await dispatchCodex(request("queue", { ...args, threadId: OTHER_THREAD }), { env })).state, "conflict");
  const accepted = await dispatchCodex(request("queue", args), { env });
  assert.equal(accepted.state, "accepted");
  const deliveryOptions = { env, localMachine: "fixture", channelVersion: "x", ledger: new Set(), logEvent() {} };
  const delivery = new AliasDelivery({ binding, ...deliveryOptions });
  delivery.reconcile();
  delivery.scanInbox();
  assert.equal(delivery.queue.size, 1);
  assert.equal(await delivery.deliverStep({ turnActive: true, activeTurnOurs: true, activeTurnId: "bridge-owned-turn",
    startTurn: () => assert.fail("started while busy"), steerTurn: () => assert.fail("queue steered an active turn") }), "deferred");
  const replacement = new AliasDelivery({ binding: { ...binding, threadId: OTHER_THREAD }, ...deliveryOptions });
  replacement.reconcile();
  assert.equal(replacement.queue.size, 0);
  assert.equal(readdirSync(replacement.failedDir).length, 1);
});

test("pin resolves the actual section and confirms the requested anchor belongs to it", async t => {
  const { env } = fixture(t);
  let moved = false;
  const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => {},
    request: async (method, args) => {
      if (method === "threadSection/list") return { data: [{ id: PINNED, name: "Pinned" }] };
      if (method === "thread/read") return { thread: { id: args.threadId } };
      if (method === "thread/list") return { data: [] };
      moved = true;
      return {};
    } }) };
  const result = await dispatchCodex(request("pin", { threadId: THREAD, beforeThreadId: OTHER_THREAD }), options);
  assert.equal(result.state, "conflict");
  assert.equal(moved, false);
});

test("typed bind keeps the exact existing workspace and rejects alias replacement or unrestricted policy", async t => {
  const { root, env } = fixture(t);
  const workspace = join(root, "workspace");
  const other = join(root, "other");
  mkdirSync(workspace);
  mkdirSync(other);
  const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => {},
    request: async (method, args) => {
      assert.equal(method, "thread/read");
      assert.equal(args.threadId, THREAD);
      return { thread: { id: THREAD, cwd: workspace } };
    } }) };
  const args = { threadId: THREAD, alias: "fixture", cwd: workspace };
  assert.equal((await dispatchCodex(request("bind", { ...args, sandbox: "danger-full-access" }), options)).state, "invalid");
  assert.equal((await dispatchCodex(request("bind", { ...args, cwd: other }), options)).state, "conflict");
  const bound = await dispatchCodex(request("bind", args), options);
  assert.equal(bound.state, "confirmed");
  assert.equal(bound.result.sandbox, "workspace-write");
  assert.equal(getBinding("fixture", { env }).cwd, realpathSync(workspace));
  assert.equal((await dispatchCodex(request("bind", args), options)).state, "conflict");
  assert.equal(getBinding("fixture", { env }).threadId, THREAD);
});

test("archive requires the exact completion event and resulting list state, and reports a loaded writer", async t => {
  const { env } = fixture(t);
  for (const behavior of ["complete", "no-persist", "writer"]) {
    let archived = false;
    let notification;
    let writes = 0;
    const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => {},
      onNotification(handler) { notification = handler; return () => { notification = null; }; },
      request: async (method, args) => {
        if (method === "thread/read") return { thread: { id: args.threadId, status: { type: "notLoaded" } } };
        if (method === "thread/list") {
          assert.deepEqual(args.includedThreadIds, [THREAD]);
          return { data: args.archived === archived ? [{ id: THREAD }] : [] };
        }
        assert.equal(method, "thread/archive");
        writes += 1;
        if (behavior === "writer") throw new CodexRpcError({ code: -32600, message: `thread ${THREAD} already has an active writer` }, method);
        notification({ method: "thread/archived", params: { threadId: OTHER_THREAD } });
        notification({ method: "thread/archived", params: { threadId: THREAD } });
        archived = behavior === "complete";
        return {};
      } }) };
    const input = request("archive", { threadId: THREAD });
    const result = await dispatchCodex(input, options);
    assert.equal(writes, 1);
    if (behavior === "complete") assert.equal(result.state, "confirmed");
    if (behavior === "no-persist") assert.deepEqual(result.result, { threadId: THREAD, requestedArchived: true, matchingEvent: true, readbackMatched: false });
    if (behavior === "writer") {
      assert.equal(result.state, "conflict");
      assert.match(result.message, /holding this chat open/);
    }
    assert.deepEqual(await dispatchCodex(input, options), result);
    assert.equal(writes, 1);
  }
});

test("user defaults writes require the exact version and pass a scoped supported settings batch", async t => {
  const { env } = fixture(t);
  let version = "old-version";
  let currentEffort = "medium";
  const writes = [];
  const options = { env, connect: async () => ({ initialize: async () => ({}), close: async () => {},
    request: async (method, args) => {
      if (method === "config/read") return { config: { model: "fixture", model_reasoning_effort: currentEffort },
        layers: [{ name: { type: "user" }, version }] };
      if (method === "model/list") return { data: [{ id: "fixture", model: "fixture", supportedReasoningEfforts: [{ reasoningEffort: "high" }] }] };
      assert.equal(method, "config/batchWrite");
      writes.push(args);
      version = "new-version";
      currentEffort = args.edits[0].value;
      return { version, status: "ok" };
    } }) };
  const args = { scope: "userDefaults", expectedVersion: "stale-version", effort: "high" };
  assert.equal((await dispatchCodex(request("settings.set", args), options)).state, "conflict");
  assert.equal(writes.length, 0);
  const result = await dispatchCodex(request("settings.set", { ...args, expectedVersion: "old-version" }), options);
  assert.equal(result.state, "confirmed");
  assert.equal(result.result.effectiveApplied, true);
  assert.deepEqual(writes, [{ expectedVersion: "old-version", reloadUserConfig: false,
    edits: [{ keyPath: "model_reasoning_effort", value: "high", mergeStrategy: "upsert" }] }]);
});

test("desktop compose opens the verified bundle when Codex is closed but keyboard commands still require its process", async t => {
  const { env } = fixture(t);
  const opened = [];
  const native = nativeCodexControl({
    env, platform: "darwin", consoleUid: () => 501, getUid: () => 501, checkExecutable() {},
    run: async (tool, args) => {
      if (tool.endsWith("plutil")) return { code: 0, output: Buffer.from(args.includes("CFBundleIdentifier") ? "com.openai.codex" : "ChatGPT") };
      if (tool.endsWith("/ps")) return { code: 0, output: Buffer.alloc(0) };
      assert.equal(tool, "/usr/bin/open");
      opened.push(args);
      return { code: 0, output: Buffer.alloc(0) };
    },
  });
  const options = { env, platform: "darwin", native };
  const result = await dispatchCodex(request("desktop.compose", { prompt: "Keep + & Unicode ✓" }), options);
  assert.equal(result.state, "sent");
  assert.equal(result.result.submitted, false);
  assert.equal(opened.length, 1);
  assert.deepEqual(opened[0].slice(0, 2), ["-a", "/Applications/ChatGPT.app"]);
  assert.equal(new URL(opened[0][2]).searchParams.get("prompt"), "Keep + & Unicode ✓");
  const keyboard = await dispatchCodex(request("commands.run", { command: "nextThread", expectedKey: "Control+Return" }), options);
  assert.equal(keyboard.state, "unavailable");
  assert.equal(opened.length, 1);
  const capabilities = await dispatchCodex(request("capabilities"), {
    ...options, connect: async () => { throw new Error("No app server present"); },
  });
  assert.equal(capabilities.result.operations["desktop.compose"].available, true);
  assert.equal(capabilities.result.operations["commands.run"].available, false);
});

test("desktop submission uses native Send once, confirms the persisted turn, and verifies bottom pinning", async t => {
  const { env } = fixture(t);
  const prompt = "Verify this exact desktop prompt.";
  const pinId = randomUUID();
  let submissions = 0;
  let sectionMoves = 0;
  const native = {
    async submitDraft(input, draft) {
      assert.equal(input.operation, "desktop.submit");
      submissions += 1;
      assert.deepEqual(draft, {
        link: `codex://threads/new?${new URLSearchParams({ prompt })}`, threadTitle: null, prompt,
        model: "GPT-6.2 Sol", effort: "High", effortOrder: ["High"],
      });
    },
  };
  const fixtureModel = {
    id: "gpt-6.2-sol", model: "gpt-6.2-sol", displayName: "GPT-6.2 Sol",
    supportedReasoningEfforts: [{ reasoningEffort: "high" }],
  };
  const options = { env, native, connect: async () => ({
    async initialize() { return {}; },
    async close() {},
    async request(method, args) {
      switch (method) {
        case "model/list": return { data: [fixtureModel] };
        case "thread/list": {
          if (args.sectionId) {
            assert.equal(args.sortKey, "section_position");
            return { data: [{ id: OTHER_THREAD }, { id: THREAD }] };
          }
          return { data: submissions === 0 ? [{ id: OTHER_THREAD }] : [{ id: THREAD, createdAt: Date.now() / 1000 }] };
        }
        case "thread/turns/list":
          assert.equal(args.threadId, THREAD);
          return { data: [
            { id: "desktop-turn", items: [{ type: "userMessage", content: [{ type: "text", text: prompt }] }] },
          ] };
        case "threadSection/list": return { data: [{ id: pinId, name: "Pinned" }] };
        case "thread/section/move":
          assert.deepEqual(args, { threadId: THREAD, sectionId: pinId });
          sectionMoves += 1;
          return {};
        default: assert.fail(`unexpected App Server call: ${method}`);
      }
    },
  }) };
  const args = { prompt, model: fixtureModel.id, effort: "high" };
  const input = request("desktop.submit", args);
  const result = await dispatchCodex(input, options);
  assert.deepEqual(result.result, {
    threadId: THREAD, turnId: "desktop-turn", submitted: true, model: fixtureModel.id, effort: "high", pinned: true,
  });
  assert.deepEqual(await dispatchCodex(input, options), result);
  assert.equal(submissions, 1);
  assert.equal(sectionMoves, 1);
});

test("an existing desktop submission forwards the exact target and text without touching its composer or binding", async t => {
  const { env } = fixture(t);
  const prompt = "  Exact <opaque> follow-up & line \n";
  const calls = [];
  const native = { submitDraft() { assert.fail("existing sends must never use the composer"); } };
  const options = { env, native, connect: async () => ({
    async initialize() {},
    async close() { calls.push("close"); },
    async request() { assert.fail("only the relay owns its metadata operations"); },
  }), async followup(input, { threadId, prompt: text, native: adapter, close }) {
    assert.equal(threadId, THREAD);
    assert.equal(text, prompt);
    assert.equal(adapter, native);
    calls.push(input.id);
    await close();
    return receipt(input.id, "confirmed", { threadId, delivery: "existingTurn" });
  } };
  const input = request("desktop.submit", { threadId: THREAD, prompt, model: "legacy", effort: "high", pin: true });
  const result = await dispatchCodex(input, options);
  assert.equal(result.state, "confirmed");
  assert.deepEqual(await dispatchCodex(input, options), result);
  assert.deepEqual(calls, [input.id, "close"]);
  assert.equal(getBinding("legacy", { env }), null);
});

test("the prepared new-chat request omits the workspace and retains exact native Send readback", async t => {
  const { env } = fixture(t);
  const prompt = "Report the browser capability.";
  let sent = false;
  const native = {
    async submitDraft(_, draft) {
      const link = new URL(draft.link);
      assert.equal(link.pathname, "/new");
      assert.equal(link.searchParams.get("path"), null);
      assert.equal(link.searchParams.get("prompt"), prompt);
      assert.equal(draft.resumeDraft, true);
      sent = true;
    },
  };
  const options = { env, native, connect: async () => ({
    async initialize() { return {}; },
    async close() {},
    async request(method, args) {
      if (method === "model/list") return { data: [{
        id: "sol", model: "sol", displayName: "Sol", supportedReasoningEfforts: [{ reasoningEffort: "high" }],
      }] };
      if (method === "thread/list") return { data: sent
        ? [{ id: THREAD, cwd: "/an/app-managed/projectless/folder", createdAt: Math.floor(Date.now() / 1000) }] : [] };
      if (method === "thread/turns/list") {
        assert.equal(args.threadId, THREAD);
        return { data: [{ id: "native-turn", items: [{ type: "userMessage", content: [{ type: "text", text: prompt + "\n" }] }] }] };
      }
      assert.fail(`unexpected App Server call: ${method}`);
    },
  }) };
  assert.equal((await dispatchCodex(request("desktop.submit", { threadId: THREAD, prompt, resumeDraft: true }), options)).state, "invalid");
  const result = await dispatchCodex(request("desktop.submit", { prompt, model: "sol", effort: "high", pin: false, resumeDraft: true }), options);
  assert.equal(result.state, "confirmed");
  assert.equal(result.result.threadId, THREAD);
});

test("native keys use current command bindings and the system base-layout code with complete modifiers", async t => {
  const { root, env } = fixture(t);
  const pid = "765";
  const key = "Command+Shift+]";
  writeFileSync(join(root, "keybindings.json"), JSON.stringify([{ command: "nextThread", key }, { command: "other.disabled", key: "" }]));
  assert.deepEqual(parseKey("Command++"), { code: null, character: "=", flags: 1_179_648 });
  assert.deepEqual(parseKey("Control+Option+F17"), { code: 64, character: null, flags: 786_432 });
  for (const [keyName, code] of Object.entries({ Return: 36, Enter: 36, Backspace: 51, Delete: 117, ForwardDelete: 117,
    Home: 115, End: 119, PageUp: 116, PageDown: 121, Esc: 53, Spacebar: 49, ArrowLeft: 123,
    ArrowRight: 124, ArrowUp: 126, ArrowDown: 125 })) {
    assert.deepEqual(parseKey(keyName), { code, character: null, flags: 0 });
  }
  assert.equal(parseKey("a"), null);
  const posts = [];
  let layoutCalls = 0;
  let nativeResponse = "sent";
  const native = nativeCodexControl({ env, platform: "darwin", consoleUid: () => 501, getUid: () => 501, checkExecutable() {},
    run: async (bin, args) => {
      if (bin.endsWith("plutil")) return { code: 0, output: Buffer.from(args[1] === "CFBundleIdentifier" ? "com.openai.codex" : "ChatGPT") };
      if (bin.endsWith("/ps")) return { code: 0, output: Buffer.from(`${pid}  501 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n`) };
      if (bin.endsWith("/xcode-select")) return { code: 0, output: Buffer.from("installed") };
      if (bin.endsWith("/swift")) {
        layoutCalls += 1;
        assert.equal(args.at(-1), "]");
        return { code: 0, output: Buffer.from("24\n") };
      }
      posts.push(args);
      return { code: 0, output: Buffer.from(nativeResponse) };
    } });
  const options = { env, platform: "darwin", native };
  const input = request("commands.run", { command: "nextThread", expectedKey: key });
  const success = await dispatchCodex(input, options);
  assert.equal(success.state, "sent");
  assert.equal(layoutCalls, 1);
  assert.deepEqual(posts[0].slice(-4), [pid, "24", "1179648", String(input.expiresAt)]);
  writeFileSync(join(root, "keybindings.json"), JSON.stringify([{ command: "nextThread", key: "Command+Shift+[" }]));
  assert.equal((await dispatchCodex(request("commands.run", { command: "nextThread", expectedKey: key }), options)).state, "conflict");
  assert.equal(posts.length, 1);

  const runEnter = () => dispatchCodex(request("commands.run", { command: "chooseItem", expectedKey: "Control+Enter" }), options);
  const enter = { command: "chooseItem", key: "Control+Enter" };
  writeFileSync(join(root, "keybindings.json"), JSON.stringify([enter, { command: "chooseItem", key: null }]));
  assert.deepEqual(native.listBindings()[1], { command: "chooseItem", key: null, supported: false });
  assert.equal((await runEnter()).state, "conflict");
  assert.equal(posts.length, 1);

  writeFileSync(join(root, "keybindings.json"), JSON.stringify([enter, { command: "otherCommand", key: "Ctrl+Return" }]));
  assert.match((await runEnter()).message, /multiple Codex commands/i);
  assert.equal(posts.length, 1);

  writeFileSync(join(root, "keybindings.json"), JSON.stringify([enter, { command: "otherCommand", key: null }]));
  nativeResponse = "expired";
  const expired = await runEnter();
  assert.equal(expired.state, "invalid");
  assert.match(expired.message, /expired before any key event was posted/i);
  assert.deepEqual(posts[1].slice(-4, -1), [pid, "36", "262144"]);
  assert.equal(layoutCalls, 1);
});

test("native helper rejects an expired request at the key-post boundary and completes an accepted key pair", () => {
  const source = readFileSync(new URL("../src/post-codex-key.jxa", import.meta.url), "utf8");
  const deadline = 1_234.250;
  const posts = [];
  let now = 1_234_249;
  let expireDuringEventPreparation = true;
  const run = runInNewContext(`${source}\nrun;`, {
    ObjC: { import() {}, unwrap: value => value },
    Date: { now: () => now },
    $: {
      NSWorkspace: { sharedWorkspace: { frontmostApplication: {
        processIdentifier: 765, bundleIdentifier: "com.openai.codex", bundleURL: { path: "/Applications/ChatGPT.app" },
      } } },
      AXIsProcessTrusted: () => true,
      CGEventCreateKeyboardEvent: (_source, keyCode, down) => ({ keyCode, down }),
      CGEventSetFlags: event => { if (!event.down && expireDuringEventPreparation) now = 1_234_250; },
      CGEventPostToPid: (pid, event) => { posts.push([pid, event.keyCode, event.down]); now = 1_234_250; },
    },
  });
  assert.equal(run(["765", "36", "262144", String(deadline)]), "expired");
  assert.deepEqual(posts, []);
  assert.equal(run(["765", "36", "262144"]), "expired");
  assert.deepEqual(posts, []);

  now = 1_234_249;
  expireDuringEventPreparation = false;
  assert.equal(run(["765", "36", "262144", String(deadline)]), "sent");
  assert.deepEqual(posts, [[765, 36, true], [765, 36, false]]);
});
