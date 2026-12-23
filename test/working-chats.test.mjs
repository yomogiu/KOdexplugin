import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { AppServer, ChatRegistry, handler } from '../bridge.mjs';
import { DiskArchives } from '../archives.mjs';
import { WorkingChats } from '../working-chats.mjs';

const book = 'd'.repeat(32);
const body = { text: 'Synthetic passage', displayText: 'A question', requestId: 'working-test-0001' };
let sequence = 0;
class Model extends EventEmitter {
  calls = [];
  async request(method, params) {
    this.calls.push({ method, params });
    if (method === 'thread/start' || method === 'thread/resume') {
      this.current = params.threadId ?? 'synthetic-' + ++sequence;
      return { thread: { id:this.current, ephemeral:params.ephemeral ?? false },
        sandbox:{ type:'readOnly', networkAccess:false }, approvalPolicy:'never' };
    }
    return { turn:{ id:'turn' } };
  }
  close() { this.dead = true; this.emit('closed'); }
  complete() {
    this.emit('notification', { method:'item/completed', params:{ threadId:this.current, item:{ id:'answer', type:'agentMessage', text:'Saved answer' } } });
    this.emit('notification', { method:'turn/completed', params:{ threadId:this.current, turn:{ status:'completed' } } });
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
  const originalId = rpc.current;
  assert.equal(rpc.calls[0].params.ephemeral, false);
  await chats.prompt({ ...body, text:'General' }); rpc.complete();
  assert.equal(rpc.calls[2].params.ephemeral, true);
  ({ chats, rpc } = restart());
  const expected = [{ role:'user', text:'A question' }, { role:'assistant', text:'Saved answer' }];
  assert.deepEqual(chats.snapshot(book).messages,expected);
  assert.equal(chats.snapshot().messages.length,2);
  assert.deepEqual((await chats.prompt(body,book)).messages,expected);
  assert.equal(rpc.calls.length,0);
  await chats.prompt({ text:'Follow-up',requestId:'working-test-0002' },book);
  assert.deepEqual(rpc.calls.map(c => c.method), ['thread/resume', 'turn/start']);
  const params = rpc.calls[0].params;
  assert.equal(params.threadId, originalId);
  assert.equal(params.excludeTurns, true);
  assert.equal(params.sandbox, 'read-only');
  assert.equal(params.approvalPolicy, 'never');
  assert.equal(params.config['features.shell_tool'], false);
  assert.deepEqual(rpc.calls.at(-1).params.input, [{type:'text', text:'Follow-up'}]);
  rpc.complete(); await chats.reset(book);
  const [archive] = (await chats.history(book)).archives;
  ({ chats } = restart());
  assert.equal(chats.snapshot(book).messages.length,0);
  await chats.reopen({ archiveId:archive.id },book);
  ({ chats } = restart());
  assert.equal(chats.snapshot(book).messages.length,4);
  assert.equal(chats.rpc.calls.length,0);
  await chats.prompt({text:'After reopening',requestId:'ask-after-reopen'},book);
  assert.equal(chats.rpc.calls[0].method, 'thread/resume');
  assert.equal(chats.rpc.calls[0].params.threadId, originalId);
  chats.rpc.complete();
  await chats.reset(); assert.equal(restart().chats.snapshot().messages.length,0);
});

