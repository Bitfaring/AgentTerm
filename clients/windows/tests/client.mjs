// A client of the host, written from the Swift sources and not from the C++ ones: what it and the
// host agree on is the protocol the iPhone and the Mac speak.
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

const sha256 = (...parts) => crypto.createHash('sha256').update(Buffer.concat(parts.map((part) => Buffer.from(part)))).digest();
const hmac = (key, data) => crypto.createHmac('sha256', key).update(data).digest();

function derive(chainingKey, material, count) {
  const extracted = hmac(chainingKey, material);
  const outputs = [];
  for (let index = 1; index <= count; index += 1) outputs.push(hmac(extracted, Buffer.concat([outputs.at(-1) ?? Buffer.alloc(0), Buffer.from([index])])));
  return outputs;
}

class Cipher {
  constructor(key) {
    this.key = key;
    this.count = 0n;
  }
  nonce() {
    const nonce = Buffer.alloc(12);
    nonce.writeBigUInt64LE(this.count, 4);
    this.count += 1n;
    return nonce;
  }
  seal(payload, authenticated = Buffer.alloc(0)) {
    const cipher = crypto.createCipheriv('chacha20-poly1305', this.key, this.nonce(), { authTagLength: 16 });
    cipher.setAAD(authenticated, { plaintextLength: payload.length });
    return Buffer.concat([cipher.update(payload), cipher.final(), cipher.getAuthTag()]);
  }
  open(sealed, authenticated = Buffer.alloc(0)) {
    const decipher = crypto.createDecipheriv('chacha20-poly1305', this.key, this.nonce(), { authTagLength: 16 });
    decipher.setAAD(authenticated, { plaintextLength: sealed.length - 16 });
    decipher.setAuthTag(sealed.subarray(-16));
    return Buffer.concat([decipher.update(sealed.subarray(0, -16)), decipher.final()]);
  }
}

const kX25519Prefix = Buffer.from('302a300506032b656e032100', 'hex');

/** The device's side of `SecureGreeting`. */
class Greeting {
  constructor(secret) {
    const sharedKey = sha256('agentterm channel key', sha256(secret));
    const id = sha256('agentterm channel id', sharedKey).subarray(0, 16);
    this.chainingKey = sha256('Noise_NNpsk0_25519_ChaChaPoly_SHA256');
    this.hash = this.chainingKey;
    const head = Buffer.concat([Buffer.from('ATS1'), id]);
    this.mixHash(head);
    this.pair = crypto.generateKeyPairSync('x25519');
    const [chaining, hashed, key] = derive(this.chainingKey, sharedKey, 3);
    this.chainingKey = chaining;
    this.mixHash(hashed);
    this.cipher = new Cipher(key);
    const own = this.pair.publicKey.export({ type: 'spki', format: 'der' }).subarray(-32);
    this.mixPublicKey(own);
    const sealed = this.cipher.seal(Buffer.alloc(0), this.hash);
    this.mixHash(sealed);
    this.message = Buffer.concat([head, own, sealed]);
  }
  mixHash(data) {
    this.hash = sha256(this.hash, data);
  }
  mixKey(material) {
    const [chaining, key] = derive(this.chainingKey, material, 2);
    this.chainingKey = chaining;
    this.cipher = new Cipher(key);
  }
  mixPublicKey(key) {
    this.mixHash(key);
    this.mixKey(key);
  }
  finish(answer) {
    const remote = answer.subarray(0, 32);
    this.mixPublicKey(remote);
    this.mixKey(crypto.diffieHellman({ privateKey: this.pair.privateKey, publicKey: crypto.createPublicKey({ key: Buffer.concat([kX25519Prefix, remote]), format: 'der', type: 'spki' }) }));
    this.cipher.open(answer.subarray(32), this.hash);
    const [sending, receiving] = derive(this.chainingKey, Buffer.alloc(0), 2);
    return { sending: new Cipher(sending), receiving: new Cipher(receiving) };
  }
}

/** A message larger than this goes in pieces, each a frame. */
const kLargestFrame = 256 * 1024;

export const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

/** One connection. Every message and frame that came is kept in `heard`, and `next` waits for one. */
export class Client {
  static async open(port, { host = '127.0.0.1', secret } = {}) {
    const client = new Client();
    client.heard = [];
    client.output = new Map();
    client.waiting = [];
    /** What came of each connection to a web server of the computer, by its number, as pieces. */
    client.tunnels = new Map();
    /** Whether what came of one is said to be taken, as a device does. */
    client.takes = true;
    /** How much of each session's output is kept to be looked at. */
    client.keeps = 16 * 1024 * 1024;
    client.socket = new WebSocket(`ws://${host}:${port}/`);
    client.socket.binaryType = 'arraybuffer';
    client.closed = new Promise((resolve) => client.socket.addEventListener('close', resolve));
    client.isClosed = false;
    client.closed.then(() => {
      client.isClosed = true;
      for (const waiter of client.waiting.splice(0)) waiter.reject(new Error('the connection closed'));
    });
    await new Promise((resolve, reject) => {
      client.socket.addEventListener('open', resolve);
      client.socket.addEventListener('error', () => reject(new Error('it did not connect')));
    });
    if (secret !== undefined) {
      const greeting = new Greeting(secret);
      client.socket.send(greeting.message);
      const answer = await new Promise((resolve, reject) => {
        client.socket.addEventListener('message', (event) => resolve(Buffer.from(event.data)), { once: true });
        client.closed.then(() => reject(new Error('the greeting was not answered')));
      });
      if (answer.length === 1 && answer[0] === 0) throw new Error('unknown key');
      client.channel = greeting.finish(answer);
    }
    client.socket.addEventListener('message', (event) => client.received(event.data));
    return client;
  }

