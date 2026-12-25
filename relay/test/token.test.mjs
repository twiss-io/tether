// A self-hosted relay with a TOKEN only lets in Macs that know it.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync } from "node:crypto";
import { unstable_startWorker } from "wrangler";

let worker, base;
before(async () => {
  worker = await unstable_startWorker({ config: "wrangler.toml", bindings: { TOKEN: { type: "plain_text", value: "s3cret" } },
                                        dev: { server: { port: 0 }, inspector: false } });
  base = `ws://${(await worker.url).host}`;
});
after(async () => { await worker?.dispose(); });

function room() {
  const key = Buffer.from(generateKeyPairSync("ed25519").publicKey.export({ format: "jwk" }).x, "base64url");
  return createHash("sha256").update(key).digest().subarray(0, 16).toString("base64url");
}
function firstEvent(url) {
  const ws = new WebSocket(url);
  return new Promise(r => { ws.onmessage = e => { r(JSON.parse(e.data).t); ws.close(); }; ws.onclose = e => r(e.code); });
}

test("without the token a Mac is refused", async () => {
  assert.equal(await firstEvent(`${base}/v1/mac?room=${room()}`), 1006);
  assert.equal(await firstEvent(`${base}/v1/mac?room=${room()}&token=wrong!`), 1006);
});

test("with the token a Mac gets its challenge", async () => {
  assert.equal(await firstEvent(`${base}/v1/mac?room=${room()}&token=s3cret`), "challenge");
});
