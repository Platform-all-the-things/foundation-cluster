// OpenAI-compatible stand-in for a model, so the workflow runs end to end with no external call and no key.
// It records what it was asked (for the test to inspect) and answers with a fixed, valid recommendation.
import http from "node:http";
const answer = JSON.stringify({ recommendation: "keep_hold", rationale: "stub model: customer is over the credit limit" });
http.createServer(async (req, res) => {
  let raw = ""; for await (const c of req) raw += c;
  if (req.method === "GET") { res.writeHead(200, { "content-type": "application/json" }); return res.end(JSON.stringify({ data: [{ id: "stub-model", object: "model" }] })); }
  let body = {}; try { body = JSON.parse(raw); } catch { /* ignore */ }
  const text = (m) => typeof m.content === "string" ? m.content : JSON.stringify(m.content);
  console.log(JSON.stringify({ seen: true, path: req.url, model: body.model, stream: !!body.stream,
    system: (body.messages || []).filter((m) => m.role === "system").map(text).join(" ").slice(0, 400),
    user: (body.messages || []).filter((m) => m.role === "user").map(text).join(" ").slice(0, 400) }));
  const base = { id: "chatcmpl-stub", object: "chat.completion", created: 0, model: body.model || "stub-model" };
  if (body.stream) {
    res.writeHead(200, { "content-type": "text/event-stream" });
    res.write(`data: ${JSON.stringify({ ...base, object: "chat.completion.chunk", choices: [{ index: 0, delta: { role: "assistant", content: answer }, finish_reason: null }] })}\n\n`);
    res.write(`data: ${JSON.stringify({ ...base, object: "chat.completion.chunk", choices: [{ index: 0, delta: {}, finish_reason: "stop" }] })}\n\n`);
    return res.end("data: [DONE]\n\n");
  }
  res.writeHead(200, { "content-type": "application/json" });
  res.end(JSON.stringify({ ...base, choices: [{ index: 0, message: { role: "assistant", content: answer }, finish_reason: "stop" }], usage: { prompt_tokens: 10, completion_tokens: 10, total_tokens: 20 } }));
}).listen(8080, () => console.log("stub llm on 8080"));