  received(data) {
    if (!this.channel) return typeof data === 'string' ? this.text(data) : this.frame(Buffer.from(data));
    if (typeof data === 'string') throw new Error('text in the open after a channel was made');
    const piece = this.channel.receiving.open(Buffer.from(data));
    this.joined = Buffer.concat([this.joined ?? Buffer.alloc(0), piece.subarray(1)]);
    if (piece[0] & 2) return undefined;
    const whole = this.joined;
    this.joined = undefined;
    return piece[0] & 1 ? this.text(whole.toString('utf8')) : this.frame(whole);
  }

  text(text) {
    const [[name, body]] = Object.entries(JSON.parse(text));
    this.tell({ name, body });
  }

  frame(data) {
    const kind = data[0];
    const session = data.readUInt32BE(1);
    const payload = data.subarray(5);
    if (kind === 0) {
      const all = Buffer.concat([this.output.get(session) ?? Buffer.alloc(0), payload]);
      this.output.set(session, all.subarray(Math.max(0, all.length - this.keeps)));
      this.tell({ name: 'output', body: { session, payload } });
    } else if (kind === 2 || kind === 3) {
      this.parts = Buffer.concat([this.parts ?? Buffer.alloc(0), payload]);
      this.pieces = (this.pieces ?? 0) + 1;
      if (kind === 3) {
        const whole = this.parts;
        this.parts = undefined;
        this.text(whole.toString('utf8'));
      }
    } else if (kind === 4) {
      this.tunnels.set(session, [...(this.tunnels.get(session) ?? []), payload]);
      if (this.takes) this.send('tunnelTook', { id: session, bytes: payload.length });
      this.tell({ name: 'tunnel', body: { id: session, count: payload.length } });
    }
  }

  /** All that came of a connection to a web server. */
  through(id) {
    return Buffer.concat(this.tunnels.get(id) ?? []);
  }

  tell(message) {
    this.heard.push(message);
    for (const waiter of [...this.waiting]) if (waiter.look()) this.waiting.splice(this.waiting.indexOf(waiter), 1);
  }

  /** The next message of a name, from those not yet asked for on. */
  next(name, matches = () => true, patience = 10_000) {
    return this.until(() => {
      const at = this.heard.findIndex((message) => message.name === name && matches(message.body));
      return at < 0 ? undefined : this.heard.splice(at, 1)[0].body;
    }, `${name} came`, patience);
  }

  /** What came of a name until now is not what the next one waits for. */
  forget(name) {
    this.heard = this.heard.filter((message) => message.name !== name);
  }

  /** Until a session's output holds a text. */
  shows(session, text, patience = 15_000) {
    return this.until(() => (this.output.get(session)?.includes(text) || this.plain(session).includes(text) ? this.plain(session) : undefined), `session ${session} shows ${JSON.stringify(text)}, but ${JSON.stringify(this.plain(session).slice(-300))}`, patience);
  }

  /** The end of a session's output without its colors and moves. */
  plain(session) {
    // eslint-disable-next-line no-control-regex
    return (this.output.get(session) ?? Buffer.alloc(0)).subarray(-32 * 1024).toString('utf8').replace(/\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]/g, '');
  }

  until(find, what, patience = 10_000) {
    const now = find();
    if (now !== undefined) return Promise.resolve(now);
    if (this.isClosed) return Promise.reject(new Error('the connection is closed'));
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiting.splice(this.waiting.indexOf(waiter), 1);
        reject(new Error(`not in ${patience} ms: ${what}; heard ${this.heard.map((message) => message.name).join(' ').slice(-400)}`));
      }, patience);
      const waiter = {
        look() {
          const found = find();
          if (found === undefined) return false;
          clearTimeout(timer);
          resolve(found);
          return true;
        },
        reject(error) {
          clearTimeout(timer);
          reject(error);
        },
      };
      this.waiting.push(waiter);
    });
  }

  send(name, body = {}) {
    this.sendText(JSON.stringify({ [name]: body }));
  }
  sendText(text) {
    const data = Buffer.from(text);
    if (data.length > kLargestFrame) {
      this.large = (this.large ?? 0) + 1;
      for (let at = 0; at < data.length; at += kLargestFrame - 5) this.sendFrame(at + kLargestFrame - 5 < data.length ? 2 : 3, this.large, data.subarray(at, at + kLargestFrame - 5));
    } else if (this.channel) this.seal(data, true);
    else this.socket.send(text);
  }
  sendFrame(kind, session, payload) {
    const head = Buffer.alloc(5);
    head[0] = kind;
    head.writeUInt32BE(session, 1);
    const data = Buffer.concat([head, Buffer.from(payload)]);
    if (this.channel) this.seal(data, false);
    else this.socket.send(data);
  }
  seal(data, isText) {
    const most = 65535 - 16 - 1;
    let at = 0;
    do {
      const piece = data.subarray(at, at + most);
      at += piece.length;
      this.socket.send(this.channel.sending.seal(Buffer.concat([Buffer.from([(isText ? 1 : 0) | (at < data.length ? 2 : 0)]), piece])));
    } while (at < data.length);
  }
  type(session, text) {
    this.sendFrame(1, session, text);
  }
  close() {
    this.socket.close();
    return this.closed;
  }
}

