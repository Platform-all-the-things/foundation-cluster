// HTTP front of the token-exchange service. POST /token (form or JSON) -> RFC 8693 response or OAuth error. GET /healthz.
import http from "node:http";
import { readFileSync } from "node:fs";
import { createSts, ExchangeError } from "./sts.mjs";

const policy = JSON.parse(readFileSync(process.env.STS_POLICY || "/config/policy.json", "utf8"));
const jwksPath = process.env.STS_JWKS || "/config/jwks.json";
const signingKey = readFileSync(process.env.STS_SIGNING_KEY_FILE || "/secret/signing-key", "utf8").trim();
const sts = createSts({ policy, jwks: () => JSON.parse(readFileSync(jwksPath, "utf8")), signingKey, audit: (e) => console.log(JSON.stringify({ audit: e })) });
http.createServer(async (req, res) => {
  const send = (code, body) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(body)); };
  if (req.method === "GET" && req.url === "/healthz") return send(200, { ok: true });
  if (req.method !== "POST" || req.url !== "/token") return send(404, { error: "not_found" });
  let raw = ""; for await (const c of req) { raw += c; if (raw.length > 16384) return send(413, { error: "invalid_request" }); }
  let form;
  try { form = (req.headers["content-type"] || "").includes("json") ? JSON.parse(raw) : Object.fromEntries(new URLSearchParams(raw)); }
  catch { return send(400, { error: "invalid_request", error_description: "unreadable body" }); }
  try { send(200, sts.exchange(form)); }
  catch (e) { if (e instanceof ExchangeError) return send(e.status, { error: e.error, error_description: e.message }); console.error(e); send(500, { error: "server_error" }); }
}).listen(8080, () => console.log("sts listening on 8080"));
