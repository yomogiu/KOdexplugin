import { privateDatabase, transaction } from './private-db.mjs';
import protocol from './obsidian-kodex/protocol.cjs';

const { record, check, keys } = protocol;

export class ExportQueue {
  constructor(root, limits) {
    this.db = privateDatabase(root, 'obsidian-exports.sqlite');
    this.limits = limits;
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS exports(
        seq INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, destination TEXT NOT NULL,
        status TEXT NOT NULL CHECK(status IN ('pending','delivered','blocked')), bytes INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS delivery ON exports(destination,status,seq);
      CREATE TABLE IF NOT EXISTS payloads(id TEXT PRIMARY KEY REFERENCES exports(id), body TEXT NOT NULL);
    `);
  }
  async migrate(readLegacy) {
    const { user_version: version } = this.db.prepare('PRAGMA user_version').get();
    if (version === 1) return;
    check(version === 0, 'Unsupported export queue version');
    const legacy = await readLegacy();
    transaction(this.db, () => {
      if (this.db.prepare('PRAGMA user_version').get().user_version === 1) return;
      if (legacy !== undefined) {
        check(keys(legacy, ['version','entries']) && legacy.version === 1 && Array.isArray(legacy.entries) && legacy.entries.length <= 500, 'Invalid legacy export queue');
        for (const entry of legacy.entries) {
          check(keys(entry, ['record','status']) && ['pending','delivered'].includes(entry.status), 'Invalid legacy delivery status');
          this.insert(record(entry.record), entry.status);
        }
      }
      this.db.exec('PRAGMA user_version=1');
    });
  }
  insert(item, status) {
    const body = JSON.stringify(item);
    this.db.prepare('INSERT INTO exports(id,destination,status,bytes) VALUES(?,?,?,?)').run(item.id, item.destinationId, status, Buffer.byteLength(body));
    this.db.prepare('INSERT INTO payloads VALUES(?,?)').run(item.id, body);
  }
  lookup(id) { return this.db.prepare('SELECT id,status FROM exports WHERE id=?').get(id); }
  add(item) {
    return transaction(this.db, () => {
      const existing = this.lookup(item.id);
      if (existing) return existing;
      const usage = this.db.prepare(`
        SELECT count(*) AS total, count(*) FILTER (WHERE status != 'delivered') AS pending,
               coalesce(sum(bytes), 0) AS bytes FROM exports
      `).get();
      if (usage.total >= this.limits.maxEntries || usage.pending >= this.limits.maxPending ||
          usage.bytes + Buffer.byteLength(JSON.stringify(item)) > this.limits.maxBytes) {
        throw Object.assign(new Error('Export queue is full; existing exports were retained'), { status: 409 });
      }
      this.insert(item, 'pending');
      return { id: item.id, status: 'pending' };
    });
  }
  counts(destination) {
    const rows = this.db.prepare("SELECT status,count(*) AS n FROM exports WHERE destination=? AND status IN ('pending','blocked') GROUP BY status").all(destination);
    const count = s => rows.find(row => row.status === s)?.n || 0;
    return { pendingCount: count('pending') + count('blocked'), blockedCount: count('blocked') };
  }
  pending(destination) {
    const row = this.db.prepare("SELECT body FROM payloads WHERE id=(SELECT id FROM exports WHERE destination=? AND status='pending' ORDER BY seq LIMIT 1)").get(destination);
    return { ...this.counts(destination), record: row ? record(JSON.parse(row.body)) : null };
  }
  setStatus(destination, id, status) {
    const updated = this.db.prepare("UPDATE exports SET status=CASE WHEN status='delivered' THEN status ELSE ? END WHERE destination=? AND id=? RETURNING id,status").get(status, destination, id);
    if (!updated) throw Object.assign(new Error('Export not found'), { status: 404 });
    return updated;
  }
  retryBlocked(destination) {
    this.db.prepare("UPDATE exports SET status='pending' WHERE destination=? AND status='blocked'").run(destination);
    return this.counts(destination);
  }
  close() { this.db.close(); }
}
