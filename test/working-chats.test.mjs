import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { ChatRegistry } from '../bridge.mjs';
import { DiskArchives } from '../archives.mjs';
import { WorkingChats } from '../working-chats.mjs';

const book = 'd'.repeat(32);
const body = { text: 'Synthetic passage', displayText: 'A question', requestId: 'working-test-0001' };
class Model extends EventEmitter {
  calls = [];
  async request(method, params) {
    this.calls.push({ method, params });
    if (method === 'thread/start') return { thread: { id:'thread' }, sandbox:{ type:'readOnly', networkAccess:false }, approvalPolicy:'never' };
    return { turn:{ id:'turn' } };
  }
  complete() {
    this.emit('notification', { method:'item/completed', params:{ threadId:'thread', item:{ id:'answer', type:'agentMessage', text:'Saved answer' } } });
    this.emit('notification', { method:'turn/completed', params:{ threadId:'thread', turn:{ status:'completed' } } });
  }
}
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'kodex-working-'));
  let working;
  t.after(async () => { working?.close(); await rm(root, { recursive:true, force:true }); });
  return () => {
    working?.close();
    working = new WorkingChats(root);
    const rpc = new Model(), archives = new DiskArchives(join(root,'archives'));
    return { rpc, working, chats:new ChatRegistry(rpc,'/empty',[],{ working, archives }) };
  };
}

test('completed answers, general chat, accepted retry IDs and archive transitions survive restart', async t => {
  const restart = await fixture(t);
  let { chats, rpc } = restart();
  await chats.prompt(body,book); rpc.complete();
  await chats.prompt({ ...body, text:'General' }); rpc.complete();
  ({ chats, rpc } = restart());
  const expected = [{ role:'user', text:'A question' }, { role:'assistant', text:'Saved answer' }];
  assert.deepEqual(chats.snapshot(book).messages,expected);
  assert.equal(chats.snapshot().messages.length,2);
  assert.deepEqual((await chats.prompt(body,book)).messages,expected);
  assert.equal(rpc.calls.length,0);
  await chats.prompt({ text:'Follow-up',requestId:'working-test-0002' },book);
  assert.match(rpc.calls.at(-1).params.input[0].text,/Synthetic passage/);
  rpc.complete(); await chats.reset(book);
  const [archive] = (await chats.history(book)).archives;
  ({ chats } = restart());
  assert.equal(chats.snapshot(book).messages.length,0);
  await chats.reopen({ archiveId:archive.id },book);
  ({ chats } = restart());
  assert.equal(chats.snapshot(book).messages.length,4);
  await chats.reset(); assert.equal(restart().chats.snapshot().messages.length,0);
});

test('corrupt stored messages and requests report a recovery error without quoting their contents', async t => {
  const restart = await fixture(t);
  const { working, chats } = restart();
  await chats.prompt(body, book);
  const marker = 'SyntheticPrivateText';
  for (const [table, column] of [['messages', 'data'], ['requests', 'body']]) {
    const row = working.db.prepare(`SELECT rowid, ${column} AS original FROM ${table} LIMIT 1`).get();
    const update = working.db.prepare(`UPDATE ${table} SET ${column}=? WHERE rowid=?`);
    update.run(marker, row.rowid);
    assert.throws(() => working.restore(), error => {
      assert.match(error.message, /Invalid working chat record/);
      assert.ok(!error.stack.includes(marker));
      assert.equal(error.cause, undefined);
      return true;
    });
    assert.equal(working.db.prepare(`SELECT ${column} AS value FROM ${table} WHERE rowid=?`).get(row.rowid).value, marker);
    update.run(row.original, row.rowid);
  }
});

test('an accepted but unfinished request recovers without a second model call', async t => {
  const restart = await fixture(t);
  await restart().chats.prompt(body,book);
  const { chats,rpc } = restart();
  const state = await chats.prompt(body,book);
  assert.equal(state.active,false); assert.match(state.notice,/stopped/);
  assert.equal(state.messages[0].text,body.displayText); assert.equal(rpc.calls.length,0);
});

test('overlapping retry cannot acknowledge a pending send which subsequently fails', async t => {
  const restart = await fixture(t), { chats,rpc } = restart();
  let fail;
  rpc.request = () => new Promise((_,reject) => { fail = reject; });
  const first = chats.prompt(body,book);
  await assert.rejects(chats.prompt(body,book),{ status:409 });
  fail(new Error('Startup failed'));
  await assert.rejects(first,/Startup failed/);
  await assert.rejects(chats.prompt(body,book),/Send failed/);
});

test('intents with unknown dispatch outcome are retained and never automatically submitted', async t => {
  const restart = await fixture(t);
  const { working } = restart();
  working.begin(book,body,[{ role:'user',text:body.text },{ role:'assistant',text:'' }],0);
  const { chats,rpc } = restart();
  await assert.rejects(chats.prompt(body,book),/interrupted/);
  assert.equal(chats.snapshot(book).messages[0].text,body.text);
  assert.equal(rpc.calls.length,0);
});

test('storage failures withhold acceptance and completion until the durable write succeeds', async t => {
  const restart = await fixture(t), { chats,working,rpc } = restart();
  const accepted = working.accepted, finish = working.finish;
  working.accepted = () => { throw Error('Disk unavailable'); };
  await assert.rejects(chats.prompt(body,book),/Disk unavailable/);
  working.accepted = accepted;
  assert.equal((await chats.prompt(body,book)).active,true);
  assert.equal(rpc.calls.filter(c => c.method==='turn/start').length,1);
  working.finish = () => { throw Error('Disk unavailable'); };
  rpc.complete();
  assert.equal(chats.snapshot(book).active,true);
  assert.equal(chats.snapshot(book).messages.at(-1).text,'');
  working.finish = finish;
  assert.equal(chats.snapshot(book).messages.at(-1).text,'Saved answer');
  assert.equal(restart().chats.snapshot(book).messages.at(-1).text,'Saved answer');
});

test('failed intent storage prevents dispatch and a failed reset keeps the recoverable conversation', async t => {
  const restart = await fixture(t), { chats, working, rpc } = restart();
  const begin = working.begin;
  working.begin = () => { throw Error('Intent storage unavailable'); };
  await assert.rejects(chats.prompt(body, book), /Intent storage/);
  assert.equal(rpc.calls.filter(call => call.method === 'turn/start').length, 0);
  assert.equal(chats.snapshot(book).messages.length, 0);
  working.begin = begin;
  await chats.prompt({ ...body, requestId: 'working-test-0002' }, book);
  rpc.complete();
  working.replace = () => { throw Error('Reset storage unavailable'); };
  await assert.rejects(chats.reset(book), /Reset storage/);
  assert.equal(chats.snapshot(book).messages.at(-1).text, 'Saved answer');
  assert.equal(restart().chats.snapshot(book).messages.at(-1).text, 'Saved answer');
});