function freePort() {
  return new Promise((resolve) => {
    const server = net.createServer().listen(0, '127.0.0.1', () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

/** A host of the test's own: its state, home and port are nobody else's. */
export class Host {
  static async start({ environment = {}, folder } = {}) {
    const host = new Host();
    host.folder = folder ?? fs.mkdtempSync(path.join(os.tmpdir(), 'agentterm-host-'));
    host.state = path.join(host.folder, 'state');
    host.home = path.join(host.folder, 'home');
    fs.mkdirSync(host.home, { recursive: true });
    host.port = await freePort();
    const own = { ...process.env };
    // Where the user's own agents keep things is nothing of a test's.
    for (const name of Object.keys(own)) if (/^(CLAUDE|CODEX|COPILOT|AGENTTERM_)/i.test(name) && name !== 'AGENTTERMD') delete own[name];
    host.environment = { ...own, AGENTTERM_STATE_DIR: host.state, AGENTTERM_HOME: host.home, AGENTTERM_PORT: String(host.port), ...environment };
    await host.run();
    return host;
  }
  async run() {
    this.process = spawn(process.env.AGENTTERMD, [], { env: this.environment, stdio: 'ignore' });
    this.ended = new Promise((resolve) => this.process.on('exit', resolve));
    for (let attempt = 0; attempt < 100; attempt += 1) {
      const isUp = await new Promise((resolve) => {
        const socket = net.connect(this.port, '127.0.0.1', () => socket.end(() => resolve(true)));
        socket.on('error', () => resolve(false));
      });
      if (isUp) return;
      await sleep(50);
    }
    throw new Error('the host did not start');
  }
  get token() {
    return fs.readFileSync(path.join(this.state, 'token'), 'utf8').trim();
  }
  log() {
    return fs.readFileSync(path.join(this.state, 'host.log'), 'utf8');
  }
  /** As this PC's own window. */
  async window() {
    const client = await Client.open(this.port);
    client.send('hello', { token: this.token, client: 'AgentTerm Dev', kind: 'mac' });
    await client.next('welcome');
    return client;
  }
  /** As an iPhone does it: the code makes the channel, and is traded for a token in it. */
  async pair(window, { name = 'Test iPhone', address = '127.0.0.1' } = {}) {
    window.send('createPairingCode');
    const { code } = await window.next('pairingCode');
    const phone = await Client.open(this.port, { host: address, secret: code });
    phone.send('pair', { code, device: name, kind: 'iphone' });
    const paired = await phone.next('paired');
    await phone.next('welcome');
    return { phone, token: paired.token, device: paired.device };
  }
  async reach(token, { name = 'Test iPhone', address = '127.0.0.1' } = {}) {
    const phone = await Client.open(this.port, { host: address, secret: token });
    phone.send('hello', { token, client: name, kind: 'iphone' });
    await phone.next('welcome');
    return phone;
  }
  async kill() {
    this.process.kill('SIGKILL');
    await this.ended;
  }
  async stop() {
    await this.kill();
    for (let attempt = 0; attempt < 20; attempt += 1) {
      try {
        fs.rmSync(this.folder, { recursive: true, force: true });
        return;
      } catch {
        // A program of a session that is just ending has its folder still open.
        await sleep(200);
      }
    }
  }
}

export const kSize = { cols: 80, rows: 24 };
export const kCmd = 'C:/Windows/System32/cmd.exe';

/** A session with cmd, which starts at once and prints nothing by itself after. */
export async function cmdSession(client, request = {}) {
  client.forget('shellSettings');
  client.send('setShellSettings', { _0: { program: kCmd, startup: '' } });
  await client.next('shellSettings', (body) => body._0.program === kCmd);
  client.send('create', { _0: { size: kSize, requestID: 7, ...request } });
  const { _0: info, request: answered } = await client.next('attached');
  await client.shows(info.id, '>');
  return { info, answered };
}
