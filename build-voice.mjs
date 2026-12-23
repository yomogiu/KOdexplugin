import { execFileSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { privateDirectory } from './security.mjs';

process.umask(0o077);
const check = process.argv[2] === '--check';
const root = check ? mkdtempSync(join(tmpdir(), 'kodex-voice-')) : privateDirectory(resolve('.private'));
const source = fileURLToPath(new URL('./voice/', import.meta.url));
const binary = join(root, 'voice-worker');
try {
  const cache = join(root, 'swift-cache');
  mkdirSync(cache, { recursive: true, mode: 0o700 });
  execFileSync('/usr/bin/swiftc', ['-O', '-parse-as-library', '-module-cache-path', cache,
    '-target', 'arm64-apple-macosx26.0', join(source, 'Voice.swift'), '-o', binary,
    ...['-sectcreate', '__TEXT', '__info_plist', join(source, 'Info.plist')].flatMap(arg => ['-Xlinker', arg])
  ], { stdio: 'inherit' });
  chmodSync(binary, 0o700);
  execFileSync(binary, check ? ['--check'] : ['--setup', join(root, 'voice-input.json')], { stdio: 'inherit' });
} finally {
  if (check) rmSync(root, { recursive: true, force: true });
}
