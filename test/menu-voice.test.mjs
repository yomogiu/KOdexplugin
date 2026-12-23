import { test } from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter, once } from 'node:events';
import { PassThrough } from 'node:stream';
import { mkdtempSync, writeFileSync, rmSync, chmodSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { menuVoice } from '../menu-voice.mjs';

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'kodex-menu-'));
  const binary = join(root, 'worker');
  const config = join(root, 'voice-input.json');
  writeFileSync(binary, '', {mode: 0o700});
  writeFileSync(config, '{}', {mode: 0o600});
  const input = new PassThrough(), output = new PassThrough();
  const events = [], children = [];
  output.on('data', data => events.push(data.toString().trim()));
  let closed = 0;
  const service = menuVoice(config, () => { closed++; service.close(); }, {
    binary, input, output,
    spawnWorker(path, args) {
      assert.equal(path, binary);
      assert.deepEqual(args, [config]);
      const child = new EventEmitter();
      child.stdin = new PassThrough();
      child.stdout = new PassThrough();
      child.kill = () => { child.killed = true; };
      child.send = event => child.stdout.write(JSON.stringify(event) + '\n');
      children.push(child);
      return child;
    }
  });
  service.connect();
  t.after(() => { service.close(); rmSync(root, { recursive: true, force: true }); });
  return { input, config, events, children, closed: () => closed,
    command: (action, jobId) => service.command(jobId ? {action, jobId} : {action}) };
}

test('only the private menu pipe can enable voice, and never receives questions or transcripts', t => {
  const {input, config, command, children, events} = fixture(t);
  assert.throws(() => command('start'), {status: 503});
  input.write('start\nen');
  assert.equal(children.length, 0);
  input.write('able\n');
  assert.throws(() => command('enable'), {status: 400});
  const {jobId} = command('start');
  children[0].send({status:'listening'});
  input.write('pause\n');
  assert.equal(command('poll',jobId).status, 'listening');
  command('stop',jobId);
  children[0].send({text:'private words'});
  children[0].emit('close', 0);
  assert.equal(command('poll',jobId).text,'private words');
  assert.deepEqual(events,['enabled','starting','listening','busy','transcribing','complete']);
  input.write('pause\n');
  assert.equal(events.at(-1),'paused');
  assert.throws(() => command('start'), {status:503});
  chmodSync(config,0o644);
  input.write('enable\n');
  assert.equal(events.at(-1),'setup-required');
  assert.throws(() => command('start'), {status:503});
});

test('menu cancellation, disable and app exit stop capture, including late worker results', async t => {
  const {input, command, children, closed, events} = fixture(t);
  input.write('enable\n');
  for (const operation of ['cancel','disable','exit']) {
    const {jobId} = command('start');
    const child = children.at(-1);
    child.send({status:'listening'});
    if (operation === 'exit') {
      const ended = once(input, 'end');
      input.end();
      await ended;
      assert.equal(closed(),1);
    } else input.write(operation+'\n');
    assert.equal(child.killed,true);
    child.send({text:'late words'});
    child.emit('close',0);
    assert.throws(() => command('poll', jobId), {status:operation==='cancel'?409:503});
    if (operation === 'disable') input.write('enable\n');
  }
  assert.equal(events.filter(e => e === 'cancelled').length, 3);
  assert.ok(!events.includes('complete'));
});
