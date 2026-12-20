import { test } from "node:test";
import assert from "node:assert/strict";
import { jwksFromUrl } from "../../tools/sts/jwks.mjs";

const K = (kid) => ({ kty: "EC", crv: "P-256", x: "x", y: "y", kid, use: "jwt-svid" });
function server(initial) {
  const s = { calls: 0, status: 200, keys: initial };
  s.fetchImpl = async () => { s.calls++; return { ok: s.status === 200, status: s.status, json: async () => ({ keys: s.keys }) }; };
  return s;
}
let t = 0; const now = () => t;

test("first use fetches the keys; a fresh cache does not fetch again", async () => {
  t = 0; const s = server([K("a")]); const j = jwksFromUrl("u", { fetchImpl: s.fetchImpl, now });
  assert.throws(() => j.get(), /no current trust keys/);
  await j.ensure("a"); await j.ensure("a");
  assert.equal(s.calls, 1); assert.equal(j.get().keys[0].kid, "a");
});
test("an unknown key id triggers one refresh (rotation), rate limited", async () => {
  t = 0; const s = server([K("a")]); const j = jwksFromUrl("u", { fetchImpl: s.fetchImpl, now, minRefreshMs: 10_000 });
  await j.ensure("a");
  s.keys = [K("a"), K("b")]; t = 20_000;
  await j.ensure("b"); assert.equal(s.calls, 2); assert.ok(j.get().keys.some((k) => k.kid === "b"));
  t = 20_100; await j.ensure("zzz"); await j.ensure("zzz"); assert.equal(s.calls, 2, "a flood of unknown key ids must not hammer the endpoint");
});
test("old keys are refreshed after the ttl", async () => {
  t = 0; const s = server([K("a")]); const j = jwksFromUrl("u", { fetchImpl: s.fetchImpl, now, ttlMs: 1000, minRefreshMs: 0 });
  await j.ensure("a"); t = 5000; await j.ensure("a"); assert.equal(s.calls, 2);
});
test("when the endpoint fails the last good keys are served until maxStale, then everything is refused", async () => {
  t = 0; const s = server([K("a")]); const j = jwksFromUrl("u", { fetchImpl: s.fetchImpl, now, ttlMs: 1000, minRefreshMs: 0, maxStaleMs: 60_000 });
  await j.ensure("a"); s.status = 500;
  t = 30_000; await j.ensure("a"); assert.equal(j.get().keys[0].kid, "a");
  t = 61_000; await j.ensure("a"); assert.throws(() => j.get(), (e) => e.error === "temporarily_unavailable" && e.status === 503);
});
test("an empty or error answer never replaces good keys", async () => {
  t = 0; const s = server([K("a")]); const j = jwksFromUrl("u", { fetchImpl: s.fetchImpl, now, ttlMs: 1000, minRefreshMs: 0 });
  await j.ensure("a"); s.keys = []; t = 5000; await j.ensure("a");
  assert.equal(j.get().keys[0].kid, "a");
});
