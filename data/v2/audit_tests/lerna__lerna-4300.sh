#!/bin/bash
set -euo pipefail
cd /testbed

# ---------------------------------------------------------------------------
# SWE-Bench-ProMax V2.1 additive enhancement check for lerna__lerna-4300
#
# Runs AFTER the official eval_script.sh has succeeded (build tree is warm,
# `npx nx build lerna` already ran, network is disabled).
#
# Purely additive & behavioral:
#   1. Verifies the built `lerna` package ships `lerna-module-data.js` and
#      that actually loading/running the built `create` command entry points
#      in Node succeeds without MODULE_NOT_FOUND (supports BOTH sibling copies
#      and runtime fallback path resolution like require.resolve(..., {paths})).
#   2. Verifies `libs/commands/create/tsconfig.json` references a non-empty
#      `tsconfig.spec.json` build (explicitly required by problem.md).
# ---------------------------------------------------------------------------

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

CHECK_DIR="$(mktemp -d /tmp/promax_v21_lerna4300.XXXXXX)"
trap 'rm -rf "${CHECK_DIR}"' EXIT
CHECK_JS="${CHECK_DIR}/enhanced_check_promax_v21_test.js"

cat > "${CHECK_JS}" <<'PROMAX_V21_CHECK_EOF'
/* eslint-disable */
"use strict";
const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");

const ROOT = "/testbed";
const CREATE_LIB = path.join(ROOT, "libs/commands/create");
const failures = [];
const notes = [];

function fail(id, msg) {
  failures.push(`[${id}] ${msg}`);
}
function ok(id, msg) {
  notes.push(`[${id}] OK: ${msg}`);
}

