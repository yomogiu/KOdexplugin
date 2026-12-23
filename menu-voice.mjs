// Private control channel to the Swift parent. Only fixed status words go to
// stdout. Audio, questions, and transcripts never pass through this channel.
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { privateFile } from './security.mjs';
import { Voice } from './voice.mjs';

export function menuVoice(config, shutdown, {
  input = process.stdin, output = process.stdout,
  binary = fileURLToPath(new URL('../../Helpers/voice-worker', import.meta.url)),
  spawnWorker,
} = {}) {
  let enabled = false;
  const status = name => output.write(name + '\n');
  const voice = new Voice(binary, config, { spawnWorker, onStatus: status });
  let lines;
  function control(command) {
    if (command === 'enable') {
      try {
        privateFile(config);
        privateFile(binary);
        enabled = true;
        status('enabled');
      } catch {
        enabled = false;
        voice.close();
        status('setup-required');
      }
    } else if (command === 'disable' || command === 'pause') {
      if (command === 'pause' && voice.job?.child) return status('busy');
      enabled = false;
      voice.close();
      status(command === 'pause' ? 'paused' : 'disabled');
    } else if (command === 'cancel') {
      voice.close();
    }
  }
  return {
    connect() {
      lines = createInterface({ input, terminal: false });
      output.once('error', shutdown);
      lines.on('line', control);
      lines.once('close', shutdown);
    },
    command(body) {
      if (!enabled) throw Object.assign(new Error('Enable the microphone in the KOdex menu on your Mac.'), {status: 503});
      return voice.command(body);
    },
    close() {
      enabled = false;
      voice.close();
      lines?.off('close', shutdown);
      lines?.close();
      // A paused pipe can still keep Node alive after a listener failure.
      input.destroy();
    },
  };
}
