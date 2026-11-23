import { privateDatabase, transaction } from './private-db.mjs';

const interrupted = 'The bridge stopped during this reply. Your question was saved. Send a follow-up to continue.';

function readPrivateRecord(raw) {
  // JSON.parse errors may quote the stored prompt in the bridge startup log.
  try {
    const value = JSON.parse(raw);
    if (value && typeof value === 'object' && !Array.isArray(value)) return value;
  } catch { /* Report only the recovery error below. */ }
  throw new Error('Invalid working chat record. The private database was preserved.');
}

export class WorkingChats {
  constructor(root) {
    this.db = privateDatabase(root, 'working-chats.sqlite');
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS sessions(scope TEXT PRIMARY KEY, origin TEXT, notice TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS messages(scope TEXT REFERENCES sessions ON DELETE CASCADE, seq INTEGER, data TEXT NOT NULL, PRIMARY KEY(scope,seq));
      CREATE TABLE IF NOT EXISTS requests(scope TEXT REFERENCES sessions ON DELETE CASCADE, id TEXT, body TEXT NOT NULL, status TEXT NOT NULL, PRIMARY KEY(scope,id));
    `);
  }
  restore() {
    return this.db.prepare('SELECT * FROM sessions').all().map(({ scope, origin, notice }) => {
      const messages = this.db.prepare('SELECT data FROM messages WHERE scope=? ORDER BY seq').all(scope).map(r => readPrivateRecord(r.data));
      const requests = this.db.prepare('SELECT * FROM requests WHERE scope=?').all(scope).map(r => {
        const request = readPrivateRecord(r.body);
        if (r.status !== 'accepted') request.error = 'Previous send was interrupted or failed. Your question was retained.';
        return [r.id, request];
      });
      return { documentId: scope || null, origin, notice, messages, requests };
    });
  }
  begin(scope, body, entries, offset) {
    transaction(this.db, () => {
      this.db.prepare('INSERT INTO sessions(scope,notice) VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET notice=excluded.notice').run(scope, interrupted);
      const insert = this.db.prepare('INSERT INTO messages VALUES(?,?,?)');
      entries.forEach((entry, i) => insert.run(scope, offset + i, JSON.stringify(entry)));
      this.db.prepare("INSERT INTO requests VALUES(?,?,?,'starting')").run(scope, body.requestId, JSON.stringify(body));
    });
  }
  accepted(scope, id) {
    this.db.prepare("UPDATE requests SET status='accepted' WHERE scope=? AND id=?").run(scope, id);
  }
  finish(scope, id, offset, answer, notice, status) {
    transaction(this.db, () => {
      this.db.prepare('UPDATE messages SET data=? WHERE scope=? AND seq=?').run(JSON.stringify(answer), scope, offset);
      this.db.prepare('UPDATE sessions SET notice=? WHERE scope=?').run(notice, scope);
      this.db.prepare('UPDATE requests SET status=? WHERE scope=? AND id=?').run(status, scope, id);
    });
  }
  replace(scope, record) {
    transaction(this.db, () => {
      this.db.prepare('DELETE FROM sessions WHERE scope=?').run(scope);
      if (!record) return;
      this.db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(scope, record.id, 'Reopened saved conversation. Follow-ups use recent saved context.');
      const insert = this.db.prepare('INSERT INTO messages VALUES(?,?,?)');
      record.messages.forEach((entry, i) => insert.run(scope, i, JSON.stringify(entry)));
    });
  }
  close() { this.db.close(); }
}
