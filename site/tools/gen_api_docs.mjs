#!/usr/bin/env node
// Generate the Starlight API reference from `odin doc gpu`.
//
// Usage (from repo root):
//   node site/tools/gen_api_docs.mjs
//   npm --prefix site run docs
//
// Writes generated Markdown pages to src/content/docs/docs/api/: an overview,
// one index page per category and one page per public API item. Only public
// package files are included; internal backend/tracker helpers stay out of the
// published reference.

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const GPU_DIR = path.join(ROOT, "gpu");
const OUT_DIR = path.join(ROOT, "site", "src", "content", "docs", "docs", "api");
const REPO_URL = "https://github.com/Capati/odin-gpu";

const PUBLIC_FILES = new Set([
  "adapter.odin", "bind_group.odin", "bind_group_layout.odin", "blas.odin", "buffer.odin",
  "callbacks.odin", "command_buffer.odin", "command_encoder.odin", "commands.odin",
  "common.odin", "compute_pass.odin", "compute_pipeline.odin", "config.odin",
  "constants.odin", "device.odin", "external_texture.odin", "features.odin", "handle.odin",
  "instance.odin", "limits.odin", "pipeline_cache.odin", "pipeline_layout.odin",
  "query_set.odin", "queue.odin", "range.odin", "ray_tracing_pass.odin",
  "ray_tracing_pipeline.odin", "render_bundle.odin", "render_bundle_encoder.odin",
  "render_pass.odin", "render_pipeline.odin", "sampler.odin", "shader_module.odin",
  "shader_module_dxbc_files.odin", "surface.odin", "texture.odin", "texture_format.odin",
  "texture_view.odin", "tlas.odin", "to_bytes.odin", "utils.odin", "version.odin",
]);

const CATEGORIES = [
  { id: "procedures", label: "Procedures", kind: "procedure" },
  { id: "structs", label: "Structs", kind: "struct" },
  { id: "enums", label: "Enums", kind: "enum" },
  { id: "unions", label: "Unions", kind: "union" },
  { id: "types", label: "Types", kind: "type" },
  { id: "constants", label: "Constants", kind: "constant" },
];

const SECTION_KIND = {
  constants: "constant",
  variables: "variable",
  procedures: "procedure",
  types: "type",
};

function summarize(doc) {
  const first = doc.split(/\n\s*\n/, 1)[0].replace(/\s+/g, " ").trim();
  const plain = first
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1");
  return plain.length > 220 ? `${plain.slice(0, 217).trimEnd()}...` : plain;
}

function splitTopLevel(text, separator = ",") {
  const parts = [];
  let current = "";
  let depth = 0;
  for (const ch of text) {
    if (ch === "(" || ch === "[" || ch === "{") depth += 1;
    else if (ch === ")" || ch === "]" || ch === "}") depth -= 1;
    if (ch === separator && depth === 0) {
      parts.push(current.trim());
      current = "";
    } else {
      current += ch;
    }
  }
  if (current.trim()) parts.push(current.trim());
  return parts;
}

function formatSignature(signature, group) {
  let sig = signature.trim();
  if (group === "procedures") {
    sig = sig.replace(/\s*\{\.\.\.\}$/, "");
  }
  if (group === "structs" || group === "unions" || group === "enums") {
    const first = sig.indexOf("{");
    const last = sig.lastIndexOf("}");
    if (first > 0 && last > first) {
      const head = sig.slice(0, first + 1);
      const body = sig.slice(first + 1, last);
      const tail = sig.slice(last + 1);
      const entries = splitTopLevel(body).filter(Boolean);
      if (entries.length > 0) {
        return `${head}\n${entries.map((entry) => `    ${entry},`).join("\n")}\n}${tail}`;
      }
    }
  }
  return sig;
}

function lineFromOffset(relFile, offset) {
  const file = path.join(GPU_DIR, relFile);
  if (!existsSync(file) || !Number.isFinite(offset)) return 0;
  const bytes = readFileSync(file);
  let line = 1;
  for (let i = 0; i < bytes.length && i < offset; i += 1) {
    if (bytes[i] === 0x0a) line += 1;
  }
  return line;
}

