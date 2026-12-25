// Runs the real Worker locally (workerd via wrangler) and talks to it over WebSockets.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { unstable_startWorker } from "wrangler";

let worker, base;
before(async () => {
  worker = await unstable_startWorker({ config: "wrangler.toml", dev: { server: { port: 0 }, inspector: false } });
  const u = await worker.url;
  base = `ws://${u.host}`;
});
after(async () => { await worker?.dispose(); });

const b64url = b => Buffer.from(b).toString("base64url");
function mac() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const key = Buffer.from(publicKey.export({ format: "jwk" }).x, "base64url");
  const room = b64url(createHash("sha256").update(key).digest().subarray(0, 16));
  return { key, room, privateKey };
}

/** A socket with a queue of received messages and a promise for its close. */
function open(url) {
  const ws = new WebSocket(url);
  ws.binaryType = "arraybuffer";
  const queue = [], waiters = [];
  ws.onmessage = e => { const w = waiters.shift(); w ? w(e.data) : queue.push(e.data); };
  ws.closed = new Promise(r => ws.addEventListener("close", e => r(e.code)));
  ws.ready = new Promise((r, j) => { ws.onopen = r; ws.onerror = () => j(new Error("socket error")); });
  ws.ready.catch(() => {});                          // refused sockets are expected in some tests
  ws.next = (ms = 3000) => queue.length ? Promise.resolve(queue.shift())
    : Promise.race([new Promise(r => waiters.push(r)), new Promise((_, j) => setTimeout(() => j(new Error("timeout")), ms))]);
  ws.json = async () => JSON.parse(await ws.next());
  return ws;
}

async function host(m, { sigFor = m, token } = {}) {
  const ctl = open(`${base}/v1/mac?room=${m.room}${token ? `&token=${token}` : ""}`);
  const { t, nonce } = await ctl.json();
  assert.equal(t, "challenge");
  const sig = sign(null, Buffer.from(`tether-relay-v1:${m.room}:${nonce}`), sigFor.privateKey);
  ctl.send(JSON.stringify({ t: "auth", key: b64url(sigFor.key), sig: b64url(sig) }));
  return ctl;
}

test("the room's Mac can host", async () => {
  const m = mac();
  const ctl = await host(m);
  assert.deepEqual(await ctl.json(), { t: "ok" });
  ctl.send(JSON.stringify({ t: "ping" }));
  assert.deepEqual(await ctl.json(), { t: "pong" });
  ctl.close();
});

test("a different key can't host someone else's room", async () => {
  const m = mac(), thief = mac();
  const ctl = await host(m, { sigFor: thief });
  assert.equal(await ctl.closed, 4401);
});

test("a phone with no Mac hosting is told the Mac is offline", async () => {
  const phone = open(`${base}/v1/phone?room=${mac().room}`);
  assert.equal(await phone.closed, 1006);            // refused before the socket opens
});

test("phone and Mac are bridged both ways, and what the phone says first isn't lost", async () => {
  const m = mac();
  const ctl = await host(m);
  await ctl.json();
  const phone = open(`${base}/v1/phone?room=${m.room}`);
  await phone.ready;
  phone.send(new Uint8Array([1, 2, 3]));            // sent before the Mac accepts
  const { t, session } = await ctl.json();
  assert.equal(t, "incoming");
  const acc = open(`${base}/v1/accept?room=${m.room}&session=${session}`);
  assert.deepEqual([...new Uint8Array(await acc.next())], [1, 2, 3]);
  acc.send(new Uint8Array([9]));
  assert.deepEqual([...new Uint8Array(await phone.next())], [9]);
  phone.send(new Uint8Array([4]));
  assert.deepEqual([...new Uint8Array(await acc.next())], [4]);
  phone.close(1000);
  assert.ok([1000, 1005].includes(await acc.closed));
  ctl.close();
});

test("a session can only be accepted once", async () => {
  const m = mac();
  const ctl = await host(m);
  await ctl.json();
  const phone = open(`${base}/v1/phone?room=${m.room}`);
  const { session } = await ctl.json();
  const acc = open(`${base}/v1/accept?room=${m.room}&session=${session}`);
  await acc.ready;
  const again = open(`${base}/v1/accept?room=${m.room}&session=${session}`);
  assert.equal(await again.closed, 1006);
  phone.close(); ctl.close();
});

test("a Mac that reconnects replaces its old control socket", async () => {
  const m = mac();
  const first = await host(m);
  await first.json();
  const second = await host(m);
  await second.json();
  assert.equal(await first.closed, 4409);
  open(`${base}/v1/phone?room=${m.room}`);
  assert.equal((await second.json()).t, "incoming");
  second.close();
});

test("a Mac that never signs in gets no phones", async () => {
  const m = mac();
  const ctl = open(`${base}/v1/mac?room=${m.room}`);
  await ctl.json();                                  // challenge, never answered
  const phone = open(`${base}/v1/phone?room=${m.room}`);
  assert.equal(await phone.closed, 1006);
  ctl.close();
});

test("bad rooms and plain requests are refused", async () => {
  const http = base.replace("ws://", "http://");
  assert.equal(await open(`${base}/v1/phone?room=nope`).closed, 1006);
  assert.equal((await fetch(`${http}/v1/phone?room=${mac().room}`)).status, 426);
  assert.equal((await fetch(`${http}/`)).status, 200);
});
