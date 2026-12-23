import { execFileSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, realpathSync, renameSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

process.umask(0o077);
const root = fileURLToPath(new URL('./', import.meta.url));
const output = join(root, 'outputs');
const target = join(output, 'KOdex.app');
const runtime = process.argv[2] ? realpathSync(resolve(process.argv[2])) : root;
if (process.argv.length > 3 || (process.argv[2] && !existsSync(join(runtime, '.private/bridge.json')))) {
  throw new Error('Use node build-menu.mjs [paired-bridge-folder]');
}
mkdirSync(output, { recursive: true });
const stage = mkdtempSync(join(output, '.menu-'));
const app = join(stage, 'KOdex.app');
const contents = join(app, 'Contents');
const bridge = join(contents, 'Resources/bridge');
const gui = join(contents, 'MacOS/KOdex');
const worker = join(contents, 'Helpers/voice-worker');
const run = (exe, args) => execFileSync(exe, args, { cwd: root, stdio: 'inherit' });
const swift = ['-O', '-parse-as-library', '-module-cache-path', join(root, '.local/menu-swift-cache'),
  '-target', 'arm64-apple-macosx26.0', 'voice/Voice.swift'];
try {
  for (const dir of ['Helpers','MacOS','Resources/bridge/obsidian-kodex']) mkdirSync(join(contents, dir), { recursive: true });
  const plist = join(contents, 'Info.plist');
  copyFileSync(join(root, 'voice/menu/Info.plist'), plist);
  // Only a path hint, never bundle the pairing, runtime state or executables from that directory.
  if (existsSync(join(runtime, '.private/bridge.json'))) {
    run('/usr/bin/plutil', ['-insert', 'KOdexRuntime', '-string', runtime, plist]);
  }
  for (const file of ['server.mjs','archives.mjs','bridge.mjs','companion.mjs','egress.mjs',
    'export-queue.mjs','private-db.mjs','recognition.mjs','security.mjs','voice.mjs',
    'menu-voice.mjs','working-chats.mjs','obsidian-kodex/protocol.cjs']) {
    copyFileSync(join(root, file), join(bridge, file));
  }
  run('/usr/bin/swiftc', [...swift, '-o', worker,
    ...['-sectcreate','__TEXT','__info_plist','voice/Info.plist'].flatMap(arg => ['-Xlinker',arg])]);
  chmodSync(worker, 0o700);
  run('/usr/bin/codesign', ['--force','--sign','-',worker]);
  run('/usr/bin/swiftc', [...swift, '-D', 'MENU_APP', 'voice/menu/Bridge.swift', 'voice/menu/TerminalBridge.swift', 'voice/menu/BookMic.swift', 'voice/menu/Menu.swift', '-o', gui]);
  const icon = join(stage, 'make-icon');
  run('/usr/bin/swiftc', ['-module-cache-path', join(root, '.local/menu-swift-cache'), 'voice/menu/BookMic.swift', 'voice/menu/Icon.swift', '-o', icon]);
  run(icon, [join(contents, 'Resources/KOdex.icns')]);
  run('/usr/bin/codesign', ['--force','--sign','-',app]);
  run('/usr/bin/codesign', ['--verify','--deep','--strict',app]);
  run(worker, ['--check']);
  run(gui, ['--check']);
  const previous = join(stage, 'previous.app');
  if (existsSync(target)) renameSync(target, previous);
  try { renameSync(app, target); }
  catch (error) {
    if (existsSync(previous)) renameSync(previous, target);
    throw error;
  }
  console.log(target);
} finally {
  if (!existsSync(join(stage,'previous.app')) || existsSync(target)) rmSync(stage, {recursive:true,force:true});
}
