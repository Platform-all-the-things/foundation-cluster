// RFC 8693 token exchange for workload identity: a workload presents its SPIFFE JWT-SVID as the subject token and gets
// a short-lived token for ONE target audience with the scopes its SPIFFE ID is granted. Everything else is refused.
// No dependencies: signatures are checked with node:crypto against the trust domain's JWKS (the SPIFFE bundle).
import { createPublicKey, createVerify, createHmac, timingSafeEqual } from "node:crypto";

export const GRANT = "urn:ietf:params:oauth:grant-type:token-exchange";
export const JWT_TYPE = "urn:ietf:params:oauth:token-type:jwt";
const b64u = (b) => Buffer.from(b).toString("base64url");
const unb64u = (s) => Buffer.from(s, "base64url");

export class ExchangeError extends Error {
  constructor(error, description, status = 400) { super(description); this.error = error; this.status = status; }
}

function parseJwt(token) {
  const parts = String(token || "").split(".");
  if (parts.length !== 3 || !parts[0] || !parts[1] || !parts[2]) throw new ExchangeError("invalid_request", "subject_token is not a JWT");
  const sig = unb64u(parts[2]);
  if (b64u(sig) !== parts[2]) throw new ExchangeError("invalid_grant", "bad signature");
  try { return { header: JSON.parse(unb64u(parts[0])), claims: JSON.parse(unb64u(parts[1])), signed: `${parts[0]}.${parts[1]}`, sig }; }
  catch { throw new ExchangeError("invalid_request", "subject_token is not a JWT"); }
}

const ALGS = { RS256: { hash: "sha256" }, ES256: { hash: "sha256", dsa: "ieee-p1363" }, PS256: { hash: "sha256" } };

function verifySignature(jwt, jwks) {
  const alg = ALGS[jwt.header.alg];
  if (!alg) throw new ExchangeError("invalid_grant", `unsupported signing algorithm ${jwt.header.alg}`);
  const jwk = (jwks.keys || []).find((k) => k.kid === jwt.header.kid && (!k.use || k.use === "jwt-svid"));
  if (!jwk) throw new ExchangeError("invalid_grant", "the token is not signed by a key of this trust domain");
  if (jwk.alg && jwk.alg !== jwt.header.alg) throw new ExchangeError("invalid_grant", "token algorithm does not match signing key");
  const v = createVerify(alg.hash); v.update(jwt.signed);
  const key = createPublicKey({ key: jwk, format: "jwk" });
  const opts = alg.dsa ? { key, dsaEncoding: alg.dsa } : jwt.header.alg === "PS256" ? { key, padding: 6 } : key;
  if (!v.verify(opts, jwt.sig)) throw new ExchangeError("invalid_grant", "bad signature");
}

