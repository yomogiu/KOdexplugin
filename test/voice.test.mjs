import { test } from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { Voice } from '../voice.mjs';
import { handler } from '../bridge.mjs';

function fixture(t) {
  const children = [];
  const voice = new Voice('/local/voice-worker', '/local/voice-input.json', {
    spawnWorker(binary, args, options) {
      assert.equal(binary, '/local/voice-worker');
      assert.deepEqual(args, ['/local/voice-input.json']);
      assert.equal(options.env.CODEX_HOME, undefined);
      const child = new EventEmitter();
      child.stdout = new EventEmitter();
      child.stdout.setEncoding = enc => assert.equal(enc, 'utf8');
      child.stdin = new EventEmitter();
      child.stdin.end = command => { child.command = command; };
      child.kill = () => { child.killed = true; };
      child.send = data => child.stdout.emit('data', JSON.stringify(data) + '\n');
      children.push(child);
      return child;
    }
  });
  t.after(() => voice.close());
  const start = () => {
    const { jobId, status } = voice.command({action:'start'});
    assert.equal(status,'starting');
    return { child: children.at(-1), command: action => voice.command({ action, jobId }) };
  };
  return { voice, start, children };
}

test('voice accepts only a single pinned session and releases text only on Stop and clean exit', t => {
  const { voice, start } = fixture(t);
  const { child, command } = start();
  assert.throws(start, {status:409});
  assert.throws(() => voice.command({ action:'stop', jobId:'stale' }), {status:409});
  child.send({status:'listening'});
  assert.equal(command('poll').status,'listening');
  assert.equal(command('stop').status,'transcribing');
  assert.equal(child.command,'stop\n');
  child.stdout.emit('data','{"text":"¿Por');
  child.stdout.emit('data',' qué?"}\n');
  assert.equal(command('poll').text,undefined);
  child.emit('close',0);
  assert.equal(command('poll').text,'¿Por qué?');
  const next = start();
  assert.throws(() => command('cancel'),{status:409});
  assert.equal(next.child.killed,undefined);
  next.command('cancel');
  assert.equal(next.child.killed,true);
});

test('lost connection, continuous recording and stalled transcription all expire without a prompt', t => {
  t.mock.timers.enable({apis:['setTimeout']});
  const { start } = fixture(t);
  for (const stage of ['starting','listening','transcribing','disconnected']) {
    const { child, command } = start();
    if (stage!=='starting') child.send({status:'listening'});
    if (stage==='transcribing') command('stop');
    if (stage==='disconnected') t.mock.timers.tick(6001);
    else for (let i=0;i<(stage==='listening'?60:20);i++) {
      t.mock.timers.tick(1000); command('poll');
    }
    assert.equal(child.killed,true);
    assert.equal(command('poll').status,'failed');
    assert.equal(command('poll').text,undefined);
  }
  t.mock.timers.tick(15001);
});

test('crashes, early text, disconnects and empty or malformed outputs fail closed', t => {
  const { start } = fixture(t);
  for (const failure of ['early','invalid','empty','crash','disconnect','stream']) {
    const { child, command } = start();
    child.send({status:'listening'});
    if (failure!=='early') command('stop');
    if (failure==='invalid') child.stdout.emit('data','{\n');
    else if (failure==='stream') child.stdin.emit('error',new Error('EPIPE'));
    else if (failure==='disconnect') child.send({error:'AirPods disconnected.'});
    else child.send({text:failure==='empty'?'  ':'draft'});
    child.emit('close',failure==='crash'?1:0);
    assert.equal(command('poll').status,'failed');
    assert.equal(command('poll').text,undefined);
  }
});

test('the bridge requires pairing and opt-in and never forwards voice commands to Codex', async t => {
  const { voice, children } = fixture(t);
  const post = async (body, headers={}, services={voice}) => {
    const req = { method:'POST', url:'/v1/voice', headers:{authorization:'Bearer test','content-type':'application/json',...headers},
      async *[Symbol.asyncIterator]() { yield Buffer.from(JSON.stringify(body)); } };
    const res = {writeHead(status){this.status=status;},end(data){this.body=JSON.parse(data);}};
    await handler({},'test',services)(req,res);
    return res;
  };
  const begin = {action:'start'};
  assert.equal((await post(begin,{},{})).status,503);
  assert.equal((await post(begin,{origin:'https://example.org'})).status,401);
  assert.equal((await post(begin,{authorization:'Bearer invalid'})).status,401);
  for (const body of [null,[],{...begin,device:'default'}, {...begin,text:'unsafe'}, {action:'poll'}, {action:'exec',jobId:'x'}]) {
    assert.equal((await post(body)).status,400);
  }
  assert.equal(children.length,0);
  const result=await post(begin);
  assert.equal(result.status,200);
  children[0].send({status:'listening'});
  assert.equal((await post({action:'poll',jobId:result.body.jobId})).body.status,'listening');
  voice.close();
  assert.equal(children[0].killed,true);
});

test('real child pipes carry the transcript to a book turn only after Stop', async t => {
  const { mkdtemp, writeFile, rm } = await import('node:fs/promises');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const { setTimeout: delay } = await import('node:timers/promises');
  const { ChatRegistry } = await import('../bridge.mjs');
  const dir = await mkdtemp(join(tmpdir(),'kodex-voice-test-'));
  const worker = join(dir,'mic.mjs');
  const voice = new Voice(process.execPath, worker);
  t.after(async () => { voice.close(); await rm(dir,{recursive:true,force:true}); });
  await writeFile(worker, `
    console.log(JSON.stringify({status:'listening'}));
    let command='';
    for await (const chunk of process.stdin) command+=chunk;
    if(command==='stop\\n') console.log(JSON.stringify({text:'What is the premise?'}));
  `);
  const turns = [];
  const rpc = new EventEmitter();
  rpc.request = async (method, params) => {
    if (method==='thread/start') return {thread:{id:'book'},sandbox:{type:'readOnly',networkAccess:false},approvalPolicy:'never'};
    assert.equal(method,'turn/start');
    turns.push(params);
    return {turn:{id:'question'}};
  };
  const registry = new ChatRegistry(rpc,'/empty');
  registry.ready = true;
  const serve = handler(registry,'pair',{voice});
  async function post(body,url='/v1/voice') {
    const res = {writeHead(code){this.code=code;},end(data){this.data=JSON.parse(data);}};
    await serve({method:'POST',url,headers:{authorization:'Bearer pair','content-type':'application/json'},
      async *[Symbol.asyncIterator]() { yield Buffer.from(JSON.stringify(body)); }},res);
    assert.equal(res.code,200,JSON.stringify(res.data));
    return res.data;
  }
  const {jobId} = await post({action:'start'});
  async function until(status) {
    for(let i=0;i<100;i++) {
      const reply=await post({jobId,action:'poll'});
      assert.notEqual(reply.status,'failed',reply.error);
      if (reply.status===status) return reply;
      await delay(20);
    }
    assert.fail('worker did not reach '+status);
  }
  await until('listening');
  await post({action:'stop',jobId});
  const {text}=await until('complete');
  assert.equal(turns.length,0);
  const prompt = 'BEGIN CURRENT PAGE\nTest excerpt\nEND CURRENT PAGE\n'+text;
  const id='a'.repeat(32);
  const result=await post({text:prompt,displayText:text,requestId:'voice-request-001'},'/v1/documents/'+id+'/prompt');
  assert.equal(result.documentId,id);
  assert.equal(turns.length,1);
  assert.deepEqual(turns[0].input,[{type:'text',text:prompt}]);
});
