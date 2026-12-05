import { expirePendingPayload, runLocalRelayCommand, waitForNotificationGrant } from "./desktop-followup.js";

const [base, token, verb] = process.argv.slice(2);
try {
  if (verb === "expire") await expirePendingPayload(base, token);
  else {
    let result = runLocalRelayCommand(base, token, verb);
    if (verb === "claim" || verb === "review") result = await waitForNotificationGrant(base, result, verb);
    if (result) process.stdout.write(JSON.stringify(result));
  }
} catch {
  process.exitCode = 1;
}
