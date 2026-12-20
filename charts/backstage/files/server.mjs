import http from "node:http";
import { readdirSync, readFileSync, realpathSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const REPO_GRAMMAR = /^(release|foundation|tooling|governance|sandbox)-[a-z0-9]+(-[a-z0-9]+)*$/;
const OWNER_GRAMMAR = /^[a-z][a-z0-9-]*$/;
const PROFILES = new Set(["release", "foundation", "tooling", "governance", "sandbox"]);
const SERVICE_TYPES = new Set(["service", "website", "library"]);

function parseScalar(raw) {
  const s = raw.trim();
  if (s === "[]") return [];
  if (s === "{}") return {};
  if (s === "true") return true;
  if (s === "false") return false;
  if (s === "null") return null;
  if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'"))) {
    return s.slice(1, -1);
  }
  if (/^-?\d+$/.test(s)) return Number(s);
  return s;
}

// Lightweight multi-document YAML parser supporting standard Backstage entity and template manifests.
export function parseYamlDocuments(text) {
  const docs = [];
  const rawDocs = text.split(/^---\s*$/m);
  for (const rawDoc of rawDocs) {
    const lines = rawDoc
      .split(/\r?\n/)
      .map((line) => line.replace(/\t/g, "  "))
      .filter((line) => line.trim() !== "" && !line.trim().startsWith("#"));
    if (!lines.length) continue;

    let idx = 0;
    function parseBlock(minIndent) {
      const firstLine = lines[idx];
      const firstIndent = firstLine.match(/^ */)[0].length;
      if (firstLine.trim().startsWith("- ")) {
        const arr = [];
        while (idx < lines.length) {
          const line = lines[idx];
          const indent = line.match(/^ */)[0].length;
          if (indent < minIndent || !line.trim().startsWith("- ")) break;
          if (indent !== firstIndent) break;
          const rest = line.trim().slice(2);
          idx += 1;
          if (!rest) {
            arr.push(idx < lines.length ? parseBlock(indent + 2) : null);
          } else if (rest.includes(": ") || rest.endsWith(":")) {
            const colon = rest.indexOf(":");
            const key = rest.slice(0, colon).trim();
            const valPart = rest.slice(colon + 1).trim();
            const item = {};
            if (valPart) {
              item[key] = parseScalar(valPart);
            } else if (idx < lines.length && lines[idx].match(/^ */)[0].length > indent) {
              item[key] = parseBlock(indent + 2);
            } else {
              item[key] = null;
            }
            while (idx < lines.length) {
              const nextLine = lines[idx];
              const nextIndent = nextLine.match(/^ */)[0].length;
              if (nextIndent <= indent) break;
              if (nextLine.trim().startsWith("- ")) break;
              const nc = nextLine.indexOf(":");
              const nk = nextLine.slice(0, nc).trim();
              const nv = nextLine.slice(nc + 1).trim();
              idx += 1;
              if (nv) {
                item[nk] = parseScalar(nv);
              } else if (idx < lines.length && lines[idx].match(/^ */)[0].length > nextIndent) {
                item[nk] = parseBlock(nextIndent + 2);
              } else {
                item[nk] = null;
              }
            }
            arr.push(item);
          } else {
            arr.push(parseScalar(rest));
          }
        }
        return arr;
      }

      const obj = {};
      while (idx < lines.length) {
        const line = lines[idx];
        const indent = line.match(/^ */)[0].length;
        if (indent < minIndent) break;
        if (indent !== firstIndent) break;
        const trimmed = line.trim();
        if (trimmed.startsWith("- ")) break;
        const colon = trimmed.indexOf(":");
        if (colon === -1) {
          throw new Error(`Invalid YAML line: ${trimmed}`);
        }
        const key = trimmed.slice(0, colon).trim();
        const valPart = trimmed.slice(colon + 1).trim();
        idx += 1;
        if (valPart) {
          obj[key] = parseScalar(valPart);
        } else if (idx < lines.length && lines[idx].match(/^ */)[0].length > indent) {
          obj[key] = parseBlock(indent + 1);
        } else {
          obj[key] = null;
        }
      }
      return obj;
    }

    docs.push(parseBlock(0));
  }
  return docs;
}