function buildSourceMap() {
  const map = new Map();
  for (const file of readdirSync(GPU_DIR)) {
    if (!file.endsWith(".odin")) continue;
    const lines = readFileSync(path.join(GPU_DIR, file), "utf8").split(/\r?\n/);
    for (let i = 0; i < lines.length; i += 1) {
      const match = /^([A-Za-z_]\w*)\s*::/.exec(lines[i]);
      if (match && !map.has(match[1])) {
        map.set(match[1], { file, line: i + 1 });
      }
    }
  }
  return map;
}

function parseOdinDoc(output) {
  const sections = [];
  let section = null;
  let current = null;

  for (const raw of output.split(/\r?\n/)) {
    const line = raw.replace(/\r$/, "");
    const trimmed = line.trim();

    if (
      line.startsWith("\t") &&
      !line.startsWith("\t\t") &&
      Object.prototype.hasOwnProperty.call(SECTION_KIND, trimmed)
    ) {
      section = trimmed;
      current = null;
      continue;
    }
    if (section === null) continue;

    if (line.startsWith("\t\t") && !line.startsWith("\t\t\t")) {
      const content = line.slice(2);
      const nameMatch = /^([^\s:]+)\s*::/.exec(content);
      if (!nameMatch) {
        current = null;
        continue;
      }
      const sourceMatch = /\/\*\s*gpu:([^!]+)!(\d+)\s*\*\/\s*$/.exec(content);
      const signature = content.replace(/\s*\/\*\s*gpu:[^*]+\*\/\s*$/, "").trim();
      current = {
        name: nameMatch[1],
        section,
        signature,
        sourceFile: sourceMatch ? sourceMatch[1] : null,
        sourceOffset: sourceMatch ? Number(sourceMatch[2]) : null,
        docLines: [],
      };
      sections.push(current);
    } else if (line.startsWith("\t\t\t") && current) {
      current.docLines.push(line.slice(3));
    } else if (trimmed === "" && current) {
      current.docLines.push("");
    }
    // Non-tabbed lines inside multiline constant values are intentionally skipped.
  }
  return sections;
}

function trimBlankLines(lines) {
  let start = 0;
  let end = lines.length;
  while (start < end && lines[start].trim() === "") start += 1;
  while (end > start && lines[end - 1].trim() === "") end -= 1;
  return lines.slice(start, end);
}

function groupFor(section, signature) {
  if (section === "procedures") return "procedures";
  if (section === "constants") return "constants";
  if (section === "variables") return "variables";
  if (section === "types") {
    if (/\s::\s*struct\b/.test(signature)) return "structs";
    if (/\s::\s*enum\b/.test(signature)) return "enums";
    if (/\s::\s*union\b/.test(signature)) return "unions";
    return "types";
  }
  return "types";
}

function frontmatter(fields) {
  const lines = ["---"];
  for (const [key, value] of Object.entries(fields)) {
    if (value && typeof value === "object" && !Array.isArray(value)) {
      lines.push(`${key}:`);
      for (const [childKey, childValue] of Object.entries(value)) {
        lines.push(`  ${childKey}: ${JSON.stringify(childValue)}`);
      }
    } else {
      lines.push(`${key}: ${JSON.stringify(value)}`);
    }
  }
  lines.push("---", "");
  return lines.join("\n");
}

