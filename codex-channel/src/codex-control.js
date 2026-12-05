import { closeSync, fsyncSync, mkdirSync, openSync, readFileSync, realpathSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { isAbsolute, join } from "node:path";
import { CodexAppServerClient, CodexRpcError } from "./app-server-client.js";
import { getBinding, bindAlias, isValidAlias, normalizeBindingCwd } from "./bindings.js";
import { isValidTargetPath } from "./envelope.js";
import { publishExclusiveFile, writeFileDurable } from "./fsutil.js";
import { codexStateDir, codexTargetForAlias, inboxRoot } from "./paths.js";
import { leaseFresh, readLease } from "./service.js";
import { CHANNEL_VERSION } from "./version.js";
import { assertFreshRequest, ControlError, isControlId, receipt } from "./control-protocol.js";
import { nativeCodexControl } from "./native-control.js";
import { readFollowupStatus, sendDesktopFollowup } from "./desktop-followup.js";

const OPERATIONS = {
  capabilities: { arguments: {} },
  list: { arguments: { archived: "boolean?", cursor: "string?", limit: "integer 1–50?", search: "string?", sectionId: "UUID?" } },
  search: { arguments: { search: "string", archived: "boolean?", cursor: "string?", limit: "integer 1–50?" } },
  read: { arguments: { threadId: "UUID" } },
  history: { arguments: { threadId: "UUID", cursor: "string?", limit: "integer 1–50?" } },
  "history.items": { arguments: { threadId: "UUID", turnId: "string", cursor: "string?", limit: "integer 1–50?" } },
  sections: { arguments: { cursor: "string?", limit: "integer 1–50?" } },
  models: { arguments: { cursor: "string?", limit: "integer 1–50?" } },
  "settings.read": { arguments: { cwd: "absolute path?" } },
  "settings.set": { mutates: true, arguments: { scope: "userDefaults", expectedVersion: "settings.read userVersion", model: "model ID?", effort: "reasoning effort?", speed: "service tier ID?" }, effect: "Changes the destination user's Codex App Server defaults using the version returned by settings.read. Existing desktop composer settings have their own controls." },
  create: { mutates: true, arguments: { cwd: "existing absolute directory", sandbox: "workspace-write | read-only?", title: "string?", prompt: "string?", model: "model ID?", effort: "reasoning effort?", speed: "service tier ID?" }, effect: "Creates an App Server thread record. An optional prompt queues a first turn with the selected sandbox and model settings. Desktop visibility and project assignment require separate verification." },
  "desktop.compose": { mutates: true, arguments: { cwd: "absolute path?", prompt: "string?" }, effect: "Opens a native desktop composer. The prompt is prefilled and still needs submission." },
  "desktop.submit": { mutates: true, arguments: { threadId: "UUID for an existing chat?", cwd: "explicit project path for a new chat?", title: "new chat title?", prompt: "string", model: "model ID for a new chat?", effort: "reasoning effort for a new chat?", pin: "boolean for a new chat?", resumeDraft: "boolean for an existing projectless new-chat draft?" }, effect: "Sends a verified native follow-up to an existing desktop chat, or submits to a new macOS Codex chat. New chats are pinned by default." },
  "desktop.followup.status": { arguments: { requestId: "original desktop.submit request UUID" }, effect: "Checks the exact target delivery for a previous desktop follow-up from this sender." },
  open: { mutates: true, arguments: { threadId: "UUID" }, effect: "Dispatches an exact chat deep link to the verified macOS app, launching it if needed." },
  rename: { mutates: true, arguments: { threadId: "UUID", title: "string" } },
  pin: { mutates: true, arguments: { threadId: "UUID", beforeThreadId: "UUID?" } },
  unpin: { mutates: true, arguments: { threadId: "UUID" } },
  place: { mutates: true, arguments: { threadId: "UUID", sectionId: "UUID or null", beforeThreadId: "UUID?" } },
  archive: { mutates: true, arguments: { threadId: "UUID" }, effect: "Archives the exact thread after Codex releases its writer. Codex also attempts to archive spawned descendants." },
  unarchive: { mutates: true, arguments: { threadId: "UUID" }, effect: "Restores the exact archived thread after Codex releases its writer." },
  bind: { mutates: true, arguments: { threadId: "UUID", alias: "new exact binding name", cwd: "existing absolute thread workspace?", sandbox: "workspace-write | read-only?" }, effect: "Opts the exact existing thread into durable Agent Bridge delivery with a new alias. Workspace-write requires its exact existing workspace." },
  message: { mutates: true, arguments: { threadId: "UUID", alias: "existing enabled binding", text: "string", fromTarget: "reply target?" }, effect: "Submits a durable follow-up to the exact, already-bound chat. Existing bridge-owned steering policy applies." },
  queue: { mutates: true, arguments: { threadId: "UUID", alias: "existing enabled binding", text: "string", fromTarget: "reply target?" }, effect: "Queues a durable follow-up and waits for any active turn to finish." },
  "commands.list": { arguments: {}, effect: "Reads the current Codex keyboard bindings and optional Agent Bridge folder in macOS Shortcuts." },
  "commands.run": { mutates: true, arguments: { command: "Codex command ID?", expectedKey: "current Codex keystroke?", shortcutId: "macOS Shortcut UUID?" }, effect: "Posts one currently configured key to the verified foreground Codex process, or runs one exact Shortcuts action." },
};

function invalid(message) { throw new ControlError("invalid", message); }

function str(args, key, { optional = false, max = 256 } = {}) {
  const value = args[key];
  if (value === undefined && optional) return undefined;
  if (typeof value !== "string" || !value.trim() || value.length > max || value.includes("\0")) invalid(`Invalid ${key}.`);
  return value;
}

function uuid(args, key, optional = false) {
  const value = str(args, key, { optional });
  if (value === undefined) return undefined;
  if (!isControlId(value)) invalid(`Expected a UUID for ${key}.`);
  return value.toLowerCase();
}

function page(args) {
  const { limit = 20 } = args;
  if (!Number.isInteger(limit) || limit < 1 || limit > 50) invalid("limit must be between 1 and 50.");
  const cursor = str(args, "cursor", { optional: true, max: 4_096 });
  return { limit, ...(cursor === undefined ? {} : { cursor }) };
}

function directory(args, optional = false) {
  const path = str(args, "cwd", { optional, max: 4_096 });
  if (path === undefined) return undefined;
  if (!isAbsolute(path) || !statSync(path, { throwIfNoEntry: false })?.isDirectory()) invalid("cwd must be an existing absolute directory on the destination.");
  return path;
}

function boundedSandbox(args) {
  const sandbox = args.sandbox ?? "workspace-write";
  if (!["workspace-write", "read-only"].includes(sandbox)) invalid("sandbox must be workspace-write or read-only.");
  return sandbox;
}

function boundWorkspace(args, env, optional = false) {
  const cwd = directory(args, optional);
  if (cwd === undefined) return undefined;
  let bounded;
  let exact;
  try {
    bounded = normalizeBindingCwd(cwd, { env });
    exact = realpathSync(cwd);
  } catch { invalid("cwd must be a bounded project directory on the destination."); }
  if (bounded !== exact) invalid("cwd must resolve to the same exact workspace in both Codex and Agent Bridge.");
  return exact;
}

function selectedThread(result, threadId) {
  if (result?.thread?.id !== threadId) throw new ControlError("unavailable", "App Server did not return the exact requested thread.");
  return result.thread;
}

function userConfigSnapshot({ config = {}, layers = [] }) {
  const user = layers?.find(layer => layer.name?.type === "user" && !layer.name.profile);
  return { model: config.model ?? null, effort: config.model_reasoning_effort ?? null,
    speed: config.service_tier ?? null, userVersion: user?.version ?? null };
}

function verifyModelOptions(model, effort, speed) {
  if (effort && !model.supportedReasoningEfforts?.some(option => option.reasoningEffort === effort)) invalid("That model does not advertise the requested reasoning effort.");
  if (speed && speed !== "default" && speed !== model.defaultServiceTier && !model.serviceTiers?.some(tier => tier.id === speed)) invalid("That model does not advertise the requested service tier.");
}

function requireQueueRuntime(env, now) {
  const lease = readLease(env);
  if (lease?.exactThreadQueue !== 1 || !leaseFresh(lease, now())) {
    throw new ControlError("unavailable", "The destination needs a running Agent Bridge Codex channel advertising exact-thread queue support.");
  }
}

function publishControlFile(dir, name, value) {
  try { publishExclusiveFile(join(dir, name), JSON.stringify(value)); }
  catch (error) { if (error?.code === "EEXIST") return false; throw error; }
  // The link is the visible commit point; sync the new name on platforms
  // that support directory fsync before acknowledging this control request.
  if (process.platform !== "win32") {
    const directoryFd = openSync(dir, "r");
    try { fsyncSync(directoryFd); } finally { closeSync(directoryFd); }
  }
  return true;
}

function queueThreadText({ alias, threadId, message, fromTarget, queueOnly, creationSettings, request, env, now, sender, machine }) {
  if (!isValidAlias(alias)) invalid("alias must be an existing Codex binding name.");
  if (fromTarget !== undefined && !isValidTargetPath(fromTarget)) invalid("Invalid reply target.");
  const binding = getBinding(alias, { env });
  if (!binding?.enabled || binding.threadId !== threadId) throw new ControlError("conflict", "The enabled alias does not bind to that exact thread on this Mac.");
  requireQueueRuntime(env, now);
  assertFreshRequest(request, now());
  const target = codexTargetForAlias(alias);
  const id = `msg-${request.id.toLowerCase()}`;
  const envelope = {
    id, from: sender, to: machine, type: "message", content: message, timestamp: now(), ttl: 86_400,
    target, sourceAgentBridgeVersion: CHANNEL_VERSION, expectedThreadId: threadId, queueOnly,
    ...(fromTarget === undefined ? {} : { fromTarget }),
    ...(creationSettings ? { creationSettings } : {}),
  };
  const dir = join(inboxRoot(env), target);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  // Publish the same envelope format picked up by the existing durable channel.
  // A no-replace write prevents a stolen ID overwriting a pending message.
  if (!publishControlFile(dir, `${id}.json`, envelope)) {
    throw new ControlError("conflict", "A bridge message with that ID already exists in the destination queue.");
  }
  return { threadId, alias, messageId: id, queued: true, queueOnly };
}

async function lookupModel(rpc, selection) {
  let cursor;
  const found = [];
  for (let pageIndex = 0; pageIndex < 10; pageIndex += 1) {
    const result = await rpc("model/list", { limit: 50, ...(cursor ? { cursor } : {}) });
    found.push(...(result.data ?? []).filter(model => selection ? model.id === selection || model.model === selection : model.isDefault));
    cursor = result.nextCursor;
    if (!cursor) break;
  }
  if (cursor || found.length !== 1) invalid("Could not identify a unique supported model. Call models and supply its exact ID.");
  return found[0];
}

async function lookupSection(rpc, predicate) {
  let cursor;
  const found = [];
  for (let pageIndex = 0; pageIndex < 20; pageIndex += 1) {
    const result = await rpc("threadSection/list", { limit: 50, ...(cursor ? { cursor } : {}) });
    found.push(...(result.data ?? []).filter(predicate));
    cursor = result.nextCursor;
    if (!cursor) break;
  }
  if (cursor || found.length !== 1) throw new ControlError("unavailable", "Could not identify a unique destination sidebar section. Call sections for the current IDs.");
  return found[0];
}

function recentDesktopThreads(rpc, filters = {}) {
  return rpc("thread/list", { limit: 50, useStateDbOnly: true, currentAccountOnly: true, archived: false, ...filters });
}

async function readDesktopTurns(rpc, threadId) {
  return (await rpc("thread/turns/list", { threadId, limit: 5, itemsView: "summary" })).data ?? [];
}

function containsDesktopPrompt(turn, prompt) {
  // The native editor can persist a final LF after sending the exact draft. Found and fixed by GPT-6.2 Sol.
  return turn.items?.some(item => item.type === "userMessage" && item.content?.length === 1
    && item.content[0].type === "text"
    && (item.content[0].text === prompt || item.content[0].text === prompt + "\n"));
}

function requestFingerprint(request, sender, notification) {
  const sortObjects = (_key, value) => value && typeof value === "object" && !Array.isArray(value)
    ? Object.fromEntries(Object.keys(value).sort().map(key => [key, value[key]])) : value;
  return createHash("sha256").update(JSON.stringify({ sender, request, ...(notification ? { notification } : {}) }, sortObjects)).digest("hex");
}

function readRecord(path) {
  try { return JSON.parse(readFileSync(path, "utf8")); }
  catch (error) { if (error?.code === "ENOENT") return null; throw error; }
}

/** Prevent concurrent and crash-replayed mutations from being dispatched twice. */
async function withMutationRecord(ctx, operation) {
  const { request, sender, now, env, notification } = ctx;
  const dir = join(codexStateDir(env), "control-receipts");
  const base = join(dir, request.id.toLowerCase());
  const fingerprint = requestFingerprint(request, sender, notification);
  const unknown = receipt(request.id, "unknown", null, "The original request was claimed and has no final receipt. Check the destination before attempting a new mutation.");
  const prior = () => {
    const claim = readRecord(`${base}.claim`);
    if (!claim) return null;
    if (claim.fingerprint !== fingerprint) return receipt(request.id, "conflict", null, "Request ID was already used with a different body, expiry or sender.");
    return readRecord(`${base}.json`) ?? unknown;
  };
  try {
    const already = prior();
    if (already) return already;
    assertFreshRequest(request, now());
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    if (!publishControlFile(dir, `${request.id.toLowerCase()}.claim`, { fingerprint })) return prior() ?? unknown;
  } catch (error) {
    if (error instanceof ControlError) throw error;
    throw new ControlError("unavailable", "Could not safely read or claim the destination control receipt.");
  }
  const result = await operation();
  try { writeFileDurable(`${base}.json`, JSON.stringify(result)); }
  catch { /* Keep the durable claim even when a response cannot be persisted. */ }
  return result;
}

export async function dispatchCodex(request, {
  env = process.env, platform = process.platform, now = Date.now,
  native = nativeCodexControl({ env, platform, now }),
  followup = sendDesktopFollowup,
  connect = options => CodexAppServerClient.spawn(options),
  sender = "local", machine = "local", notification = null,
} = {}) {
  const args = request.arguments;
  const spec = Object.hasOwn(OPERATIONS, request.operation) ? OPERATIONS[request.operation] : null;
  if (!spec) return receipt(request.id, "unavailable", null, "Unknown Codex operation. Call capabilities on the destination.");
  if (spec.unavailable) return receipt(request.id, "unavailable", null, spec.unavailable);
  if (Object.keys(args).some(key => !Object.hasOwn(spec.arguments, key))) return receipt(request.id, "invalid", null, "Unexpected argument for this operation.");

  let client;
  let mayHaveChanged = false;
  let partial = null;
  const ctx = { request, sender, machine, env, now, notification };
  const exact = () => uuid(args, "threadId");
  const confirmed = result => receipt(request.id, "confirmed", result);
  const rpc = async (method, params = {}, writes = false) => {
    assertFreshRequest(request, now());
    if (writes) mayHaveChanged = true;
    try { return await client.request(method, params, { timeoutMs: 10_000 }); }
    catch (error) {
      if (writes && error instanceof CodexRpcError && partial === null) mayHaveChanged = false;
      throw error;
    }
  };

  const execute = async () => {
    try {
      assertFreshRequest(request, now());
      if (["message", "queue"].includes(request.operation)) {
        mayHaveChanged = true; // A directory sync failure can happen after atomic queue publication.
        const queued = queueThreadText({ ...ctx, threadId: exact(), alias: str(args, "alias"), message: str(args, "text", { max: 48_000 }),
          fromTarget: str(args, "fromTarget", { optional: true }), queueOnly: request.operation === "queue" });
        return receipt(request.id, "accepted", queued, "The destination accepted the exact-thread message into its queue.");
      }
      if (request.operation === "desktop.followup.status") return readFollowupStatus(request, ctx, uuid(args, "requestId"));
      if (request.operation === "commands.list") {
        if (platform !== "darwin") throw new ControlError("unavailable", "Native Codex commands require macOS.");
        let shortcuts;
        try { shortcuts = await native.listShortcuts(); }
        catch (error) { shortcuts = { available: false, reason: error instanceof ControlError ? error.message : "macOS Shortcuts discovery could not complete." }; }
        return confirmed({ keybindings: native.listBindings(), shortcuts });
      }
      if (request.operation === "commands.run") {
        if (args.shortcutId !== undefined) {
          if (args.command !== undefined || args.expectedKey !== undefined) invalid("Choose either a Codex command or a macOS Shortcut.");
          const id = uuid(args, "shortcutId");
          mayHaveChanged = true;
          return await native.runShortcut(request, id);
        }
        const command = str(args, "command");
        const key = str(args, "expectedKey");
        mayHaveChanged = true;
        return await native.runBinding(request, command, key);
      }
      if (request.operation === "desktop.compose") {
        const cwd = directory(args, true);
        const prompt = str(args, "prompt", { optional: true, max: 4_096 });
        const query = new URLSearchParams({ ...(cwd ? { path: cwd } : {}), ...(prompt ? { prompt } : {}) }).toString();
        mayHaveChanged = true;
        return await native.openLink(request, `codex://threads/new${query ? `?${query}` : ""}`, { cwd: cwd ?? null, submitted: false });
      }

      let runtime;
      let runtimeError = null;
      try {
        client = await connect({ env, clientName: "agent-bridge-control", clientVersion: CHANNEL_VERSION });
        runtime = await client.initialize({ timeoutMs: 8_000 });
      } catch (error) {
        if (request.operation !== "capabilities") throw error;
        runtimeError = "No compatible Codex App Server responded on the destination.";
      }

      switch (request.operation) {
        case "capabilities": {
          const methods = {};
          const probes = [["thread/list", { limit: 1, useStateDbOnly: true }], ["threadSection/list", { limit: 1 }]];
          if (runtime) {
            for (const [method, params] of probes) {
              try { await rpc(method, params); methods[method] = true; }
              catch { methods[method] = false; }
            }
          }
          let queued = false;
          try { requireQueueRuntime(env, now); queued = true; } catch { /* Report availability below. */ }
          let desktopLinkError = null;
          let desktopKeyboardError = null;
          if (platform !== "darwin") desktopLinkError = desktopKeyboardError = "Requires macOS.";
          else {
            try { await native.requireDesktop({ running: false }); }
            catch (error) { desktopLinkError = error instanceof ControlError ? error.message : "The installed Codex desktop app could not be verified."; }
            desktopKeyboardError = desktopLinkError;
            if (!desktopLinkError) {
              try { await native.requireDesktop(); }
              catch (error) { desktopKeyboardError = error instanceof ControlError ? error.message : "Could not verify the running Codex desktop app."; }
            }
          }
          const operations = Object.fromEntries(Object.entries(OPERATIONS).map(([name, details]) => {
            const nativeDiscovery = name === "commands.list";
            const canQueue = ["message", "queue"].includes(name);
            const unavailable = details.unavailable
              ?? (["desktop.compose", "desktop.submit", "open"].includes(name) ? desktopLinkError : null)
              ?? (name === "commands.run" ? desktopKeyboardError : null)
              ?? (nativeDiscovery && platform !== "darwin" ? "Requires macOS." : null)
              ?? (canQueue && !queued ? "Exact-thread queue receiver is unavailable." : null)
              ?? (["list", "search"].includes(name) && methods["thread/list"] === false ? "The App Server thread-list probe failed." : null)
              ?? (["pin", "place", "sections"].includes(name) && methods["threadSection/list"] === false ? "The App Server section-list probe failed." : null)
              ?? (!nativeDiscovery && !["commands.run", "desktop.compose"].includes(name) && !canQueue && name !== "capabilities" ? runtimeError : null);
            return [name, { ...details, available: !unavailable, ...(unavailable ? { unavailable } : {}) }];
          }));
          return confirmed({ bridgeVersion: CHANNEL_VERSION, appServer: runtime?.serverVersion ?? null,
            verifiedReads: methods, exactThreadQueue: queued, operations });
        }
        case "list":
        case "search": {
          if (args.archived !== undefined && typeof args.archived !== "boolean") invalid("archived must be a boolean.");
          const searchTerm = str(args, "search", { optional: request.operation === "list", max: 512 });
          const sectionId = uuid(args, "sectionId", true);
          return confirmed(await rpc("thread/list", { ...page(args), archived: args.archived ?? false, useStateDbOnly: true,
            currentAccountOnly: true, ...(searchTerm ? { searchTerm } : {}), ...(sectionId ? { sectionId } : {}) }));
        }
        case "read": return confirmed(selectedThread(await rpc("thread/read", { threadId: exact() }), exact()));
        case "history": return confirmed(await rpc("thread/turns/list", { threadId: exact(), ...page(args), itemsView: "summary" }));
        case "history.items": return confirmed(await rpc("thread/items/list", { threadId: exact(), turnId: str(args, "turnId"), ...page(args) }));
        case "sections": return confirmed(await rpc("threadSection/list", page(args)));
        case "models": return confirmed(await rpc("model/list", page(args)));
        case "desktop.submit": {
          const threadId = uuid(args, "threadId", true);
          const cwd = directory(args, true);
          const title = str(args, "title", { optional: true });
          if (threadId && (cwd || title)) invalid("Use cwd and title only for a new chat.");
          if (args.pin !== undefined && typeof args.pin !== "boolean") invalid("pin must be a boolean.");
          if (args.resumeDraft !== undefined && typeof args.resumeDraft !== "boolean") invalid("resumeDraft must be a boolean.");
          if (args.resumeDraft && (threadId || cwd)) invalid("resumeDraft needs the already prepared projectless new-chat composer.");
          const prompt = str(args, "prompt", { max: notification ? 48_000 : 4_096 });
          if (threadId) {
            // Existing follow-ups preserve the recipient's desktop settings. Older
            // callers may still send the model, effort and pin fields for this route.
            return await followup(request, { ...ctx, rpc, native, threadId, prompt, close: async () => {
              await client.close();
              client = null;
            } });
          }
          const model = await lookupModel(rpc, str(args, "model"));
          const effort = str(args, "effort");
          verifyModelOptions(model, effort);
          const effortLabels = { minimal: "Minimal", low: "Low", medium: "Medium", high: "High", xhigh: "Extra High", max: "Max", ultra: "Ultra" };
          const effortName = effortLabels[effort];
          const effortOrder = Object.keys(effortLabels).filter(level => model.supportedReasoningEfforts
            ?.some(option => option.reasoningEffort === level)).map(level => effortLabels[level]);
          if (!effortName || !model.displayName) invalid("Could not identify the native model and reasoning labels.");

          const previous = (await recentDesktopThreads(rpc)).data?.map(thread => thread.id) ?? [];
          const link = `codex://threads/new?${new URLSearchParams({ ...(cwd ? { path: cwd } : {}), prompt })}`;
          const pinned = args.pin !== false ? await lookupSection(rpc, section => section.name === "Pinned") : null;
          mayHaveChanged = true;
          await native.submitDraft(request, { link, threadTitle: null, prompt, model: model.displayName, effort: effortName, effortOrder,
            ...(args.resumeDraft ? { resumeDraft: true } : {}) });
          partial = { threadId: null, submitted: true, model: model.model, effort };

          const started = now();
          let verified;
          for (let attempt = 0; attempt < 8; attempt += 1) {
            const candidates = ((await recentDesktopThreads(rpc)).data ?? []).filter(thread => !previous.includes(thread.id)
                && (!cwd || thread.cwd === cwd) && thread.createdAt * 1_000 >= started - 30_000);
            if (candidates.length > 5) throw new Error("Too many recent desktop chats to identify the exact turn.");
            const matches = [];
            for (const candidate of candidates) {
              const turns = await readDesktopTurns(rpc, candidate.id);
              for (const turn of turns) {
                if (containsDesktopPrompt(turn, prompt)) {
                  matches.push({ threadId: candidate.id, turnId: turn.id });
                }
              }
            }
            if (matches.length > 1) throw new Error("Desktop turn was ambiguous.");
            if (matches.length === 1) { verified = matches[0]; break; }
            await new Promise(resolve => setTimeout(resolve, 350));
          }
          if (!verified) throw new Error("The native desktop turn was not visible yet.");
          partial = { ...partial, ...verified };
          if (title) await rpc("thread/name/set", { threadId: verified.threadId, name: title }, true);
          if (pinned) {
            await rpc("thread/section/move", { threadId: verified.threadId, sectionId: pinned.id }, true);
            const ordered = await recentDesktopThreads(rpc, { sectionId: pinned.id, sortKey: "section_position",
              sourceKinds: ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown"] });
            let last = ordered;
            for (let pageIndex = 0; last.nextCursor && pageIndex < 20; pageIndex += 1) {
              last = await recentDesktopThreads(rpc, { sectionId: pinned.id, sortKey: "section_position", cursor: last.nextCursor,
                sourceKinds: ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown"] });
            }
            if (last.nextCursor || last.data?.at(-1)?.id !== verified.threadId) throw new Error("The last Pinned position did not verify.");
            partial = { ...partial, pinned: true };
          }
          return confirmed(partial);
        }
        case "settings.read": {
          const cwd = directory(args, true);
          const snapshot = userConfigSnapshot(await rpc("config/read", { includeLayers: true, ...(cwd ? { cwd } : {}) }));
          return confirmed({ scope: "app-server effective defaults", cwd: cwd ?? null, ...snapshot });
        }
        case "settings.set": {
          if (args.scope !== "userDefaults") invalid("Set scope to userDefaults to change the destination user's App Server defaults.");
          const expectedVersion = str(args, "expectedVersion");
          const modelId = str(args, "model", { optional: true });
          const effort = str(args, "effort", { optional: true });
          const speed = str(args, "speed", { optional: true });
          if (!modelId && !effort && !speed) invalid("Pass at least one model, effort or speed setting.");
          const before = userConfigSnapshot(await rpc("config/read", { includeLayers: true }));
          if (!before.userVersion || before.userVersion !== expectedVersion) throw new ControlError("conflict", "Codex user settings changed. Read the destination's latest settings before editing.");
          const model = await lookupModel(rpc, modelId ?? before.model);
          verifyModelOptions(model, effort ?? before.effort, speed ?? before.speed);
          const requested = { ...(modelId ? { model: model.model } : {}), ...(effort ? { model_reasoning_effort: effort } : {}), ...(speed ? { service_tier: speed } : {}) };
          const edits = Object.entries(requested).map(([keyPath, value]) => ({ keyPath, value, mergeStrategy: "upsert" }));
          const written = await rpc("config/batchWrite", { expectedVersion, edits, reloadUserConfig: false }, true);
          partial = { scope: "userDefaults", userVersion: written.version ?? null };
          const effective = userConfigSnapshot(await rpc("config/read", { includeLayers: true }));
          const effectiveApplied = (!modelId || effective.model === model.model) && (!effort || effective.effort === effort) && (!speed || effective.speed === speed);
          return confirmed({ ...partial, effective, effectiveApplied });
        }
        case "create": {
          const cwd = boundWorkspace(args, env);
          const sandbox = boundedSandbox(args);
          const title = str(args, "title", { optional: true });
          const prompt = str(args, "prompt", { optional: true, max: 48_000 });
          const modelId = str(args, "model", { optional: true });
          const effort = str(args, "effort", { optional: true });
          const speed = str(args, "speed", { optional: true });
          if (!prompt && (modelId || effort || speed)) invalid("A first prompt is required to apply the new chat's model, effort or service tier.");
          if (prompt) requireQueueRuntime(env, now);
          const model = modelId || effort || speed ? await lookupModel(rpc, modelId) : null;
          if (model) verifyModelOptions(model, effort, speed);
          const started = await rpc("thread/start", { cwd, ephemeral: false, approvalPolicy: "never", sandbox,
            ...(model ? { model: model.model } : {}), ...(effort ? { config: { model_reasoning_effort: effort } } : {}),
            ...(speed ? { serviceTier: speed } : {}) }, true);
          if (!isControlId(started.thread?.id)) throw new Error("App Server did not return a valid created thread ID.");
          const threadId = started.thread.id.toLowerCase();
          partial = { threadId, cwd, sandbox, source: started.thread.source ?? null, model: started.model ?? null,
            effort: started.reasoningEffort ?? null, speed: started.serviceTier ?? null, desktopVerified: false };
          if ((model && partial.model !== model.model) || (effort && partial.effort !== effort) || (speed && speed !== "default" && !partial.speed)) {
            throw new Error("Codex did not accept the requested creation settings.");
          }
          if (title) await rpc("thread/name/set", { threadId, name: title }, true);
          if (!prompt) return confirmed(partial);
          // Close the creating client before the delivery daemon claims this
          // chat, so the ownership guard sees one prospective turn owner.
          await client.close();
          client = null;
          assertFreshRequest(request, now());
          const alias = `control-${request.id.toLowerCase()}`;
          bindAlias({ alias, threadId, cwd, boundBy: "control/create", policy: { sandbox }, env });
          partial = { ...partial, alias };
          // A fresh App Server resume goes back to global defaults before
          // the first turn. Pass the validated selection through that handoff.
          const creationSettings = model ? { model: partial.model, ...(effort ? { effort: partial.effort } : {}),
            ...(speed ? { serviceTier: partial.speed ?? speed } : {}) } : undefined;
          const queued = queueThreadText({ ...ctx, alias, threadId, message: prompt, queueOnly: true, creationSettings });
          return receipt(request.id, "accepted", { ...partial, ...queued }, "The App Server record exists and the first turn is queued. Check desktop visibility separately.");
        }
        case "bind": {
          const threadId = exact();
          const alias = str(args, "alias");
          if (!isValidAlias(alias)) invalid("alias must be a valid new Codex binding name.");
          const sandbox = boundedSandbox(args);
          const cwd = boundWorkspace(args, env, sandbox === "read-only");
          const thread = selectedThread(await rpc("thread/read", { threadId }), threadId);
          if (cwd && (typeof thread.cwd !== "string" || realpathSync(cwd) !== realpathSync(thread.cwd))) {
            throw new ControlError("conflict", "The explicit directory is not the exact thread's existing workspace.");
          }
          if (getBinding(alias, { env })) throw new ControlError("conflict", "That alias is already registered on this Mac.");
          assertFreshRequest(request, now());
          // Bind the exact App Server result. No ambient CODEX_THREAD_ID,
          // force, rebind or shared-thread override is accepted here.
          let binding;
          try { ({ binding } = bindAlias({ alias, threadId, cwd, boundBy: "control/bind", policy: { sandbox }, env })); }
          catch { throw new ControlError("conflict", "Could not register a new, unique alias for the exact thread."); }
          return confirmed({ alias: binding.alias, threadId: binding.threadId, enabled: binding.enabled, sandbox: binding.policy.sandbox, currentCwd: thread.cwd ?? null });
        }
        case "open": {
          const threadId = exact();
          selectedThread(await rpc("thread/read", { threadId }), threadId);
          mayHaveChanged = true;
          return await native.openLink(request, `codex://threads/${threadId}`, { threadId });
        }
        case "rename": {
          const threadId = exact();
          const title = str(args, "title");
          selectedThread(await rpc("thread/read", { threadId }), threadId);
          await rpc("thread/name/set", { threadId, name: title }, true);
          partial = { threadId, title };
          if (selectedThread(await rpc("thread/read", { threadId }), threadId).name !== title) throw new Error("Renamed thread did not return the requested title.");
          return confirmed(partial);
        }
        case "pin":
        case "unpin":
        case "place": {
          const threadId = exact();
          const beforeThreadId = uuid(args, "beforeThreadId", true);
          if (beforeThreadId === threadId) invalid("Cannot place a thread before itself.");
          const isPin = request.operation === "pin";
          const sectionId = isPin ? (await lookupSection(rpc, section => section.name === "Pinned")).id
            : request.operation === "unpin" || args.sectionId === null ? null
            : (await lookupSection(rpc, section => section.id === uuid(args, "sectionId"))).id;
          if (!sectionId && beforeThreadId) invalid("beforeThreadId requires a destination section.");
          selectedThread(await rpc("thread/read", { threadId }), threadId);
          if (beforeThreadId) {
            const { data } = await rpc("thread/list", { sectionId, includedThreadIds: [beforeThreadId], useStateDbOnly: true });
            if (!data?.some(thread => thread.id === beforeThreadId)) throw new ControlError("conflict", "The before-thread is not in the requested destination section.");
          }
          await rpc("thread/section/move", { threadId, sectionId, ...(beforeThreadId ? { beforeThreadId } : {}) }, true);
          partial = { threadId, sectionId, beforeThreadId: beforeThreadId ?? null };
          const thread = selectedThread(await rpc("thread/read", { threadId }), threadId);
          if ((thread.section?.id ?? null) !== sectionId) throw new Error("The section change was not visible in the App Server readback.");
          return confirmed(partial);
        }
        case "archive":
        case "unarchive": {
          const threadId = exact();
          const thread = selectedThread(await rpc("thread/read", { threadId }), threadId);
          if (thread.status?.type === "active") throw new ControlError("conflict", "Wait for the exact thread's active turn to finish before moving it to or from the archive.");
          const archived = request.operation === "archive";
          const readState = async () => {
            const buckets = await Promise.all([archived, !archived].map(state => rpc("thread/list", {
              archived: state, includedThreadIds: [threadId], useStateDbOnly: true, limit: 10,
            })));
            return buckets[0].data?.some(entry => entry.id === threadId) && !buckets[1].data?.some(entry => entry.id === threadId);
          };
          if (await readState()) return confirmed({ threadId, archived, alreadyInState: true });

          const method = `thread/${request.operation}`;
          const expected = archived ? "thread/archived" : "thread/unarchived";
          let resolveEvent;
          const event = new Promise(resolve => { resolveEvent = resolve; });
          const unsubscribe = client.onNotification(notification => {
            if (notification.method === expected && notification.params?.threadId === threadId) resolveEvent(true);
          });
          let timer;
          try {
            try { await rpc(method, { threadId }, true); }
            catch (error) {
              if (error instanceof CodexRpcError && /already has an active writer/i.test(error.message)) {
                throw new ControlError("conflict", "Codex is still holding this chat open for writes. Wait for its owning client to unload it before trying again.");
              }
              throw error;
            }
            partial = { threadId, requestedArchived: archived };
            const matchingEvent = await Promise.race([event, new Promise(resolve => { timer = setTimeout(() => resolve(false), 2_500); })]);
            const readbackMatched = await readState();
            if (!matchingEvent || !readbackMatched) {
              return receipt(request.id, "unknown", { ...partial, matchingEvent, readbackMatched },
                "Codex acknowledged the archive operation. Its exact completion event and durable list state did not both verify.");
            }
            return confirmed({ threadId, archived, event: expected });
          } finally {
            clearTimeout(timer);
            unsubscribe();
          }
        }
      }
    } catch (error) {
      if (partial !== null) return receipt(request.id, "unknown", partial, error instanceof ControlError ? error.message : "The operation applied in part. Check the exact thread before retrying.");
      if (error instanceof ControlError) return receipt(request.id, error.state, null, error.message);
      if (mayHaveChanged) return receipt(request.id, "unknown", null, "No confirmed result after dispatch. Check the exact target before issuing a new request.");
      return receipt(request.id, "unavailable", null, error instanceof CodexRpcError
        ? `The destination App Server rejected this operation (${error.code}).` : "The destination Codex interface did not complete the operation.");
    } finally {
      if (client) await client.close().catch(() => {});
    }
  };
  try { return spec.mutates ? await withMutationRecord(ctx, execute) : await execute(); }
  catch (error) { return receipt(request.id, error instanceof ControlError ? error.state : "unknown", null, error instanceof ControlError ? error.message : "The control operation did not complete."); }
}