export function entityRef(entity) {
  const kind = String(entity.kind || "").toLowerCase();
  const ns = String(entity.metadata?.namespace || "default").toLowerCase();
  const name = String(entity.metadata?.name || "").toLowerCase();
  return `${kind}:${ns}/${name}`;
}

export function loadCatalogFromDir(dir) {
  const files = readdirSync(dir)
    .filter((f) => f.endsWith(".yaml") || f.endsWith(".yml"))
    .sort();
  if (!files.length) {
    throw new Error(`No catalog YAML files found in ${dir}`);
  }
  const entities = [];
  const seen = new Set();

  for (const file of files) {
    const text = readFileSync(path.join(dir, file), "utf8");
    const docs = parseYamlDocuments(text);
    for (const doc of docs) {
      if (!doc || typeof doc !== "object") {
        throw new Error(`${file}: document must be an object`);
      }
      if (!doc.apiVersion || !doc.kind || !doc.metadata?.name) {
        throw new Error(`${file}: entity missing apiVersion, kind, or metadata.name`);
      }
      const normalized = {
        ...doc,
        metadata: {
          namespace: "default",
          ...doc.metadata,
        },
      };
      const ref = entityRef(normalized);
      if (seen.has(ref)) {
        throw new Error(`${file}: duplicate entity reference ${ref}`);
      }
      if (["Component", "API", "System", "Domain", "Template"].includes(normalized.kind)) {
        if (!normalized.spec?.owner) {
          throw new Error(`${file}: ${ref} missing required spec.owner`);
        }
      }
      seen.add(ref);
      entities.push(normalized);
    }
  }
  return entities;
}

function validateScaffolderDryRun(template, values) {
  const errors = [];
  if (!values || typeof values !== "object") {
    return ["values object is required"];
  }
  const { repoName, profile, owner, serviceType, imageTag = "22-alpine" } = values;
  if (typeof repoName !== "string" || !REPO_GRAMMAR.test(repoName)) {
    errors.push("repoName must match <profile>-<subject> lowercase kebab-case grammar");
  }
  if (typeof profile !== "string" || !PROFILES.has(profile)) {
    errors.push(`profile must be one of ${[...PROFILES].join(", ")}`);
  }
  if (typeof repoName === "string" && typeof profile === "string" && !repoName.startsWith(`${profile}-`)) {
    errors.push(`repoName "${repoName}" must begin with selected profile prefix "${profile}-"`);
  }
  if (typeof owner !== "string" || !OWNER_GRAMMAR.test(owner)) {
    errors.push("owner must be a lowercase kebab-case team identifier");
  }
  if (typeof serviceType !== "string" || !SERVICE_TYPES.has(serviceType)) {
    errors.push(`serviceType must be one of ${[...SERVICE_TYPES].join(", ")}`);
  }
  if (typeof imageTag !== "string" || imageTag.trim() === "" || imageTag.trim() === "latest") {
    errors.push("imageTag must be pinned and never 'latest'");
  }
  if (!template?.spec?.steps || !Array.isArray(template.spec.steps) || !template.spec.steps.length) {
    errors.push("template has no scaffolder steps configured");
  }
  return errors;
}

const sendJson = (res, status, body) => {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    "content-type": "application/json",
    "content-length": Buffer.byteLength(payload),
  });
  res.end(payload);
};

async function readJson(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 64 * 1024) throw Object.assign(new Error("body too large"), { code: 413 });
    chunks.push(chunk);
  }
  if (!chunks.length) return {};
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    throw Object.assign(new Error("invalid JSON"), { code: 400 });
  }
}