// policy: { trustDomain, audience (this STS), grants: { "<spiffe id>": { "<target audience>": ["scope", ...] } }, ttlSeconds }
export function createSts({ policy, jwks, signingKey, now = () => Math.floor(Date.now() / 1000), audit = () => {} }) {
  if (!policy?.trustDomain || !policy?.audience || !policy?.grants) throw new Error("policy needs trustDomain, audience and grants");
  if (!signingKey || String(signingKey).length < 32) throw new Error("signing key must be at least 32 characters");
  const ttl = Math.min(Number(policy.ttlSeconds || 300), 900);
  return {
    exchange(form) {
      const deny = (e, d, extra = {}) => { audit({ outcome: "refused", reason: d, ...extra }); throw new ExchangeError(e, d, e === "invalid_target" ? 400 : e === "access_denied" ? 403 : 400); };
      if (form.grant_type !== GRANT) deny("unsupported_grant_type", "grant_type must be the RFC 8693 token-exchange grant");
      if (form.subject_token_type !== JWT_TYPE) deny("invalid_request", "subject_token_type must be a JWT");
      const target = form.audience;
      if (!target || typeof target !== "string") deny("invalid_target", "audience is required");
      let jwt;
      try { jwt = parseJwt(form.subject_token); verifySignature(jwt, jwks()); }
      catch (e) { if (e instanceof ExchangeError) deny(e.error, e.message); throw e; }
      const c = jwt.claims, t = now();
      if (typeof c.exp !== "number" || !Number.isFinite(c.exp) || c.exp <= t) deny("invalid_grant", "the subject token has expired");
      if (c.nbf !== undefined && (typeof c.nbf !== "number" || !Number.isFinite(c.nbf) || c.nbf > t + 30)) deny("invalid_grant", "the subject token is not valid yet");
      if (c.iss !== undefined && (typeof c.iss !== "string" || (!c.iss.startsWith(`https://`) && !c.iss.startsWith(`spiffe://${policy.trustDomain}`)))) {
        deny("invalid_grant", "the subject token issuer is invalid");
      }
      const aud = Array.isArray(c.aud) ? c.aud : [c.aud];
      if (!aud.includes(policy.audience)) deny("invalid_grant", "the subject token was not issued for this exchange service");
      const sub = String(c.sub || "");
      if (!sub.startsWith(`spiffe://${policy.trustDomain}/`)) deny("invalid_grant", "the subject is not in this trust domain");
      const grant = policy.grants[sub];
      if (!grant) deny("access_denied", "this workload identity has no grants", { sub });
      const scopes = grant[target];
      if (!scopes) deny("access_denied", "this workload identity may not obtain a token for that audience", { sub, target });
      const asked = String(form.scope || "").split(/\s+/).filter(Boolean);
      const granted = asked.length ? asked : scopes;
      const extra = granted.filter((s) => !scopes.includes(s));
      if (extra.length) deny("invalid_scope", `scopes not granted: ${extra.join(" ")}`, { sub, target });
      const act = c.act && typeof c.act === "object" ? { sub, act: c.act } : { sub };
      const claims = { iss: `spiffe://${policy.trustDomain}/sts`, sub, aud: target, scope: granted.join(" "), iat: t, exp: t + ttl, act };
      const head = b64u(JSON.stringify({ alg: "HS256", typ: "JWT" })), body = b64u(JSON.stringify(claims));
      const sig = createHmac("sha256", signingKey).update(`${head}.${body}`).digest("base64url");
      audit({ outcome: "issued", sub, target, scope: claims.scope });
      return { access_token: `${head}.${body}.${sig}`, issued_token_type: JWT_TYPE, token_type: "Bearer", expires_in: ttl, scope: claims.scope };
    },
  };
}

// For the target service: verify a token this STS issued.
export function verifyIssued(token, { signingKey, audience, issuer, now = () => Math.floor(Date.now() / 1000) }) {
  const parts = String(token || "").split(".");
  if (parts.length !== 3 || !parts[0] || !parts[1] || !parts[2]) throw new Error("not a token");
  const [h, b, s] = parts;
  let header;
  try { header = JSON.parse(unb64u(h)); } catch { throw new Error("not a token"); }
  if (header?.alg !== "HS256") throw new Error("unsupported signing algorithm");
  const want = createHmac("sha256", signingKey).update(`${h}.${b}`).digest();
  const got = unb64u(s);
  if (want.length !== got.length || !timingSafeEqual(want, got)) throw new Error("bad signature");
  const c = JSON.parse(unb64u(b));
  if (issuer && c.iss !== issuer) throw new Error("wrong issuer");
  if (c.aud !== audience) throw new Error("wrong audience");
  const t = now();
  if (typeof c.exp !== "number" || !Number.isFinite(c.exp) || c.exp <= t) throw new Error("expired");
  if (c.nbf !== undefined && (typeof c.nbf !== "number" || !Number.isFinite(c.nbf) || c.nbf > t + 30)) throw new Error("not valid yet");
  return c;
}
