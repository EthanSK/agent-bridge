import { CodexAppServerClient } from "./app-server-client.js";
import { cleanFollowup, runLocalRelayCommand, verifyRelayArchive } from "./desktop-followup.js";

const [base, token, verb] = process.argv.slice(2);
let client;
const rpc = (method, params) => client.request(method, params, { timeoutMs: 4000 });
try {
  if (verb === "finish") runLocalRelayCommand(base, token, verb);
  if (verb === "cleanup" || verb === "finish") {
    client = await CodexAppServerClient.spawn({ clientName: "agent-bridge-desktop-relay-cleanup" });
    await client.initialize({ timeoutMs: 8000 });
    if (verb === "cleanup") await cleanFollowup(base, token, rpc);
    else await verifyRelayArchive(base, token, rpc);
  } else {
    const result = runLocalRelayCommand(base, token, verb);
    if (result) process.stdout.write(JSON.stringify(result));
  }
} catch {
  process.exitCode = 1;
} finally {
  if (client) await client.close();
}
