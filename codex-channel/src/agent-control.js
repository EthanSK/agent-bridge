import { existsSync } from "node:fs";
import { join } from "node:path";
import { dispatchCodex } from "./codex-control.js";
import { dispatchHelloChat } from "./native-control.js";
import { assertValidRequest, ControlError, isControlId, isObject, MAX_CONTROL_RECEIPT, MAX_CONTROL_REQUEST, parseReceipt, readControlInput, receipt, runControlProcess } from "./control-protocol.js";
import { configFilePath, identityFilePath, keysDirPath, machineNameFilePath } from "./paths.js";
import { isLocalMachineName, localMachineName, resolvePairedMachine, SSH_KEY_ONLY_OPTIONS } from "./vendor/openclaw-outbound.js";

const REMOTE_COMMAND = 'sh -c \'export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; command -v agent-bridge >/dev/null || exit 127; agent-bridge codex control --help </dev/null >/dev/null 2>&1 || exit 78; exec agent-bridge codex control --receive\'';
const MAX_TRANSPORT_REQUEST = MAX_CONTROL_REQUEST + 1_024;
const ADAPTERS = new Set(["codex", "hchat"]);

function localNameOptions(env) {
  return { env, nameFilePath: machineNameFilePath(env), identityPath: identityFilePath(env) };
}

function validMachineName(name) {
  return typeof name === "string" && /^[\p{L}\p{N}_][\p{L}\p{N}_.-]{0,126}$/u.test(name) && !name.includes("..");
}

function validateAdapter(adapter) {
  if (!ADAPTERS.has(adapter)) throw new ControlError("invalid", "Adapter must be codex or hchat.");
}

function handledError(request, error) {
  if (!isControlId(request?.id)) throw error;
  return receipt(request.id, error instanceof ControlError ? error.state : "unknown", null,
    error instanceof ControlError ? error.message : "No confirmed result from Agent Bridge. Keep the original request ID, body and expiry.");
}

/** Called directly on the target. This entry point cannot initiate another SSH hop. */
export async function receiveControl(payload, { env = process.env, codex = dispatchCodex, hchat = dispatchHelloChat } = {}) {
  const request = payload?.request;
  try {
    if (!isObject(payload) || Object.keys(payload).some(key => !["adapter", "request", "sender"].includes(key)) || !validMachineName(payload.sender)) {
      throw new ControlError("invalid", "Invalid Agent Bridge transport envelope.");
    }
    validateAdapter(payload.adapter);
    assertValidRequest(request);
    if (payload.adapter === "hchat") return await hchat(request);
    return await codex(request, { env, sender: payload.sender, machine: localMachineName(localNameOptions(env)) });
  } catch (error) {
    return handledError(request, error);
  }
}

export async function dispatchAgentControl(machine, adapter, request, {
  env = process.env, run = runControlProcess, receive = receiveControl, resolvePeer = resolvePairedMachine,
} = {}) {
  try {
    validateAdapter(adapter);
    assertValidRequest(request);
    if (!validMachineName(machine)) throw new ControlError("invalid", "Use local or an exact paired machine name.");
    const nameOptions = localNameOptions(env);
    const payload = { adapter, request, sender: localMachineName(nameOptions) };
    if (isLocalMachineName(machine, nameOptions)) return await receive(payload, { env });

    const peer = resolvePeer(machine, configFilePath(env));
    if (!peer?.host) throw new ControlError("unavailable", "Destination is not a paired Agent Bridge machine.");
    const key = peer.identityFile ?? peer.key ?? join(keysDirPath(env), `agent-bridge_${machine}`);
    if (!existsSync(key)) throw new ControlError("unavailable", "The destination's configured Bridge SSH key is unavailable.");
    const host = peer.internetHost || peer.host;
    const port = peer.internetHost ? peer.internetPort ?? 22 : peer.port ?? 22;
    if (typeof peer.user !== "string" || !/^[A-Za-z0-9_.-]+$/.test(peer.user) || !/^[a-zA-Z0-9_.:\[\]%-]+$/.test(host)
        || !Number.isInteger(Number(port)) || Number(port) < 1 || Number(port) > 65_535) {
      throw new ControlError("unavailable", "The paired destination has an invalid SSH endpoint.");
    }
    // Use the same authenticated pairing/key and preferred endpoint as message
    // delivery. The remote shell only sees a constant. All request data is stdin.
    // Never retry a command that might have reached the destination.
    const ssh = await run("ssh", ["-T", "-i", key, "-o", "IdentitiesOnly=yes", ...SSH_KEY_ONLY_OPTIONS, "-o", "BatchMode=yes",
      "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10", "-p", String(port),
      "--", `${peer.user}@${host}`, REMOTE_COMMAND], { input: JSON.stringify(payload), timeoutMs: 45_000, env });
    if (ssh.code === 127) throw new ControlError("unavailable", "The paired Mac could not find the Agent Bridge CLI.");
    if (ssh.code === 78) throw new ControlError("unavailable", "The paired Mac's installed Agent Bridge CLI does not expose control protocol v1.");
    if (ssh.code !== 0) throw new ControlError("unknown", "No confirmed result from the paired Mac. Retry only the exact same request ID, body and expiry.");
    return parseReceipt(ssh.output, request.id);
  } catch (error) {
    return handledError(request, error);
  }
}

