import { accessSync, closeSync, constants, mkdirSync, openSync, readSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { assertFreshRequest, ControlError, isControlId, parseReceipt, receipt, runControlProcess } from "./control-protocol.js";
import { codexStateDir } from "./paths.js";
import { MACOS_DESKTOP_CODEX } from "./app-server-client.js";

const HELLO_CHAT_APP = "/Applications/HelloChat.app";
const CODEX_APP = "/Applications/ChatGPT.app";
const SHORTCUTS_FOLDER = "Agent Bridge";
const KEY_DISPATCH_SCRIPT = fileURLToPath(new URL("./post-codex-key.jxa", import.meta.url));
const KEY_LAYOUT_SCRIPT = fileURLToPath(new URL("./read-mac-key-layout.swift", import.meta.url));
const DESKTOP_SUBMIT_SCRIPT = fileURLToPath(new URL("./submit-codex-desktop.swift", import.meta.url));

const DESKTOP_SUBMIT_ERRORS = {
  expired: ["invalid", "The desktop submission request expired."],
  input: ["conflict", "Desktop submission paused because the Mac is receiving input."],
  foreground: ["conflict", "The foreground app changed before Codex could send."],
  busy: ["conflict", "An existing Codex turn is still running."],
  locked: ["conflict", "Could not reserve the desktop submission lock."],
  permission: ["unavailable", "The destination does not allow Agent Bridge to use macOS Accessibility."],
  window: ["conflict", "Could not verify the focused Codex chat and its composer."],
  draft: ["conflict", "Could not verify an empty composer or the exact requested draft."],
  voice: ["conflict", "A Codex voice call is active in the selected window."],
  trust: ["conflict", "Codex opened a workspace trust prompt and did not send."],
  modelPicker: ["conflict", "Could not identify the model picker in the exact Codex composer."],
  modelChoice: ["conflict", "Could not verify the requested model in the Codex picker."],
  effortChoice: ["conflict", "Could not verify the requested reasoning option in the Codex picker."],
  modelReadback: ["conflict", "The Codex composer did not show the requested model and reasoning."],
  launch: ["unknown", "macOS did not confirm opening the Codex link."],
  unsupported: ["unavailable", "Codex desktop submission could not start on this Mac."],
};

async function plistValue(bundle, key, type, run) {
  const result = await run("/usr/bin/plutil", ["-extract", key, "raw", "-expect", type,
    "-o", "-", join(bundle, "Contents", "Info.plist")], { timeoutMs: 2_000, maxBytes: 4_096 });
  return result.code === 0 ? result.output.toString("utf8").trim() : null;
}

async function appBinary(bundle, identifier, run, checkExecutable) {
  if (await plistValue(bundle, "CFBundleIdentifier", "string", run) !== identifier) return null;
  const name = await plistValue(bundle, "CFBundleExecutable", "string", run);
  if (name === null || !/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(name)) return null;
  const binary = join(bundle, "Contents", "MacOS", name);
  try { checkExecutable(binary, constants.X_OK); } catch { return null; }
  return binary;
}

export async function dispatchHelloChat(request, { platform = process.platform, run = runControlProcess, checkExecutable = accessSync } = {}) {
  if (platform !== "darwin") return receipt(request.id, "unavailable", null, "Hello Chat control requires macOS.");
  let binary;
  try {
    // Old Hello Chat builds can launch the GUI when given an unknown flag.
    // Confirm the integer marker on the exact installed bundle before spawning.
    if (await plistValue(HELLO_CHAT_APP, "HChatAgentControlProtocol", "integer", run) !== "1") {
      return receipt(request.id, "unavailable", null, "Installed Hello Chat does not advertise HChatAgentControlProtocol 1.");
    }
    binary = await appBinary(HELLO_CHAT_APP, "com.ethansk.HeyChat", run, checkExecutable);
    if (!binary) return receipt(request.id, "unavailable", null, "Could not verify the installed Hello Chat executable.");
  } catch {
    return receipt(request.id, "unavailable", null, "Could not verify the installed Hello Chat bundle.");
  }
  try {
    const response = await run(binary, ["--agent-control-v1"], { input: JSON.stringify(request), timeoutMs: 20_000 });
    if (response.code === 0) return parseReceipt(response.output, request.id);
  } catch { /* A lost receipt cannot prove the destination skipped the action. */ }
  return receipt(request.id, "unknown", null, "Hello Chat returned no valid receipt. Reuse this exact request ID, body and expiry to check the outcome.");
}

function shortcutEntries(output) {
  return String(output).split(/\r?\n/).flatMap(line => {
    const match = line.match(/^(.+) \(([a-f0-9-]+)\)$/i);
    return match && isControlId(match[2]) ? [{ name: match[1], id: match[2].toLowerCase() }] : [];
  });
}

const COMMAND = 1048576;
const SHIFT = 131072;
const MODIFIERS = new Map(Object.entries({ alt: 524288, option: 524288, ctrl: 262144, control: 262144,
  cmd: COMMAND, command: COMMAND, cmdorctrl: COMMAND, commandorcontrol: COMMAND, super: COMMAND, meta: COMMAND, shift: SHIFT }));
// Carbon virtual key codes, following Hello Chat's VoiceBridge.virtualKey mapping.
const NAMED_KEYS = new Map(Object.entries({
  return: 36, enter: 36, tab: 48, space: 49, spacebar: 49, backspace: 51, esc: 53, escape: 53,
  home: 115, pageup: 116, delete: 117, forwarddelete: 117, end: 119, pagedown: 121,
  left: 123, arrowleft: 123, right: 124, arrowright: 124,
  down: 125, arrowdown: 125, up: 126, arrowup: 126,
  f1: 122, f2: 120, f3: 99, f4: 118, f5: 96, f6: 97, f7: 98, f8: 100, f9: 101, f10: 109,
  f11: 103, f12: 111, f13: 105, f14: 107, f15: 113, f16: 106, f17: 64, f18: 79, f19: 80, f20: 90,
}));
const SHIFTED_KEY = new Map(Object.entries({ "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5",
  "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=", plus: "=", "{": "[", "}": "]",
  "|": "\\", ":": ";", '"': "'", "<": ",", ">": ".", "?": "/" }));
const CHARACTER_NAME = new Map(Object.entries({ grave: "`", backtick: "`", minus: "-", equal: "=", backslash: "\\",
  semicolon: ";", quote: "'", comma: ",", period: ".", slash: "/" }));

export function parseKey(key) {
  const parts = key.toLowerCase().split("+").map(part => part.trim());
  if (parts.length >= 3 && parts.at(-1) === "" && parts.at(-2) === "") parts.splice(-2, 2, "+");
  const literal = parts.pop();
  const code = NAMED_KEYS.get(literal) ?? null;
  const character = SHIFTED_KEY.get(literal) ?? CHARACTER_NAME.get(literal) ?? literal;
  const modifiers = parts.reduce((mask, part) => mask | (MODIFIERS.get(part) ?? 0), 0);
  if (parts.some(part => !MODIFIERS.has(part))) return null;
  if (code === null && (modifiers === 0 || !/^[a-z0-9`\-=[\]\\;',./]$/.test(character))) return null;
  const flags = modifiers | (SHIFTED_KEY.has(literal) ? SHIFT : 0);
  return { code, flags, character: code === null ? character : null };
}

function loadBindings(env) {
  // The desktop settings UI writes this file. Read the current configuration
  // and fail closed on disabled, ambiguous or unknown key shapes.
  const file = join(env.CODEX_HOME || env.HOME || homedir(), ...(env.CODEX_HOME ? [] : [".codex"]), "keybindings.json");
  let fd;
  try { fd = openSync(file, "r"); }
  catch (error) { if (error.code === "ENOENT") return []; throw error; }
  try {
    const buffer = Buffer.alloc(65_537);
    let bytes = 0;
    while (bytes < buffer.length) {
      const count = readSync(fd, buffer, bytes, buffer.length - bytes, null);
      if (count === 0) break;
      bytes += count;
    }
    if (bytes === buffer.length) throw new ControlError("unavailable", "The Codex keyboard configuration exceeds 64 KiB.");
    const entries = JSON.parse(buffer.subarray(0, bytes).toString("utf8"));
    if (!Array.isArray(entries)) throw new ControlError("unavailable", "Unrecognized Codex keyboard configuration format.");
    return entries.flatMap(entry => typeof entry?.command === "string" && (typeof entry.key === "string" || entry.key === null)
      ? [{ command: entry.command, key: entry.key, supported: entry.key !== null && parseKey(entry.key) !== null }] : []);
  } finally { closeSync(fd); }
}

export function nativeCodexControl({ env = process.env, platform = process.platform, run = runControlProcess, checkExecutable = accessSync, consoleUid = () => statSync("/dev/console").uid, getUid = () => process.getuid(), now = Date.now } = {}) {
  async function requireDesktop({ running = true } = {}) {
    if (platform !== "darwin" || getUid() !== consoleUid()) {
      throw new ControlError("unavailable", "This command needs the destination Mac's logged-in desktop user.");
    }
    const binary = await appBinary(CODEX_APP, "com.openai.codex", run, checkExecutable);
    if (!binary) throw new ControlError("unavailable", "The installed Codex desktop app could not be verified.");
    if (!running) return;
    const ps = await run("/bin/ps", ["-axo", "pid=,uid=,comm="], { timeoutMs: 3_000 });
    const matching = ps.output.toString("utf8").split("\n").flatMap(line => {
      const match = line.trim().match(/^(\d+)\s+(\d+)\s+(.+)$/);
      return match && Number(match[2]) === getUid() && match[3] === binary ? [Number(match[1])] : [];
    });
    if (ps.code !== 0 || matching.length !== 1) {
      throw new ControlError("unavailable", "Codex desktop is not running for the destination user.");
    }
    return matching[0];
  }

  async function listShortcuts() {
    await requireDesktop();
    const folders = await run("/usr/bin/shortcuts", ["list", "--folders", "--show-identifiers"], { timeoutMs: 5_000 });
    if (folders.code !== 0) throw new ControlError("unavailable", "macOS Shortcuts folders could not be read.");
    // `shortcuts list --folder-name` with a missing folder returns all user
    // shortcuts successfully. Prove the configured folder exists first.
    const matches = shortcutEntries(folders.output).filter(entry => entry.name === SHORTCUTS_FOLDER);
    if (matches.length !== 1) return { folder: SHORTCUTS_FOLDER, configured: false, commands: [] };
    const result = await run("/usr/bin/shortcuts", ["list", "--folder-name", matches[0].id, "--show-identifiers"], { timeoutMs: 5_000 });
    if (result.code !== 0) throw new ControlError("unavailable", "Could not read the Agent Bridge Shortcuts folder.");
    // Ensure the folder is still present after the read so a concurrent removal
    // cannot broaden the listing to every native shortcut.
    const after = await run("/usr/bin/shortcuts", ["list", "--folders", "--show-identifiers"], { timeoutMs: 5_000 });
    if (after.code !== 0 || !shortcutEntries(after.output).some(folder => folder.id === matches[0].id && folder.name === SHORTCUTS_FOLDER)) {
      throw new ControlError("conflict", "The Agent Bridge Shortcuts folder changed during discovery.");
    }
    return { folder: SHORTCUTS_FOLDER, configured: true, commands: shortcutEntries(result.output) };
  }

  return {
    requireDesktop,
    listShortcuts,
    listBindings: () => loadBindings(env),
    async runBinding(request, command, expectedKey) {
      const pid = await requireDesktop();
      const bindings = loadBindings(env);
      const registered = bindings.find(entry => entry.command === command && entry.key === expectedKey);
      if (!registered?.supported || bindings.some(entry => entry.command === command && !entry.key?.trim())) {
        throw new ControlError("conflict", "The current Codex keyboard settings do not have that enabled command and key pair.");
      }
      const parsed = parseKey(registered.key);
      const ambiguous = bindings.some(entry => {
        const other = entry.supported ? parseKey(entry.key) : null;
        return entry.command !== command && other?.code === parsed.code && other?.character === parsed.character && other?.flags === parsed.flags;
      });
      if (ambiguous) throw new ControlError("conflict", "The current key is assigned to multiple Codex commands.");
      let code = parsed.code;
      if (parsed.character) {
        const xcode = await run("/usr/bin/xcode-select", ["-p"], { timeoutMs: 2_000, maxBytes: 4_096 });
        if (xcode.code !== 0) throw new ControlError("unavailable", "The destination lacks the installed Swift tools needed to read its keyboard layout.");
        const layout = await run("/usr/bin/swift", [KEY_LAYOUT_SCRIPT, parsed.character], { timeoutMs: 20_000, maxBytes: 4_096 });
        const value = layout.output.toString("utf8").trim();
        if (layout.code !== 0 || !/^\d{1,3}$/.test(value) || Number(value) > 127) {
          throw new ControlError("unavailable", "The current macOS keyboard layout could not resolve that shortcut character.");
        }
        code = Number(value);
      }
      assertFreshRequest(request, now());
      if (JSON.stringify(loadBindings(env)) !== JSON.stringify(bindings)) {
        throw new ControlError("conflict", "Codex's saved keyboard bindings changed during the request.");
      }
      const post = await run("/usr/bin/osascript", ["-l", "JavaScript", KEY_DISPATCH_SCRIPT, String(pid), String(code),
        String(parsed.flags), String(request.expiresAt)], { timeoutMs: 8_000, maxBytes: 4_096 });
      if (post.code === 0) {
        const state = post.output.toString("utf8").trim();
        if (state === "sent") return receipt(request.id, "sent", { command, key: registered.key, pid }, "Key events were posted to the exact Codex process. The app action requires readback.");
        if (state === "expired") throw new ControlError("invalid", "The request expired before any key event was posted.");
        if (state === "background") throw new ControlError("unavailable", "Codex must already be the frontmost app for configured keyboard commands.");
        if (state === "permission") throw new ControlError("unavailable", "The running sender lacks macOS Accessibility permission to post keyboard events.");
      }
      return receipt(request.id, "unknown", { command, pid }, "No verified receipt from the native key dispatcher.");
    },
    async runShortcut(request, shortcutId) {
      const list = await listShortcuts();
      const shortcut = list.commands.find(command => command.id === shortcutId);
      if (!shortcut) throw new ControlError("unavailable", "Shortcut ID is not present in the Agent Bridge Shortcuts folder on this Mac.");
      assertFreshRequest(request, now());
      const result = await run("/usr/bin/shortcuts", ["run", shortcut.id], { timeoutMs: 20_000 });
      if (result.code !== 0) return receipt(request.id, "unknown", { shortcut }, "The shortcut did not return success. Its effects may have already run.");
      return receipt(request.id, "sent", { shortcut }, "macOS completed the shortcut invocation. The shortcut owns verification of its app action.");
    },
    async openLink(request, link, result) {
      // Launch Services can open the verified app as well as deliver to it. Found and fixed by GPT-6.2 Sol.
      await requireDesktop({ running: false });
      assertFreshRequest(request, now());
      const opened = await run("/usr/bin/open", ["-a", CODEX_APP, link], { timeoutMs: 8_000 });
      if (opened.code !== 0) return receipt(request.id, "unknown", result, "macOS did not confirm opening the Codex link.");
      return receipt(request.id, "sent", result, "macOS dispatched the link to Codex. Desktop state requires readback.");
    },
    async wakeFollowup(pid, threadId, broker, deadline) {
      if (!isControlId(threadId) || now() >= deadline || await requireDesktop() !== pid) {
        throw new ControlError("unavailable", "The destination desktop changed before the relay could start.");
      }
      const queued = await run(MACOS_DESKTOP_CODEX, ["queue", "--thread", threadId, `--message=${broker}`], {
        timeoutMs: Math.max(1, Math.min(6000, deadline - now())), maxBytes: 4096,
      });
      if (queued.code !== 0 || now() >= deadline || await requireDesktop() !== pid) {
        throw new ControlError("unavailable", "Codex could not safely queue and wake the temporary relay.");
      }
      const result = await run("/usr/bin/open", ["-g", "-a", CODEX_APP, `codex://threads/wake/${threadId}`], {
        timeoutMs: Math.max(1, Math.min(4000, deadline - now())), maxBytes: 4096,
      });
      if (result.code !== 0) throw new ControlError("unknown", "macOS did not confirm the background relay wake.");
    },
    async submitDraft(request, draft) {
      await requireDesktop({ running: false });
      assertFreshRequest(request, now());
      const stateDir = codexStateDir(env);
      mkdirSync(stateDir, { recursive: true, mode: 0o700 });
      const bindings = loadBindings(env);
      const reasoningKey = command => {
        const alternatives = bindings.filter(binding => binding.command === command);
        if (alternatives.length !== 1 || !alternatives[0].supported) return null;
        const parsed = parseKey(alternatives[0].key);
        if (!parsed || parsed.code === null) return null;
        if (bindings.some(other => {
          const otherKey = other.supported && other.command !== command ? parseKey(other.key) : null;
          return otherKey?.code === parsed.code && otherKey.flags === parsed.flags;
        })) return null;
        return { code: parsed.code, modifiers: parsed.flags };
      };
      const input = JSON.stringify({
        ...draft, appPath: CODEX_APP, expiresAt: request.expiresAt,
        lockPath: join(stateDir, "desktop-submit.lock"),
        increaseReasoning: reasoningKey("composer.increaseReasoningEffort"),
        decreaseReasoning: reasoningKey("composer.decreaseReasoningEffort"),
      });
      const response = await run("/usr/bin/swift", [DESKTOP_SUBMIT_SCRIPT], {
        input, timeoutMs: Math.max(1, Math.min(45_000, request.expiresAt * 1000 - now())), maxBytes: 256,
      });
      const status = response.code === 0 ? response.output.toString("utf8").trim() : "";
      if (status === "sent") return;
      const failure = Object.hasOwn(DESKTOP_SUBMIT_ERRORS, status) ? DESKTOP_SUBMIT_ERRORS[status] : null;
      if (failure) throw new ControlError(...failure);
      throw new ControlError("unknown", "Codex did not confirm Send. Check this request before retrying.");
    },
  };
}