test('long journal resumes beyond both send limits, deduplicates old requests and archives over 3 MB', async t => {
  const restart = await fixture(t);
  const first = restart();
  await first.chats.prompt(body, book);
  first.rpc.complete();
  const id = first.rpc.current;
  // Seed the rest of the history in one transaction to avoid thousands of disk syncs.
  const db = first.working.db;
  const insert = db.prepare('INSERT INTO messages VALUES(?,?,?)');
  const remember = db.prepare("INSERT INTO requests VALUES(?,?,?,'accepted')");
  db.exec('BEGIN');
  for (let i = 1; i < 1000; i++) {
    const question = { requestId: 'long-journal-' + i, text: 'Question ' + i };
    insert.run(book, 2*i, JSON.stringify({ role:'user', text:question.text }));
    insert.run(book, 2*i+1, JSON.stringify({ role:'assistant', text:'x'.repeat(3200) }));
    remember.run(book, question.requestId, JSON.stringify(question));
  }
  db.exec('COMMIT');
  const { chats, rpc, working } = restart();
  assert.equal(working.restore()[0].messages.length, 12);
  await chats.prompt(body, book);
  await assert.rejects(chats.prompt({ ...body, text:'Changed' }, book), /already used/);
  assert.equal(rpc.calls.length, 0);
  await chats.prompt(next, book);
  assert.deepEqual(rpc.calls.map(c => c.method), ['thread/resume','turn/start']);
  assert.equal(rpc.current, id);
  assert.deepEqual(rpc.calls[1].params.input, [{ type:'text', text:next.text }]);
  rpc.complete();
  await chats.reset(book);
  const [saved] = (await chats.history(book)).archives;
  const { messages } = await chats.archives.load(book, saved.id);
  assert.equal(messages.length, 2002);
  assert.equal(messages[0].wireText, body.text);
  assert.equal(messages.at(-2).text, next.text);
  assert.equal(messages.at(-1).text, 'Saved answer');
  await chats.reopen({ archiveId:saved.id }, book);
  await chats.prompt({ text:'After reopen', requestId:'long-reopened' }, book);
  assert.equal(rpc.calls.at(-2).method, 'thread/resume');
  assert.equal(rpc.current, id);
  rpc.complete();
  assert.equal(restart().chats.snapshot(book).messages.at(-2).text, 'After reopen');
});

test('a transcript larger than the archive budget stays usable on the same native thread', async t => {
  const restart = await fixture(t);
  const { chats, rpc } = restart();
  chats.archives.maxBytes = 1;
  await chats.prompt(body, book);
  rpc.complete();
  const thread = rpc.current;
  await assert.rejects(chats.reset(book), { status:409 });
  await chats.prompt(next, book);
  rpc.complete();
  assert.deepEqual(rpc.calls.map(c => c.method), ['thread/start','turn/start','turn/start']);
  assert.equal(rpc.current, thread);
  assert.equal(restart().chats.snapshot(book).messages.length, 4);
});