// Local application API. Notification authentication is performed by the
// signed running H Chat when the exact native relay claims the send. The
// paired receiver does not accept this envelope or choose an authorizer.
export async function dispatchNotificationFollowup(payload, { env = process.env, codex = dispatchCodex } = {}) {
  const { request, eventID, instance } = payload ?? {};
  try {
    if (!isObject(payload) || Object.keys(payload).some(key => !["request", "eventID", "instance"].includes(key))
        || !isControlId(eventID) || !isControlId(instance)) {
      throw new ControlError("invalid", "Expected notification event and instance UUIDs.");
    }
    assertValidRequest(request);
    if (request.operation !== "desktop.submit" || !isControlId(request.arguments.threadId)
        || Object.keys(request.arguments).some(key => !["threadId", "prompt"].includes(key))) {
      throw new ControlError("invalid", "Expected one exact local desktop follow-up.");
    }
    return await codex(request, {
      env, sender: localMachineName(localNameOptions(env)),
      notification: { eventID: eventID.toLowerCase(), instance: instance.toLowerCase(), requestId: request.id.toLowerCase() },
    });
  } catch (error) {
    return handledError(request, error);
  }
}

export async function runControlCli(argv, stdin = process.stdin, stdout = process.stdout, stderr = process.stderr) {
  if (argv.length === 0 || (argv.length === 1 && ["--help", "-h"].includes(argv[0]))) {
    stdout.write("Usage: agent-bridge control <local|paired-machine> <codex|hchat> < request.json\n"
      + "Send one JSON object with version:1, a UUID id, expiresAt (Unix seconds), operation, and arguments.\n"
      + "Start with operation 'capabilities' and an empty arguments object.\n");
    return 0;
  }
  try {
    const receiving = argv.length === 1 && argv[0] === "--receive";
    const notification = argv.length === 1 && argv[0] === "--notification-followup";
    if (!receiving && !notification && argv.length !== 2) throw new Error("Expected a destination machine and adapter. Run agent-bridge control --help.");
    const input = await readControlInput(stdin, receiving || notification ? MAX_TRANSPORT_REQUEST : MAX_CONTROL_REQUEST);
    let result = notification ? await dispatchNotificationFollowup(input)
      : receiving ? await receiveControl(input) : await dispatchAgentControl(argv[0], argv[1], input);
    let text = JSON.stringify(result);
    if (Buffer.byteLength(text) > MAX_CONTROL_RECEIPT) {
      result = receipt(result.id, "unavailable", null, "Control result exceeds 512 KiB. Use a smaller history or list page.");
      text = JSON.stringify(result);
    }
    stdout.write(`${text}\n`);
    return 0;
  } catch (error) {
    stderr.write(`error: ${error instanceof ControlError ? error.message : "Could not read the control request. Check the CLI arguments and UTF-8 JSON format."}\n`);
    return 2;
  }
}
