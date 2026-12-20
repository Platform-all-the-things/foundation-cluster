import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createPortalApp, loadCatalogFromDir } from "../../charts/backstage/files/server.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const CATALOG_DIR = path.resolve(__dirname, "../../charts/backstage/catalog");

async function withServer(fn) {
  const server = http.createServer(createPortalApp({ catalogDir: CATALOG_DIR }));
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    await fn(async (reqPath, init) => {
      const res = await fetch(base + reqPath, init);
      return [res.status, await res.json().catch(() => null)];
    });
  } finally {
    server.close();
  }
}

const post = (body) => ({
  method: "POST",
  headers: { "content-type": "application/json" },
  body: typeof body === "string" ? body : JSON.stringify(body),
});

test("loads Backstage catalog entities and golden-path scaffolder template cleanly", () => {
  const entities = loadCatalogFromDir(CATALOG_DIR);
  const kinds = entities.reduce((acc, e) => {
    acc[e.kind] = (acc[e.kind] || 0) + 1;
    return acc;
  }, {});
  assert.equal(kinds.Domain, 1);
  assert.equal(kinds.Group, 1);
  assert.equal(kinds.System, 1);
  assert.equal(kinds.Component, 8);
  assert.equal(kinds.API, 2);
  assert.equal(kinds.Template, 1);
});

test("serves /healthcheck, /api/catalog/entities, entity lookup, and scaffolder templates", async () => {
  await withServer(async (f) => {
    const [hs, hb] = await f("/healthcheck");
    assert.equal(hs, 200);
    assert.equal(hb.status, "ok");
    assert.equal(hb.entities, 14);
    assert.equal(hb.templates, 1);

    const [cs, components] = await f("/api/catalog/entities?filter=kind=Component");
    assert.equal(cs, 200);
    assert.equal(components.length, 8);
    assert.ok(components.some((c) => c.metadata.name === "release-hold-desk-frontend"));

    const [es, fe] = await f("/api/catalog/entities/by-name/component/default/release-hold-desk-frontend");
    assert.equal(es, 200);
    assert.equal(fe.spec.type, "website");
    assert.equal(fe.spec.system, "system:default/hold-desk");

    const [ts, tb] = await f("/api/scaffolder/v2/templates");
    assert.equal(ts, 200);
    assert.equal(tb.items.length, 1);
    assert.equal(tb.items[0].metadata.name, "golden-path-platform-service");
  });
});

test("scaffolder dry-run succeeds for a valid governed service request", async () => {
  await withServer(async (f) => {
    const [status, body] = await f(
      "/api/scaffolder/v2/dry-run",
      post({
        templateRef: "template:default/golden-path-platform-service",
        values: {
          repoName: "release-billing-notifier",
          profile: "release",
          owner: "platform-foundation",
          serviceType: "service",
          imageTag: "22-alpine",
        },
      }),
    );
    assert.equal(status, 200);
    assert.equal(body.status, "ok");
    assert.deepEqual(body.stepsExecuted, ["fetch-skeleton", "governance-validate", "catalog-register"]);
    assert.ok(body.generatedFiles.includes("charts/billing-notifier/Chart.yaml"));
    assert.equal(body.generatedCatalogEntity.metadata.name, "release-billing-notifier");
    assert.equal(body.governanceChecks.namingGrammar, "pass");
  });
});

test("negative: scaffolder dry-run rejects bad repo name, profile prefix mismatch, and :latest image tag", async () => {
  await withServer(async (f) => {
    const [s1, b1] = await f(
      "/api/scaffolder/v2/dry-run",
      post({
        templateRef: "template:default/golden-path-platform-service",
        values: {
          repoName: "Bad_Repo_Name",
          profile: "release",
          owner: "platform-foundation",
          serviceType: "service",
        },
      }),
    );
    assert.equal(s1, 400);
    assert.equal(b1.status, "rejected");

    const [s2, b2] = await f(
      "/api/scaffolder/v2/dry-run",
      post({
        templateRef: "template:default/golden-path-platform-service",
        values: {
          repoName: "release-billing-notifier",
          profile: "foundation",
          owner: "platform-foundation",
          serviceType: "service",
        },
      }),
    );
    assert.equal(s2, 400);
    assert.ok(b2.errors.some((e) => e.includes("must begin with selected profile prefix")));

    const [s3, b3] = await f(
      "/api/scaffolder/v2/dry-run",
      post({
        templateRef: "template:default/golden-path-platform-service",
        values: {
          repoName: "release-billing-notifier",
          profile: "release",
          owner: "platform-foundation",
          serviceType: "service",
          imageTag: "latest",
        },
      }),
    );
    assert.equal(s3, 400);
    assert.ok(b3.errors.some((e) => e.includes("latest")));
  });
});

test("negative: unknown catalog entity and unknown template return 404", async () => {
  await withServer(async (f) => {
    assert.equal((await f("/api/catalog/entities/by-name/component/default/does-not-exist"))[0], 404);
    assert.equal(
      (await f("/api/scaffolder/v2/dry-run", post({ templateRef: "template:default/nope", values: {} })))[0],
      404,
    );
  });
});

test("negative: catalog loader fails closed on missing spec.owner or duplicate entity", () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "backstage-neg-"));
  try {
    writeFileSync(
      path.join(tmp, "bad-owner.yaml"),
      "apiVersion: backstage.io/v1alpha1\nkind: Component\nmetadata:\n  name: release-orphan\nspec:\n  type: service\n",
    );
    assert.throws(() => loadCatalogFromDir(tmp), /missing required spec\.owner/);

    writeFileSync(
      path.join(tmp, "bad-owner.yaml"),
      [
        "apiVersion: backstage.io/v1alpha1",
        "kind: Component",
        "metadata:",
        "  name: release-dup",
        "spec:",
        "  owner: group:default/platform-foundation",
        "---",
        "apiVersion: backstage.io/v1alpha1",
        "kind: Component",
        "metadata:",
        "  name: release-dup",
        "spec:",
        "  owner: group:default/platform-foundation",
      ].join("\n"),
    );
    assert.throws(() => loadCatalogFromDir(tmp), /duplicate entity reference/);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
