import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

test('fresh reader pairing directs the user to the restricted login launcher', async t => {
  const root = await mkdtemp(join(tmpdir(), 'kodex-setup-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  // Setup only inspects the binary header. Never start a model or touch a real profile.
  const binary = join(root, 'synthetic-codex');
  await writeFile(binary, Buffer.from('cffaedfe', 'hex'));
  const output = execFileSync(process.execPath, [fileURLToPath(new URL('../setup.mjs', import.meta.url)), '127.0.0.1'],
    { cwd: root, encoding: 'utf8', env: { ...process.env, CODEX_BIN: binary } });
  assert.match(output, /^\.\/sign-in\.command$/m);
  assert.doesNotMatch(output, /CODEX_HOME=|\bcodex login\b/);
});
