import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';

function reject(status, message) {
  throw Object.assign(new Error(message), { status });
}

// One physical microphone. Only a live Kobo session may keep it open.
// Nothing here can submit a prompt, read a book or select a capture device.
export class Voice {
  constructor(binary, config, { spawnWorker = spawn, onStatus = () => {} } = {}) {
    this.binary = binary;
    this.config = config;
    this.spawnWorker = spawnWorker;
    this.onStatus = onStatus;
  }

  command(body) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) reject(400, 'Invalid voice request');
    const { action, jobId } = body;
    const fields = Object.keys(body).sort().join(',');
    if (action === 'start' && fields === 'action') return this.start();
    if (fields !== 'action,jobId' || typeof jobId !== 'string' || !['poll', 'stop', 'cancel'].includes(action)) {
      reject(400, 'Invalid voice request');
    }
    const job = this.job;
    if (!job || job.jobId !== jobId) reject(409, 'Voice session expired. Tap Listen again.');
    if (action === 'cancel') {
      this.close();
      return { jobId, status: 'cancelled' };
    }
    if (action === 'stop' && job.status === 'listening') {
      job.status = 'transcribing';
      this.onStatus(job.status);
      clearTimeout(job.lease);
      this.deadline(job, 20000, 'Transcription timed out. Nothing sent.');
      job.child.stdin.end('stop\n');
    }
    if (action === 'poll' && ['starting', 'listening'].includes(job.status)) this.renew(job);
    return this.snapshot(job);
  }

  snapshot({ jobId, status, text, error }) {
    return { jobId, status, text, error };
  }

  renew(job) {
    clearTimeout(job.lease);
    job.lease = setTimeout(() => this.fail(job, 'Kobo disconnected. Recording cancelled.'), 6000);
  }

  deadline(job, ms, message) {
    clearTimeout(job.timer);
    job.timer = setTimeout(() => this.fail(job, message), ms);
  }

  start() {
    if (this.job?.child) reject(409, 'Microphone is already in use.');
    this.close();
    const child = this.spawnWorker(this.binary, [this.config], {
      stdio: ['pipe', 'pipe', 'ignore'],
      env: { PATH: '/usr/bin:/bin', HOME: process.env.HOME, TMPDIR: process.env.TMPDIR },
    });
    const job = this.job = { jobId: randomUUID(), status: 'starting', child };
    this.onStatus(job.status);
    this.renew(job);
    this.deadline(job, 20000, 'No audio. Check AirPods and microphone access on the Mac.');
    const failed = () => this.fail(job, 'Local voice worker failed. Check voice setup on the Mac.');
    child.once('error', failed);
    child.stdin.on('error', failed);
    child.stdout.on('error', failed);
    let pending = '', transcript;
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', chunk => {
      if (!job.child) return;
      pending += chunk;
      if (pending.length > 32000) return failed();
      let end;
      while ((end = pending.indexOf('\n')) >= 0) {
        let event;
        try { event = JSON.parse(pending.slice(0, end)); } catch { return failed(); }
        pending = pending.slice(end + 1);
        if (typeof event?.error === 'string') return this.fail(job, event.error.slice(0, 240));
        if (event?.status === 'listening' && job.status === 'starting') {
          job.status = 'listening';
          this.onStatus(job.status);
          this.deadline(job, 60000, 'Recording reached 60 seconds. Nothing sent.');
        } else if (job.status === 'transcribing' && !transcript && typeof event?.text === 'string' &&
                   event.text.trim() && Buffer.byteLength(event.text) <= 16000) {
          transcript = event.text.trim();
        } else return failed();
      }
    });
    child.once('close', code => {
      if (!job.child) return;
      if (code !== 0 || pending || !transcript || job.status !== 'transcribing') return failed();
      job.text = transcript;
      this.finish(job, 'complete');
    });
    return this.snapshot(job);
  }

  fail(job, error) {
    if (!job.child) return;
    job.error = error;
    job.child.kill('SIGKILL');
    this.finish(job, 'failed');
  }

  finish(job, status) {
    job.child = null;
    job.status = status;
    this.onStatus(status);
    clearTimeout(job.lease);
    clearTimeout(job.timer);
    job.timer = setTimeout(() => { if (this.job === job) this.close(); }, 15000);
  }

  close() {
    const job = this.job;
    if (!job) return;
    clearTimeout(job.timer);
    clearTimeout(job.lease);
    job.child?.kill('SIGKILL');
    job.child = null;
    this.job = null;
    if (['starting', 'listening', 'transcribing'].includes(job.status)) this.onStatus('cancelled');
  }
}
