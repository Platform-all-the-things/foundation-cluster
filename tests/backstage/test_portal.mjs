import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const chartDir = path.resolve(__dirname, "../../charts/backstage");

test("charts/backstage pins real upstream Backstage image by OCI digest", () => {
  const values = fs.readFileSync(path.join(chartDir, "values.yaml"), "utf8");
  assert.match(values, /repository:\s*ghcr\.io\/backstage\/backstage/);
  assert.match(values, /digest:\s*"sha256:[a-f0-9]{64}"/);
  assert.doesNotMatch(values, /tag:\s*"?latest"?/);
  assert.equal(
    fs.existsSync(path.join(chartDir, "files/server.mjs")),
    false,
    "stand-in server.mjs must be removed",
  );
});

test("catalog-info.yaml defines all platform entities including API definitions", () => {
  const raw = fs.readFileSync(path.join(chartDir, "catalog/catalog-info.yaml"), "utf8");
  const docs = raw.split(/^---\s*$/m).map((d) => d.trim()).filter(Boolean);
  assert.equal(docs.length, 13, "expected 13 catalog entities");
  const apiDocs = docs.filter((d) => /^kind:\s*API$/m.test(d));
  assert.equal(apiDocs.length, 2, "expected 2 API entities");
  for (const apiDoc of apiDocs) {
    assert.match(apiDoc, /^\s+definition:\s*\|/m, "API entity must include spec.definition");
  }
});

test("golden-path scaffolder template enforces repo naming grammar and rejects :latest", () => {
  const tpl = fs.readFileSync(path.join(chartDir, "catalog/template-golden-path.yaml"), "utf8");
  assert.match(tpl, /kind:\s*Template/);
  assert.match(tpl, /action:\s*catalog:write/);
  assert.match(tpl, /action:\s*debug:log/);

  const repoMatch = tpl.match(/repoName:[\s\S]*?pattern:\s*"([^"]+)"/);
  assert.ok(repoMatch, "repoName pattern must be defined");
  const repoRe = new RegExp(repoMatch[1]);
  assert.equal(repoRe.test("release-ledger-audit"), true);
  assert.equal(repoRe.test("Invalid_Repo"), false);

  const tagMatch = tpl.match(/imageTag:[\s\S]*?pattern:\s*"([^"]+)"/);
  assert.ok(tagMatch, "imageTag pattern must be defined");
  const tagRe = new RegExp(tagMatch[1]);
  assert.equal(tagRe.test("22-alpine"), true);
  assert.equal(tagRe.test("latest"), false);
});
