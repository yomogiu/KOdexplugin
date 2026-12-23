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
      CREATE TABLE IF NOT EXISTS thread_links(
        scope TEXT NOT NULL, archive_id TEXT NOT NULL, thread_id TEXT NOT NULL UNIQUE,
        PRIMARY KEY(scope,archive_id)
      );
      CREATE TABLE IF NOT EXISTS messages(scope TEXT REFERENCES sessions ON DELETE CASCADE, seq INTEGER, data TEXT NOT NULL, PRIMARY KEY(scope,seq));
      CREATE TABLE IF NOT EXISTS requests(scope TEXT REFERENCES sessions ON DELETE CASCADE, id TEXT, body TEXT NOT NULL, status TEXT NOT NULL, PRIMARY KEY(scope,id));
    `);
  }
  // The empty archive ID denotes this book's current conversation. Thread IDs
  // never enter reader payloads, archive JSON or companion exports.
  threadId(scope, archiveId = '') {
    return this.db.prepare('SELECT thread_id FROM thread_links WHERE scope=? AND archive_id=?')
      .get(scope, archiveId)?.thread_id ?? null;
  }
  *newestMessages(scope, remainingBytes = Infinity) {
    const rows = this.db.prepare('SELECT data FROM messages WHERE scope=? ORDER BY seq DESC');
    for (const row of rows.iterate(scope)) {
      // Stop an oversized archive before materializing an unbounded journal.
      // The archive store checks the final payload including its metadata.
      remainingBytes -= Buffer.byteLength(row.data) + 1;
      if (remainingBytes < 0) {
        throw Object.assign(new Error('Conversation exceeds the archive storage limit. Current conversation was kept.'), { status: 409 });
      }
      yield readPrivateRecord(row.data);
    }
  }
  request(scope, id) {
    const row = this.db.prepare('SELECT body,status FROM requests WHERE scope=? AND id=?').get(scope, id);
    if (!row) return;
    const request = readPrivateRecord(row.body);
    if (row.status !== 'accepted') request.error = 'Previous send was interrupted or failed. Your question was retained.';
    return request;
  }
  requestCount(scope) {
    return this.db.prepare('SELECT count(*) AS n FROM requests WHERE scope=?').get(scope).n;
  }
  restore(windowSize = 12) {
    return this.db.prepare('SELECT * FROM sessions').all().map(({ scope, origin, notice }) => {
      const rows = this.db.prepare('SELECT seq,data FROM messages WHERE scope=? ORDER BY seq DESC LIMIT ?').all(scope, windowSize);
      const nextSeq = rows.length ? rows[0].seq + 1 : 0;
      const messages = rows.reverse().map(r => readPrivateRecord(r.data));
      return { documentId: scope || null, origin, notice, messages, nextSeq, threadId: this.threadId(scope) };
    });
  }
  begin(scope, body, entries, offset, threadId) {
    transaction(this.db, () => {
      this.db.prepare('INSERT INTO sessions(scope,notice) VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET notice=excluded.notice').run(scope, interrupted);
      if (scope && threadId) {
        this.db.prepare(`INSERT INTO thread_links VALUES(?, '', ?)
          ON CONFLICT(scope,archive_id) DO UPDATE SET thread_id=excluded.thread_id`).run(scope, threadId);
      }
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
  replace(scope, record, savedArchiveId) {
    return transaction(this.db, () => {
      // A mutable native thread must only follow its latest snapshot. An older
      // snapshot must never resume a thread containing later questions.
      if (savedArchiveId) {
        this.db.prepare("UPDATE thread_links SET archive_id=? WHERE scope=? AND archive_id=''").run(savedArchiveId, scope);
      } else {
        this.db.prepare("DELETE FROM thread_links WHERE scope=? AND archive_id=''").run(scope);
      }
      this.db.prepare('DELETE FROM sessions WHERE scope=?').run(scope);
      if (!record) return null;
      this.db.prepare("UPDATE thread_links SET archive_id='' WHERE scope=? AND archive_id=?").run(scope, record.id);
      this.db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(scope, record.id, 'Reopened saved conversation.');
      const insert = this.db.prepare('INSERT INTO messages VALUES(?,?,?)');
      record.messages.forEach((entry, i) => insert.run(scope, i, JSON.stringify(entry)));
      return this.threadId(scope);
    });
  }
  close() { this.db.close(); }
}
