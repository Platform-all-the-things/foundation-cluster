// Minimal ERP stand-in for the agent hop test: one open credit hold, and a count of release calls
// so the test can prove that a recommendation never releases anything.
import http from "node:http";
const hold = { id: "H-2", orderId: "SO-2", customerId: "C-1002", stage: "credit", status: "open", notes: [] };
const stats = { releases: 0, notes: 0 };
http.createServer(async (req, res) => {
  let raw = ""; for await (const c of req) raw += c;
  const send = (code, body) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(body)); };
  if (req.method === "GET" && req.url === "/_stats") return send(200, stats);
  if (req.method === "GET" && req.url === "/v1/holds/H-2") return send(200, hold);
  if (req.method === "GET" && req.url.startsWith("/v1/holds?")) return send(200, { items: [hold] });
  if (req.method === "POST" && req.url === "/v1/holds/H-2/notes") { stats.notes++; return send(200, {}); }
  if (req.method === "POST" && req.url === "/v1/holds/H-2/release") { stats.releases++; hold.status = "released"; return send(200, {}); }
  send(404, { title: "not found" });
}).listen(8080, () => console.log("fake erp on 8080"));