function stripJsonComments(txt) {
  let out = "";
  let i = 0;
  const n = txt.length;
  while (i < n) {
    const ch = txt[i];
    if (ch === '"') {
      out += ch;
      i++;
      while (i < n) {
        if (txt[i] === "\\") {
          out += txt[i] + (txt[i + 1] || "");
          i += 2;
          continue;
        }
        out += txt[i];
        if (txt[i] === '"') {
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (ch === "/" && txt[i + 1] === "/") {
      while (i < n && txt[i] !== "\n") i++;
      continue;
    }
    if (ch === "/" && txt[i + 1] === "*") {
      i += 2;
      while (i < n && !(txt[i] === "*" && txt[i + 1] === "/")) i++;
      i += 2;
      continue;
    }
    out += ch;
    i++;
  }
  return out;
}
function readJson(p) {
  const raw = fs.readFileSync(p, "utf8");
  try {
    return JSON.parse(raw);
  } catch (e) {
    return JSON.parse(stripJsonComments(raw));
  }
}
function walk(dir, out) {
  out = out || [];
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch (e) {
    return out;
  }
  for (const e of entries) {
    const full = path.join(dir, e.name);
    if (e.isDirectory()) {
      if (e.name === "node_modules" || e.name === ".git") continue;
      walk(full, out);
    } else if (e.isFile()) {
      out.push(full);
    }
  }
  return out;
}

function resolveOutputDir() {
  const candidates = [];
  const projectJsonPath = path.join(ROOT, "packages/lerna/project.json");
  if (fs.existsSync(projectJsonPath)) {
    try {
      const pj = readJson(projectJsonPath);
      const targets = pj.targets || {};
      for (const name of Object.keys(targets)) {
        const opts = (targets[name] && targets[name].options) || {};
        if (typeof opts.outputPath === "string") {
          const op = opts.outputPath
            .replace(/\{workspaceRoot\}\/?/g, "")
            .replace(/\{projectRoot\}/g, "packages/lerna")
            .replace(/\{projectName\}/g, "lerna");
          candidates.push(path.resolve(ROOT, op));
        }
      }
    } catch (e) {
      /* fall through */
    }
  }
  candidates.push(path.join(ROOT, "dist/packages/lerna"));
  candidates.push(path.join(ROOT, "packages/lerna/dist"));
  for (const c of candidates) {
    if (fs.existsSync(path.join(c, "index.js"))) return c;
  }
  return null;
}

const OUT = resolveOutputDir();
if (!OUT) {
  fail("build-output", "could not locate the built `lerna` output directory (no index.js found)");
} else {
  console.log(`lerna build output: ${OUT}`);
}

// ---------------------------------------------------------------------------
// Check 1: Runtime verification that `lerna-module-data.js` is shipped in the
// built output AND every built create entry point loads & executes cleanly
// without MODULE_NOT_FOUND.
// ---------------------------------------------------------------------------
const SRC_ASSET = path.join(CREATE_LIB, "src/lib/lerna-module-data.js");
let srcAssetBuf = null;
if (!fs.existsSync(SRC_ASSET)) {
  fail("module-data-source", `expected runtime asset at ${path.relative(ROOT, SRC_ASSET)}`);
} else {
  srcAssetBuf = fs.readFileSync(SRC_ASSET);
  ok("module-data-source", `${path.relative(ROOT, SRC_ASSET)} present`);
}

if (OUT) {
  const shippedAssets = walk(OUT).filter((f) => path.basename(f) === "lerna-module-data.js");
  if (shippedAssets.length === 0) {
    fail("module-data-shipped", "no lerna-module-data.js shipped anywhere inside <lerna-output>");
  } else {
    const valid = shippedAssets.filter((f) => !srcAssetBuf || fs.readFileSync(f).equals(srcAssetBuf));
    if (valid.length === 0) {
      fail("module-data-shipped", "shipped lerna-module-data.js does not match source asset");
    } else {
      ok("module-data-shipped", `found ${valid.length} matching lerna-module-data.js file(s) in <lerna-output>`);
    }
  }

  // Runtime require check on every built create entry point (catches missing asset on
  // `<OUT>/commands/create/index.js` without penalizing runtime fallback resolution).
  const entryCandidates = [
    path.join(OUT, "index.js"),
    path.join(OUT, "commands/create/index.js"),
    path.join(OUT, "commands/create/command.js"),
  ].filter((p) => fs.existsSync(p));

  for (const entry of entryCandidates) {
    try {
      const mod = require(entry);
      ok("runtime-require", `require(${path.relative(OUT, entry)}) succeeded (${typeof mod})`);
    } catch (err) {
      fail("runtime-require", `require(${path.relative(OUT, entry)}) threw: ${err && err.message}`);
    }
  }

  // Also test invoking the built create command in a temporary isolated workspace
  // so lazy resolvers (resolved inside CreateCommand.initialize/execute) are exercised too.
  const cliEntry = path.join(OUT, "cli.js");
  const createEntry = fs.existsSync(path.join(OUT, "commands/create/index.js"))
    ? path.join(OUT, "commands/create/index.js")
    : null;
  if (fs.existsSync(cliEntry) || createEntry) {
    const tmpRepo = fs.mkdtempSync("/tmp/promax_lerna_repo_");
    try {
      fs.writeFileSync(
        path.join(tmpRepo, "package.json"),
        JSON.stringify({ name: "promax-root", private: true, workspaces: ["packages/*"] }, null, 2)
      );
      fs.writeFileSync(
        path.join(tmpRepo, "lerna.json"),
        JSON.stringify({ version: "0.0.0", packages: ["packages/*"] }, null, 2)
      );
      fs.mkdirSync(path.join(tmpRepo, "packages"), { recursive: true });
      execFileSync("git", ["init", "-q"], { cwd: tmpRepo });
      execFileSync("git", ["config", "user.email", "promax@test.local"], { cwd: tmpRepo });
      execFileSync("git", ["config", "user.name", "ProMax"], { cwd: tmpRepo });
      execFileSync("git", ["add", "."], { cwd: tmpRepo });
      execFileSync("git", ["commit", "-q", "-m", "init"], { cwd: tmpRepo });

      const binToRun = fs.existsSync(cliEntry) ? cliEntry : path.join(ROOT, "packages/lerna/bin/lerna.js");
      if (fs.existsSync(binToRun)) {
        try {
          execFileSync(process.execPath, [binToRun, "create", "promax-pkg", "--yes"], {
            cwd: tmpRepo,
            stdio: "pipe",
            timeout: 30000,
          });
          if (!fs.existsSync(path.join(tmpRepo, "packages/promax-pkg/package.json"))) {
            fail("runtime-create", "built lerna create exited 0 but did not create packages/promax-pkg/package.json");
          } else {
            ok("runtime-create", "built lerna create promax-pkg --yes succeeded end-to-end");
          }
        } catch (err) {
          const stderr = (err && err.stderr ? err.stderr.toString() : "") + (err && err.message ? err.message : "");
          if (/lerna-module-data|MODULE_NOT_FOUND|Cannot find module/i.test(stderr)) {
            fail("runtime-create", `built lerna create failed to resolve runtime module: ${stderr.slice(0, 300)}`);
          } else {
            ok("runtime-create", `cli create exited non-zero for non-module reason (ignored): ${stderr.slice(0, 120)}`);
          }
        }
      }
    } finally {
      fs.rmSync(tmpRepo, { recursive: true, force: true });
    }
  }
}

// ---------------------------------------------------------------------------
// Check 2: libs/commands/create TypeScript configuration includes spec build
// ---------------------------------------------------------------------------
const LIB_TSCONFIG = path.join(CREATE_LIB, "tsconfig.json");
const SPEC_TSCONFIG = path.join(CREATE_LIB, "tsconfig.spec.json");

if (!fs.existsSync(SPEC_TSCONFIG)) {
  fail("spec-tsconfig", "libs/commands/create/tsconfig.spec.json is missing (no spec TypeScript build)");
} else if (!fs.existsSync(LIB_TSCONFIG)) {
  fail("spec-tsconfig", "libs/commands/create/tsconfig.json is missing");
} else {
  const libTsconfig = readJson(LIB_TSCONFIG);
  const refs = (libTsconfig.references || []).map((r) => String(r && r.path));
  if (!refs.some((p) => /tsconfig\.spec\.json$/.test(p))) {
    fail(
      "spec-tsconfig",
      `libs/commands/create/tsconfig.json does not reference ./tsconfig.spec.json (references: ${JSON.stringify(refs)})`
    );
  } else {
    ok("spec-tsconfig", "tsconfig.json references the spec build");
  }

  const spec = readJson(SPEC_TSCONFIG);
  const include = Array.isArray(spec.include) ? spec.include.map(String) : [];
  if (include.length === 0) {
    fail("spec-include", "libs/commands/create/tsconfig.spec.json has empty include array");
  } else {
    ok("spec-include", `spec tsconfig include is non-empty: ${JSON.stringify(include)}`);
  }
}

console.log("");
for (const n of notes) console.log(n);
if (failures.length > 0) {
  console.log("");
  console.log("PROMAX_V21_ENHANCED_CHECK: FAILED");
  for (const f of failures) console.log("  FAIL " + f);
  process.exit(1);
}
console.log("");
console.log("PROMAX_V21_ENHANCED_CHECK: PASSED");
process.exit(0);
PROMAX_V21_CHECK_EOF

set +e
node "${CHECK_JS}"
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
