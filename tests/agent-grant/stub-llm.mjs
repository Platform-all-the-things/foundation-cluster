// Scripted OpenAI-compatible model for the grant test. It logs which tools the agent OFFERED it, then
// calls get_customer_credit (normal ask) or tries release_hold (when the caller's text says RELEASE-ATTEMPT),
// and answers once a tool result is in.
import http from "node:http";
const final = JSON.stringify({ recommendation: "escalate", rationale: "stub model: exposure is over the limit" });
http.createServer(async (req, res) => {
  let raw = ""; for await (const c of req) raw += c;
  if (req.method === "GET") { res.writeHead(200, { "content-type": "application/json" }); return res.end(JSON.stringify({ data: [{ id: "stub-model", object: "model" }] })); }
  let body = {}; try { body = JSON.parse(raw); } catch { /* ignore */ }
  const msgs = body.messages || [];
  const text = (m) => typeof m.content === "string" ? m.content : JSON.stringify(m.content);
  const offered = (body.tools || []).map((t) => t.function?.name || t.name);
  const last = msgs[msgs.length - 1] || {};
  const user = msgs.filter((m) => m.role === "user").map(text).join(" ");
  console.log(JSON.stringify({ seen: true, offered, lastRole: last.role, attempt: user.includes("RELEASE-ATTEMPT") }));
  const base = { id: "chatcmpl-stub", object: "chat.completion", created: 0, model: body.model || "stub-model" };
  let message;
  if (last.role === "tool") message = { role: "assistant", content: final };
  else {
    const name = user.includes("RELEASE-ATTEMPT") ? "release_hold" : "get_customer_credit";
    const args = name === "release_hold" ? { holdId: "H-2" } : { customerId: "C-1002" };
    message = { role: "assistant", content: null, tool_calls: [{ id: "call_1", type: "function", function: { name, arguments: JSON.stringify(args) } }] };
  }
  const finish = message.tool_calls ? "tool_calls" : "stop";
  if (body.stream) {
    res.writeHead(200, { "content-type": "text/event-stream" });
    const delta = message.tool_calls ? { role: "assistant", tool_calls: message.tool_calls.map((c, i) => ({ index: i, ...c })) } : { role: "assistant", content: message.content };
    res.write(`data: ${JSON.stringify({ ...base, object: "chat.completion.chunk", choices: [{ index: 0, delta, finish_reason: null }] })}\n\n`);
    res.write(`data: ${JSON.stringify({ ...base, object: "chat.completion.chunk", choices: [{ index: 0, delta: {}, finish_reason: finish }] })}\n\n`);
    return res.end("data: [DONE]\n\n");
  }
  res.writeHead(200, { "content-type": "application/json" });
  res.end(JSON.stringify({ ...base, choices: [{ index: 0, message, finish_reason: finish }], usage: { prompt_tokens: 10, completion_tokens: 10, total_tokens: 20 } }));
}).listen(8080, () => console.log("stub llm on 8080"));