test('legacy transcript recovery after restart restores 30 page questions beyond the Kobo display and the old 64k limit', async t => {
  const restart = await fixture(t);
  const { chats, rpc } = restart();
  for (let i = 1; i <= 30; i++) {
    await chats.prompt({ ...body, requestId: 'reading-page-' + i, text: 'Page ' + i + ': ' + 'x'.repeat(2500) }, book);
    rpc.complete();
  }
  // Simulate the database schema before persistent threads.
  chats.working.db.exec('DROP TABLE thread_links');
  const resumed = restart();
  assert.equal(resumed.chats.snapshot(book).messages.length, 12);
  const question = { text: 'Compare the pages', requestId: 'compare-pages' };
  const token = await recoveryOffer(resumed.chats, question);
  assert.equal(resumed.rpc.calls.length,0);
  await resumed.chats.prompt(question, book, token);
  const replay = resumed.rpc.calls.at(-1).params.input[0].text;
  assert.equal(replay.match(/Reader: Page /g).length, 30);
  assert.match(replay, /Reader: Page 1: /);
  assert.match(replay, /Reader: Page 30: /);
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
    // Request bodies are read only when the reader retries that ID.
    assert.throws(() => table === 'messages' ? working.restore() : working.request(book, body.requestId), error => {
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

async function recoveryOffer(chats, prompt, scope = book) {
  let token;
  await assert.rejects(chats.prompt(prompt, scope), e => {
    token = e.recoveryToken;
    return e.status === 409 && e.documentId === scope && typeof token === 'string';
  });
  return token;
}

const next = { text:'Follow-up', requestId:'working-next-001' };

test('different books resume independently across restarts, only New chat changes the binding', async t => {
  const restart = await fixture(t), other = 'e'.repeat(32);
  const first = restart();
  await first.chats.prompt(body, book); first.rpc.complete();
  const a = first.rpc.current;
  await first.chats.prompt(body, other); first.rpc.complete();
  const b = first.rpc.current;
  assert.notEqual(a,b);
  const second = restart();
  for (const [scope, id] of [[other,b],[book,a]]) {
    await second.chats.prompt(next,scope);
    assert.equal(second.rpc.calls.at(-2).method,'thread/resume');
    assert.equal(second.rpc.calls.at(-2).params.threadId,id);
    assert.equal(second.rpc.calls.at(-1).params.threadId,id);
    second.rpc.complete();
    assert.ok(!JSON.stringify(second.chats.snapshot(scope)).includes(id));
  }
  second.rpc.emit('notification',{method:'thread/closed',params:{threadId:a}});
  await second.chats.prompt({ ...next,requestId:'after-thread-close' },book);
  assert.equal(second.rpc.calls.at(-2).method,'thread/resume');
  assert.equal(second.rpc.current,a);
  second.rpc.complete();
  await second.chats.reset(book);
  const third = restart();
  assert.equal(third.working.threadId(book),null);
  assert.equal(third.working.threadId(other),b);
  await third.chats.prompt(body,book);
  assert.equal(third.rpc.calls[0].method,'thread/start');
  assert.notEqual(third.rpc.current,a);
});

test('missing rollout requires an explicit, scoped recovery and persists the replacement exactly once', async t => {
  const restart = await fixture(t);
  const first = restart();
  await first.chats.prompt(body,book); first.rpc.complete();
  const id = first.rpc.current;
  const { chats, working, rpc } = restart();
  const request = rpc.request.bind(rpc);
  rpc.request = async (method, params) => {
    if (method !== 'thread/resume') return request(method,params);
    assert.equal(params.threadId,id);
    return new Promise((resolve,reject) => AppServer.prototype.receive.call({
      pending:new Map([[1,{method,resolve,reject}]])
    }, {id:1,error:{code:-32600,message:'no rollout found for thread id '+id}}));
  };
  async function post(payload) {
    const req={method:'POST',url:'/v1/documents/'+book+'/prompt',
      headers:{authorization:'Bearer paired','content-type':'application/json'},
      async *[Symbol.asyncIterator](){yield Buffer.from(JSON.stringify(payload));}};
    const res={writeHead(status){this.status=status;},end(bytes){this.data=JSON.parse(bytes);}};
    await handler(chats,'paired')(req,res);
    return res;
  }
  const offer=await post(next);
  assert.equal(offer.status,409);
  assert.equal(offer.data.documentId,book);
  assert.ok(!JSON.stringify(offer.data).includes(id));
  const recoveryToken=offer.data.recoveryToken;
  assert.equal(typeof recoveryToken,'string');
  assert.equal(working.threadId(book),id);
  assert.equal(chats.snapshot(book).messages.length,2);
  assert.equal((await post({...next,text:'swapped',recoveryToken})).status,409);
  assert.equal((await post({...next,threadId:id})).status,400);
  assert.equal(rpc.calls.length,0);
  const confirmed={...next,recoveryToken};
  assert.equal((await post(confirmed)).status,200);
  assert.equal((await post(confirmed)).status,200);
  assert.deepEqual(rpc.calls.map(c=>c.method),['thread/start','turn/start']);
  assert.match(rpc.calls[1].params.input[0].text,/Synthetic passage/);
  assert.equal(rpc.calls[1].params.input[1].text,next.text);
  rpc.complete();
  const replacement=working.threadId(book);
  assert.notEqual(replacement,id);
  const resumed=restart();
  await resumed.chats.prompt({...next,requestId:'post-recovery-001'},book);
  assert.equal(resumed.rpc.calls[0].method,'thread/resume');
  assert.equal(resumed.rpc.current,replacement);
  assert.equal(resumed.rpc.calls[1].params.input.length,1);
});

test('resume failure, mismatched identity, and sandbox downgrade never create a replacement', async t => {
  const restart = await fixture(t);
  const first = restart();
  await first.chats.prompt(body,book); first.rpc.complete();
  const id = first.rpc.current;
  for (const mode of ['mismatch','unsafe','ephemeral','temporary']) {
    const {chats, rpc, working} = restart();
    const original = rpc.request.bind(rpc);
    rpc.request = async (method,params) => {
      const result = await original(method,params);
      if (mode==='temporary') throw new Error('offline');
      if (mode==='mismatch') result.thread.id='different';
      if (mode==='unsafe') result.sandbox.networkAccess=true;
      if (mode==='ephemeral') result.thread.ephemeral=true;
      return result;
    };
    await assert.rejects(chats.prompt(next,book),e=>!e.recoveryToken);
    assert.equal(working.threadId(book),id);
    assert.deepEqual(rpc.calls.map(c=>c.method),['thread/resume']);
    assert.equal(chats.snapshot(book).messages.length,2);
    if (mode==='temporary') {
      rpc.request=original;
      await chats.prompt(next,book);
      assert.equal(rpc.calls[1].method,'thread/resume');
      rpc.complete();
    } else assert.equal(rpc.dead,true);
  }
});

test('browsing archives keeps each native binding and an older snapshot cannot inherit later turns', async t => {
  const restart = await fixture(t);
  const { chats, rpc } = restart();
  await chats.prompt(body,book); rpc.complete();
  const oldThread = rpc.current;
  await chats.reset(book);
  const [{ id: old }] = (await chats.history(book)).archives;
  await chats.prompt(next,book); rpc.complete();
  const secondThread = rpc.current;
  await chats.reopen({ archiveId:old },book);
  const second = (await chats.history(book)).archives.find(a => a.id !== old).id;
  await chats.reopen({ archiveId:second },book);
  await chats.reopen({ archiveId:old },book);
  assert.equal((await chats.history(book)).archives.length,2);
  const after = restart();
  assert.equal(after.working.threadId(book),oldThread);
  assert.equal(after.working.threadId(book,second),secondThread);
  await after.chats.prompt(next,book);
  assert.equal(after.rpc.current,oldThread);
  after.rpc.complete();
  await after.chats.reopen({archiveId:old},book);
  assert.equal(after.working.threadId(book),null);
  assert.equal(after.chats.snapshot(book).messages.length,2);
  const calls = after.rpc.calls.length;
  await recoveryOffer(after.chats,next);
  assert.equal(after.rpc.calls.length,calls);
  const latest = (await after.chats.history(book)).archives.find(a=>a.messageCount===4);
  assert.equal(after.working.threadId(book,latest.id),oldThread);
});

test('crash between journaling and dispatch keeps the correct thread and never automatically resends', async t => {
  const restart = await fixture(t);
  const first = restart();
  const original = first.rpc.request.bind(first.rpc);
  let dispatched;
  const pending = new Promise(resolve=>{dispatched=resolve;});
  first.rpc.request = (method,params) => {
    if (method!=='turn/start') return original(method,params);
    assert.equal(first.working.threadId(book),params.threadId);
    dispatched();
    return new Promise(()=>{});
  };
  void first.chats.prompt(body,book);
  await pending;
  const after = restart();
  await assert.rejects(after.chats.prompt(body,book),/interrupted/);
  assert.equal(after.rpc.calls.length,0);
  await after.chats.prompt(next,book);
  assert.equal(after.rpc.calls[0].method,'thread/resume');
  assert.equal(after.rpc.current,first.rpc.current);
  assert.deepEqual(after.rpc.calls.at(-1).params.input,[{type:'text',text:next.text}]);
});
