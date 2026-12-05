import { spawn } from "node:child_process";

export const MAX_CONTROL_REQUEST = 65_536;
export const MAX_CONTROL_RECEIPT = 524_288;
const MAX_REQUEST_AGE_SECONDS = 120;
const STATES = new Set(["confirmed", "sent", "accepted", "invalid", "conflict", "unavailable", "unknown"]);
const ID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const utf8 = new TextDecoder("utf-8", { fatal: true });

export class ControlError extends Error {
  constructor(state, message) {
    super(message);
    this.state = state;
  }
}

export function isControlId(value) {
  return typeof value === "string" && ID.test(value);
}

export function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

export function assertValidRequest(request) {
  if (!isObject(request) || request.version !== 1 || !isControlId(request.id)
      || !Number.isFinite(request.expiresAt) || !isObject(request.arguments)
      || typeof request.operation !== "string" || !/^[a-zA-Z][a-zA-Z0-9_.-]{0,79}$/.test(request.operation)
      || Object.keys(request).some(key => !["version", "id", "expiresAt", "operation", "arguments"].includes(key))) {
    throw new ControlError("invalid", "Expected a version 1 request with a UUID, Unix expiry, operation, and arguments object.");
  }
  if (Buffer.byteLength(JSON.stringify(request)) > MAX_CONTROL_REQUEST) {
    throw new ControlError("invalid", "Control request exceeds 64 KiB.");
  }
}

export function assertFreshRequest(request, now = Date.now()) {
  const seconds = now / 1000;
  if (request.expiresAt <= seconds || request.expiresAt > seconds + MAX_REQUEST_AGE_SECONDS) {
    throw new ControlError("invalid", "Request expiry must be within the next 120 seconds.");
  }
}

export function receipt(id, state, result = null, message) {
  return { version: 1, id, state, result, ...(message === undefined ? {} : { message }) };
}

export function parseReceipt(bytes, id) {
  if (bytes.length > MAX_CONTROL_RECEIPT + 1) throw new Error("Control receipt exceeds 512 KiB.");
  const result = JSON.parse(utf8.decode(bytes));
  if (!isObject(result) || result.version !== 1 || !isControlId(result.id) || result.id.toLowerCase() !== id.toLowerCase() || !STATES.has(result.state)
      || !Object.hasOwn(result, "result") || (result.message !== undefined && typeof result.message !== "string")) {
    throw new Error("Invalid or uncorrelated control receipt.");
  }
  return result;
}

export async function readControlInput(stream, maxBytes = MAX_CONTROL_REQUEST) {
  const parts = [];
  let size = 0;
  for await (const chunk of stream) {
    const bytes = Buffer.from(chunk);
    size += bytes.length;
    if (size > maxBytes) throw new ControlError("invalid", "Control request exceeds 64 KiB.");
    parts.push(bytes);
  }
  return JSON.parse(utf8.decode(Buffer.concat(parts, size)));
}

/** Fixed executable + argv. Collect bytes before decoding so split UTF-8 is preserved. */
export function runControlProcess(executable, argv, { input = null, timeoutMs, maxBytes = MAX_CONTROL_RECEIPT + 1, env = process.env }) {
  return new Promise((resolve, reject) => {
    const child = spawn(executable, argv, { env, windowsHide: true, stdio: ["pipe", "pipe", "ignore"] });
    const chunks = [];
    let size = 0;
    const stop = error => {
      clearTimeout(timer);
      child.kill("SIGKILL");
      reject(error);
    };
    const timer = setTimeout(() => stop(new Error("Control command timed out.")), timeoutMs);
    child.on("error", stop);
    child.stdin.on("error", () => {}); // Exit/receipt decides whether the peer accepted the request.
    child.stdout.on("data", bytes => {
      size += bytes.length;
      if (size > maxBytes) stop(new Error("Control command output exceeded its limit."));
      else chunks.push(bytes);
    });
    child.on("close", code => {
      clearTimeout(timer);
      if (size <= maxBytes) resolve({ code, output: Buffer.concat(chunks, size) });
    });
    child.stdin.end(input);
  });
}
