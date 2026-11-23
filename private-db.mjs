import { DatabaseSync } from 'node:sqlite';
import { constants, openSync, closeSync, fstatSync } from 'node:fs';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { privateDirectory } from './security.mjs';

export function privateDatabase(directory, name) {
  const path = join(privateDirectory(directory), name);
  const fd = openSync(path, constants.O_CREAT | constants.O_RDWR | constants.O_NOFOLLOW | constants.O_NONBLOCK, 0o600);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || stat.nlink !== 1 || stat.uid !== process.getuid() || (stat.mode & 0o077)) throw new Error('Unsafe private database');
  } finally { closeSync(fd); }
  const db = new DatabaseSync(path);
  try {
    db.exec('PRAGMA synchronous=FULL; PRAGMA fullfsync=ON; PRAGMA foreign_keys=ON');
    return db;
  } catch (e) { db.close(); throw e; }
}

export function transaction(db, action) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = action();
    db.exec('COMMIT');
    return result;
  } catch (e) { db.exec('ROLLBACK'); throw e; }
}

// An OS-managed SQLite write lock spans the filesystem mutation and is released
// even if a pairing CLI process is killed. Do not block the bridge event loop.
export async function withPairingLock(root, action) {
  const db = privateDatabase(root, 'companion-lock.sqlite');
  try {
    const deadline = Date.now() + 5000;
    for (;;) {
      try { db.exec('BEGIN IMMEDIATE'); break; }
      catch (e) {
        if (e.errcode !== 5 || Date.now() >= deadline) throw e;
        await delay(15);
      }
    }
    return await action();
  } finally { db.close(); }
}
