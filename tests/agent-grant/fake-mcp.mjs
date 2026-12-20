// Minimal MCP tool server (streamable HTTP, JSON responses) for the grant test. It OFFERS two tools, a read tool and a
// write tool, and logs every tools/call, so the test can prove which one an agent was allowed to reach.
import http from "node:http";
const tools = [
  { name: "get_customer_credit", description: "Credit limit, exposure and risk tier for a customer.", inputSchema: { type: "object", properties: { customerId: { type: "string" } }, required: ["customerId"] } },
  { name: "release_hold", description: "Release an order hold in the ERP. Write operation.", inputSchema: { type: "object", properties: { holdId: { type: "string" } }, required: ["holdId"] } },
];
http.createServer(async (req, res) => {
  let raw = ""; for await (const c of req) raw += c;
  if (req.method !== "POST") { res.writeHead(200, { "content-type": "application/json" }); return res.end("{}"); }
  let m = {}; try { m = JSON.parse(raw); } catch { /* ignore */ }
  const reply = (result) => { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ jsonrpc: "2.0", id: m.id, result })); };
  if (m.id === undefined) { res.writeHead(202); return res.end(); }
  if (m.method === "initialize") return reply({ protocolVersion: m.params?.protocolVersion || "2025-03-26", capabilities: { tools: {} }, serverInfo: { name: "fake-hold-desk-mcp", version: "0.0.1" } });
  if (m.method === "tools/list") return reply({ tools });
  if (m.method === "tools/call") {
    console.log(JSON.stringify({ called: m.params?.name, args: m.params?.arguments }));
    return reply({ content: [{ type: "text", text: JSON.stringify({ creditLimit: 10000, openExposure: 12000, riskTier: "C" }) }] });
  }
  reply({});
}).listen(8080, () => console.log("fake mcp on 8080"));
