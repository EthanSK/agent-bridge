#!/usr/bin/env node
// Verify the installed layout with synthetic state and no system Node on PATH. — GPT-6.1 Sol
import assert from 'node:assert/strict';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {spawn, execFileSync} from 'node:child_process';
const app = resolve(process.argv[2]);
const resources = join(app, 'Contents/Resources');
const home = mkdtempSync(join(tmpdir(), 'agent-bridge-package-'));
const env = {HOME: home, AGENT_BRIDGE_HOME: join(home, '.agent-bridge'), PATH: '/usr/bin:/bin:/usr/sbin:/sbin', AGENT_BRIDGE_AUTO_UPDATE_CHECK: '0'};
try {
  const version = JSON.parse(readFileSync(join(resources, 'runtime/mcp-server/package.json'))).version;
  assert.equal(execFileSync(join(resources, 'bin/agent-bridge'), ['version'], {env, encoding:'utf8'}).trim(), `agent-bridge ${version}`);
  const manifest = JSON.parse(readFileSync(join(resources, 'runtime/mcp-server/.mcp.json')));
  assert.equal(manifest.mcpServers['agent-bridge'].command, '${CLAUDE_PLUGIN_ROOT}/../../bin/agent-bridge-mcp');
  const child = spawn(join(resources, 'bin/agent-bridge-mcp'), [], {env, stdio: ['pipe','pipe','pipe']});
  await new Promise((resolveResult, reject) => {
    let output = '';
    let errors = '';
    child.stderr.on('data', bytes => { errors = (errors + bytes.toString()).slice(-2000); });
    const deadline = setTimeout(() => reject(new Error('Packaged MCP initialization timed out')), 15000);
    child.stdout.on('data', bytes => {
      output += bytes.toString();
      for (const line of output.split('\n').slice(0,-1)) {
        let result; try { result = JSON.parse(line); } catch { continue; }
        if (result.id === 1) {
          clearTimeout(deadline);
          try { assert.equal(result.result.serverInfo.version, version); resolveResult(); } catch (error) { reject(error); }
        }
      }
    });
    child.on('error', error => {clearTimeout(deadline); reject(error);});
    child.on('exit', code => {clearTimeout(deadline); reject(new Error(`Packaged MCP exited before initialization (${code}): ${errors}`));});
    child.stdin.write(JSON.stringify({jsonrpc:'2.0',id:1,method:'initialize',params:{protocolVersion:'2024-11-05',capabilities:{},clientInfo:{name:'package-check',version:'1'}}})+'\n');
  }).finally(() => {child.kill('SIGKILL');});
  console.log(`Packaged CLI and MCP ${version} passed without a checkout or system Node.`);
} finally {rmSync(home, {recursive:true, force:true});}