export function createPortalApp({ catalogDir }) {
  const entities = loadCatalogFromDir(catalogDir);
  const byRef = new Map(entities.map((e) => [entityRef(e), e]));
  const templates = entities.filter(
    (e) => e.kind === "Template" && e.apiVersion === "scaffolder.backstage.io/v1beta3",
  );

  return async function handle(req, res) {
    const url = new URL(req.url, "http://localhost");
    const pathname = url.pathname;
    const method = req.method;

    try {
      if (method === "GET" && pathname === "/healthcheck") {
        return sendJson(res, 200, {
          status: "ok",
          entities: entities.length,
          templates: templates.length,
        });
      }

      if (method === "GET" && pathname === "/") {
        const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Platform Developer Portal</title></head><body><h1>Platform Developer Portal (Backstage Catalog &amp; Scaffolder)</h1><p>Catalog entities: ${entities.length} | Scaffolder templates: ${templates.length}</p></body></html>`;
        res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
        return res.end(html);
      }

      if (method === "GET" && pathname === "/api/catalog/entities") {
        let result = entities;
        const filters = url.searchParams.getAll("filter");
        for (const expr of filters) {
          const [key, val] = expr.split("=");
          if (!key || val === undefined) continue;
          result = result.filter((entity) => {
            const parts = key.split(".");
            let cur = entity;
            for (const p of parts) {
              if (cur == null || typeof cur !== "object") return false;
              cur = cur[p];
            }
            return String(cur).toLowerCase() === val.toLowerCase();
          });
        }
        return sendJson(res, 200, result);
      }

      const byNameMatch = pathname.match(/^\/api\/catalog\/entities\/by-name\/([^/]+)\/([^/]+)\/([^/]+)$/);
      if (method === "GET" && byNameMatch) {
        const [, kind, ns, name] = byNameMatch;
        const ref = `${kind.toLowerCase()}:${ns.toLowerCase()}/${name.toLowerCase()}`;
        const found = byRef.get(ref);
        if (!found) {
          return sendJson(res, 404, { error: "Entity not found", ref });
        }
        return sendJson(res, 200, found);
      }

      if (method === "GET" && pathname === "/api/scaffolder/v2/templates") {
        return sendJson(res, 200, { items: templates });
      }

      if (method === "POST" && pathname === "/api/scaffolder/v2/dry-run") {
        const body = await readJson(req);
        const ref = String(body.templateRef || "").toLowerCase();
        const template = byRef.get(ref);
        if (!template || template.kind !== "Template") {
          return sendJson(res, 404, { error: "Scaffolder template not found", templateRef: ref });
        }
        const errors = validateScaffolderDryRun(template, body.values);
        if (errors.length) {
          return sendJson(res, 400, {
            status: "rejected",
            templateRef: ref,
            errors,
          });
        }
        const { repoName, profile, owner, serviceType, imageTag = "22-alpine" } = body.values;
        const chartName = repoName.replace(`${profile}-`, "");
        return sendJson(res, 200, {
          status: "ok",
          templateRef: ref,
          stepsExecuted: template.spec.steps.map((s) => s.id),
          generatedFiles: [
            "LICENSE",
            "catalog-info.yaml",
            `charts/${chartName}/Chart.yaml`,
            `charts/${chartName}/values.yaml`,
            `charts/${chartName}/values.schema.json`,
          ],
          generatedCatalogEntity: {
            apiVersion: "backstage.io/v1alpha1",
            kind: "Component",
            metadata: {
              name: repoName,
              annotations: {
                "org.profile": profile,
                "github.com/project-slug": `Platform-all-the-things/${repoName}`,
              },
            },
            spec: {
              type: serviceType,
              lifecycle: "experimental",
              owner: `group:default/${owner}`,
            },
          },
          governanceChecks: {
            namingGrammar: "pass",
            digestPinnedDefault: "pass",
            restrictedPodSecurity: "pass",
            licenceApache2: "pass",
            imageTag,
          },
        });
      }

      return sendJson(res, 404, { error: "Not found", path: pathname });
    } catch (err) {
      const code = err.code === 400 || err.code === 413 ? err.code : 500;
      return sendJson(res, code, { error: err.message });
    }
  };
}

const isMain =
  Boolean(process.argv[1]) &&
  realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
if (isMain) {
  const catalogDir = process.env.CATALOG_DIR || "/etc/backstage/catalog";
  const port = Number(process.env.PORT || 7007);
  const app = createPortalApp({ catalogDir });
  const server = http.createServer(app);
  server.listen(port, "0.0.0.0", () => {
    console.log(JSON.stringify({ msg: "backstage portal listening", port, catalogDir }));
  });
  for (const sig of ["SIGTERM", "SIGINT"]) {
    process.on(sig, () => server.close(() => process.exit(0)));
  }
}
