import { expirePendingPayload, runLocalRelayCommand } from "./desktop-followup.js";

const [base, token, verb] = process.argv.slice(2);
try {
  if (verb === "expire") await expirePendingPayload(base, token);
  else {
    const result = runLocalRelayCommand(base, token, verb);
    if (result) process.stdout.write(JSON.stringify(result));
  }
} catch {
  process.exitCode = 1;
}