function escapeInline(text) {
  return text.replace(/([\\`*_[\]<>])/g, "\\$1");
}

function writePage(name, content) {
  const file = path.join(OUT_DIR, name);
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, content.endsWith("\n") ? content : `${content}\n`, "utf8");
}

function main() {
  console.log("[docs] running odin doc gpu ...");
  let output;
  try {
    output = execFileSync("odin", ["doc", "gpu"], {
      cwd: ROOT,
      encoding: "utf8",
      maxBuffer: 64 * 1024 * 1024,
    });
  } catch (error) {
    console.error(`[docs] odin doc gpu failed: ${error.message}`);
    process.exit(1);
  }

  const sourceMap = buildSourceMap();
  const entries = parseOdinDoc(output);
  const items = [];

  for (const entry of entries) {
    if (entry.section === "variables") continue;
    if (entry.name.startsWith("_")) continue;

    let file = entry.sourceFile;
    let line = entry.sourceFile
      ? lineFromOffset(entry.sourceFile, entry.sourceOffset)
      : 0;
    if (!file) {
      const mapped = sourceMap.get(entry.name);
      if (!mapped) continue;
      file = mapped.file;
      line = mapped.line;
    }
    if (!PUBLIC_FILES.has(file)) continue;

    const group = groupFor(entry.section, entry.signature);
    const docLines = trimBlankLines(entry.docLines);
    const kind = group === "structs" ? "struct" : group === "enums" ? "enum" :
      group === "unions" ? "union" : group === "procedures" ? "procedure" :
      group === "constants" ? "constant" : "type";
    const doc = docLines.join("\n");
    const slug = entry.name.toLowerCase();
    items.push({
      name: entry.name,
      slug,
      group,
      kind,
      signature: formatSignature(entry.signature, group),
      doc,
      summary: summarize(doc),
      sourceFile: `gpu/${file}`,
      sourceLine: line,
      sourceURL: line > 0 ? `${REPO_URL}/blob/main/gpu/${file}#L${line}` : `${REPO_URL}/blob/main/gpu/${file}`,
    });
  }

  items.sort((a, b) => a.name.localeCompare(b.name, "en"));

  rmSync(OUT_DIR, { recursive: true, force: true });
  mkdirSync(OUT_DIR, { recursive: true });

  const counts = Object.fromEntries(CATEGORIES.map((category) => [category.id, 0]));
  const byCategory = Object.fromEntries(CATEGORIES.map((category) => [category.id, []]));
  for (const item of items) {
    counts[item.group] += 1;
    byCategory[item.group].push(item);
  }

  writePage(
    "index.md",
    frontmatter({
      title: "gpu API",
      description: "Public types, procedures and constants of the gpu package, generated from the Odin source documentation.",
      tableOfContents: false,
    }) +
      [
        "Public API of the `gpu` package, generated from Odin source documentation with `odin doc gpu`.",
        "",
        `${items.length} documented items across ${CATEGORIES.length} categories.`,
        "",
        "## Categories",
        "",
        ...CATEGORIES.map((category) => `- [${category.label}](${category.id}/) — ${counts[category.id]} items`),
        "",
        "Use the sidebar or the search box to find a specific type, procedure or constant.",
        "",
      ].join("\n"),
  );

  for (const category of CATEGORIES) {
    const categoryItems = byCategory[category.id];
    const lines = [
      `${categoryItems.length} documented ${category.label.toLowerCase()} in the \`gpu\` package.`,
      "",
      ...categoryItems.map((item) => {
        const summary = item.summary ? ` — ${escapeInline(item.summary)}` : "";
        return `- [\`${item.name}\`](${item.slug}/)${summary}`;
      }),
      "",
    ];
    writePage(
      `${category.id}/index.md`,
      frontmatter({
        title: category.label,
        description: `${category.label} in the gpu package.`,
        tableOfContents: false,
      }) + lines.join("\n"),
    );
  }

  for (const item of items) {
    const category = CATEGORIES.find((entry) => entry.id === item.group);
    const description = item.summary || `${item.kind} ${item.name} in the gpu package.`;
    const body = [
      "```odin",
      item.signature,
      "```",
      "",
      item.doc ? `${item.doc}\n` : "_No documentation comment._\n",
      "---",
      "",
      `Category: [${category.label}](../) · [API overview](../../)`,
      `Source: [${item.sourceFile}:${item.sourceLine}](${item.sourceURL})`,
      "",
    ];
    writePage(
      `${category.id}/${item.slug}.md`,
      frontmatter({
        title: item.name,
        description,
        sidebar: { hidden: true },
        tableOfContents: false,
      }) + body.join("\n"),
    );
  }

  console.log(`[docs] wrote ${items.length} Starlight pages to ${path.relative(ROOT, OUT_DIR)}`);
  console.log(`[docs] groups: ${JSON.stringify(counts)}`);
}

main();
