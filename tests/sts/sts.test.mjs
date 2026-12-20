import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, createSign } from "node:crypto";
import { createSts, verifyIssued, GRANT, JWT_TYPE } from "../../tools/sts/sts.mjs";

const TD = "kind.example.test", A = `spiffe://${TD}/ns/demo/sa/agent-a`, B = `spiffe://${TD}/ns/demo/sa/agent-b`;
const kp = generateKeyPairSync("ec", { namedCurve: "P-256" });
const other = generateKeyPairSync("ec", { namedCurve: "P-256" });
const jwk = { ...kp.publicKey.export({ format: "jwk" }), kid: "k1", use: "jwt-svid" };
const jwks = { keys: [jwk] };
const NOW = 1_800_000_000;
const policy = { trustDomain: TD, audience: "sts", ttlSeconds: 300, grants: { [A]: { "erp-mcp": ["read"], "litellm": ["chat"] } } };
const KEY = "x".repeat(40);
const mk = (claims, { key = kp.privateKey, kid = "k1", alg = "ES256" } = {}) => {
  const h = Buffer.from(JSON.stringify({ alg, kid, typ: "JWT" })).toString("base64url");
  const b = Buffer.from(JSON.stringify(claims)).toString("base64url");
  const s = createSign("sha256"); s.update(`${h}.${b}`);
  return `${h}.${b}.${s.sign({ key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
};
const svid = (over = {}, o) => mk({ sub: A, aud: ["sts"], exp: NOW + 60, iat: NOW, ...over }, o);
const audits = [];
const sts = createSts({ policy, jwks: () => jwks, signingKey: KEY, now: () => NOW, audit: (e) => audits.push(e) });
const form = (over = {}) => ({ grant_type: GRANT, subject_token_type: JWT_TYPE, subject_token: svid(), audience: "erp-mcp", ...over });
const refused = (f, error) => assert.throws(() => sts.exchange(f), (e) => e.error === error, JSON.stringify(f).slice(0, 80));

test("a valid JWT-SVID is exchanged for a short-lived token for one audience", () => {
  const r = sts.exchange(form());
  assert.equal(r.token_type, "Bearer"); assert.equal(r.scope, "read"); assert.equal(r.expires_in, 300);
  const c = verifyIssued(r.access_token, { signingKey: KEY, audience: "erp-mcp", now: () => NOW });
  assert.equal(c.sub, A); assert.equal(c.act.sub, A); assert.equal(c.exp, NOW + 300);
  assert.deepEqual(audits.at(-1), { outcome: "issued", sub: A, target: "erp-mcp", scope: "read" });
});
test("the issued token is only valid for its audience and until it expires", () => {
  const t = sts.exchange(form()).access_token;
  assert.throws(() => verifyIssued(t, { signingKey: KEY, audience: "litellm", now: () => NOW }), /wrong audience/);
  assert.throws(() => verifyIssued(t, { signingKey: KEY, audience: "erp-mcp", now: () => NOW + 301 }), /expired/);
  assert.throws(() => verifyIssued(t, { signingKey: "y".repeat(40), audience: "erp-mcp", now: () => NOW }), /bad signature/);
});
test("a narrower scope is allowed, a broader one is refused", () => {
  assert.equal(sts.exchange(form({ scope: "read" })).scope, "read");
  refused(form({ scope: "read write" }), "invalid_scope");
});
test("refused: wrong grant type, wrong token type, missing audience", () => {
  refused(form({ grant_type: "client_credentials" }), "unsupported_grant_type");
  refused(form({ subject_token_type: "urn:ietf:params:oauth:token-type:access_token" }), "invalid_request");
  refused(form({ audience: "" }), "invalid_target");
});
test("refused: not a JWT, signed by another key, unknown key id, unsupported algorithm", () => {
  refused(form({ subject_token: "abc" }), "invalid_request");
  refused(form({ subject_token: svid({}, { key: other.privateKey }) }), "invalid_grant");
  refused(form({ subject_token: svid({}, { kid: "nope" }) }), "invalid_grant");
  refused(form({ subject_token: svid({}, { alg: "none" }) }), "invalid_grant");
});
test("refused: expired, not yet valid, wrong audience, other trust domain", () => {
  refused(form({ subject_token: svid({ exp: NOW - 1 }) }), "invalid_grant");
  refused(form({ subject_token: svid({ nbf: NOW + 600 }) }), "invalid_grant");
  refused(form({ subject_token: svid({ aud: ["another-service"] }) }), "invalid_grant");
  refused(form({ subject_token: svid({ sub: "spiffe://evil.example/ns/demo/sa/agent-a" }) }), "invalid_grant");
});
test("refused: identity without grants, or asking for an audience it was not granted", () => {
  refused(form({ subject_token: svid({ sub: B }) }), "access_denied");
  refused(form({ audience: "erp-write-api" }), "access_denied");
});
test("refusals are audited with the reason and never include the token", () => {
  refused(form({ audience: "erp-write-api" }), "access_denied");
  const last = audits.at(-1);
  assert.equal(last.outcome, "refused"); assert.ok(last.reason); assert.ok(!JSON.stringify(last).includes("eyJ"));
});
test("TTL is capped and a weak signing key is refused at startup", () => {
  const long = createSts({ policy: { ...policy, ttlSeconds: 86400 }, jwks: () => jwks, signingKey: KEY, now: () => NOW });
  assert.equal(long.exchange(form()).expires_in, 900);
  assert.throws(() => createSts({ policy, jwks: () => jwks, signingKey: "short" }), /signing key/);
});
