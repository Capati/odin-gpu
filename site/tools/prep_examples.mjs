#!/usr/bin/env node
// Stage the example showcase assets and write the gallery manifest.
//
// Reads the runnable examples under examples/*/, then writes:
//
//   site/data/examples.json             manifest consumed by the React gallery
//   site/static/examples/<name>/        screenshots + staged wasm files
//   site/static/shared/                 browser runtime from gpu/wasm/
//   site/static/assets/                 shared model/texture assets
//
// An example is native-only when it cannot compile for js_wasm32 (its sources
// carry #+build !js). A browser example also gets a WebGL2 build when
// odin-gpu.sublime-project declares a WebGL variant for it. The wasm builds
// themselves are produced separately by build_web_all.py.
//
// Usage:
//   node site/tools/prep_examples.mjs [--list | --list-webgl]
//                                     [--assets copy | link | skip]

import {
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";
import {fileURLToPath} from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const SITE_DIR = path.join(ROOT, "site");
const STATIC_DIR = path.join(SITE_DIR, "static");
const DATA_FILE = path.join(SITE_DIR, "data", "examples.json");
const EXAMPLES_DIR = path.join(ROOT, "examples");
const WASM_DIR = path.join(ROOT, "gpu", "wasm");
const ASSETS_SRC = path.join(EXAMPLES_DIR, "build", "assets");
const SUBLIME_PROJECT = path.join(ROOT, "odin-gpu.sublime-project");

const REPO_URL = "https://github.com/Capati/odin-gpu";
const SHARED_FILES = ["odin.js", "webgl.js", "webgpu.js", "utils.js"];
const IMAGE_EXT = /\.(png|jpe?g|gif|svg|webp)$/i;

// Gallery order follows examples/README.md. "info" is console-only and
// "threaded_upload" is intentionally left out of the browser showcase.
const ORDER = [
  "minimal", "clear_screen", "triangle", "square", "blend",
  "vertex_buffer", "immediates", "coordinate_system", "cube", "rotating_cube",
  "two_cubes", "instanced_cube", "textured_cube", "fractal_cube", "cubemap",
  "cubemap_array", "texture_3d", "points", "prng", "out_of_bounds_viewport",
  "stencil_triangles", "pristine_grid", "msaa", "msaa_alpha_to_coverage",
  "shadow_mapping", "hdr_bloom", "specialization_constants", "vertex_attributes",
  "texture_mapping", "texture_array", "texture_binding_arrays",
  "mipmap_generation", "spherical_env_mapping", "screenshot", "pbr_basic",
  "gears", "text_overlay", "offscreen", "radial_blur", "particle_system",
  "deferred", "parallax_mapping", "compute_image_processing",
  "compute_nbody", "compute_cloth", "indirect_draw", "distance_field_fonts",
  "compute_shader", "game_of_life",
  "timestamp_query", "occlusion_query", "render_bundles", "mesh_shader",
  "ray_traced_triangle", "microui", "imgui", "gltf_cube", "obj_model",
  "gltf_viewer",
];

const CATEGORY_BY_NAME = {
  minimal: "Basics",
  clear_screen: "Basics",
  triangle: "Basics",
  square: "Basics",
  blend: "Basics",
  vertex_buffer: "Basics",
  immediates: "Basics",
  coordinate_system: "Basics",

  cube: "Rendering",
  rotating_cube: "Rendering",
  two_cubes: "Rendering",
  instanced_cube: "Rendering",
  textured_cube: "Rendering",
  fractal_cube: "Rendering",
  cubemap: "Rendering",
  cubemap_array: "Rendering",
  texture_3d: "Rendering",
  points: "Rendering",
  out_of_bounds_viewport: "Rendering",
  stencil_triangles: "Rendering",
  pristine_grid: "Rendering",
  msaa: "Rendering",
  msaa_alpha_to_coverage: "Rendering",
  shadow_mapping: "Rendering",
  hdr_bloom: "Rendering",
  specialization_constants: "Rendering",
  vertex_attributes: "Rendering",
  texture_mapping: "Rendering",
  texture_array: "Rendering",
  texture_binding_arrays: "Rendering",
  mipmap_generation: "Rendering",
  spherical_env_mapping: "Rendering",
  screenshot: "Rendering",
  pbr_basic: "Rendering",
  gears: "Rendering",
  text_overlay: "Rendering",
  offscreen: "Rendering",
  radial_blur: "Rendering",
  particle_system: "Rendering",
  deferred: "Rendering",
  parallax_mapping: "Rendering",

  compute_image_processing: "Compute",
  compute_nbody: "Compute",
  compute_cloth: "Compute",
  indirect_draw: "Rendering",
  distance_field_fonts: "Rendering",
  compute_shader: "Compute",
  game_of_life: "Compute",
  prng: "Compute",

  timestamp_query: "Advanced",
  occlusion_query: "Advanced",
  render_bundles: "Advanced",

  mesh_shader: "RT",
  ray_traced_triangle: "RT",

  microui: "UI",
  imgui: "UI",

  gltf_cube: "Assets",
  obj_model: "Assets",
  gltf_viewer: "Assets",
};

function stripMarkdown(text) {
  return text
    .replace(/!\[([^\]]*)\]\([^)]+\)/g, "$1")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/^#{1,3}\s+/gm, "")
    .replace(/^[-*]\s+/gm, "")
    .replace(/\s+/g, " ")
    .trim();
}

function parseReadme(dir) {
  const markdown = readFileSync(path.join(dir, "README.md"), "utf8");
  const lines = markdown.split("\n");
  let title = path.basename(dir);
  let bodyStart = 0;
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].startsWith("# ")) {
      title = lines[i].slice(2).trim();
      bodyStart = i + 1;
      break;
    }
  }
  let excerpt = "";
  for (const chunk of lines.slice(bodyStart).join("\n").split(/\n\s*\n/)) {
    const text = chunk.trim();
    if (
      !text ||
      text.startsWith("```") ||
      text.startsWith("#") ||
      text.startsWith("-") ||
      text.startsWith("![") ||
      text.startsWith("http") ||
      text.startsWith("Ref:") ||
      text.startsWith("TODO")
    ) {
      continue;
    }
    excerpt = stripMarkdown(text);
    break;
  }
  if (excerpt.length > 240) {
    const cut = excerpt.slice(0, 237);
    excerpt = `${cut.includes(" ") ? cut.slice(0, cut.lastIndexOf(" ")) : cut}...`;
  }
  return {title, excerpt};
}

function discover() {
  const found = [];
  for (const name of ORDER) {
    const dir = path.join(EXAMPLES_DIR, name);
    if (!existsSync(path.join(dir, "README.md"))) {
      console.warn(`warn: examples/${name} missing or has no README.md, skipped`);
      continue;
    }
    found.push({name, dir});
  }
  return found;
}

function isNativeOnly(dir, name) {
  const main = path.join(dir, `${name}.odin`);
  const files = existsSync(main)
    ? [main]
    : readdirSync(dir)
        .filter((file) => file.endsWith(".odin"))
        .map((file) => path.join(dir, file));
  if (files.length === 0) return false;
  return files.every((file) => {
    const head = readFileSync(file, "utf8").split("\n").slice(0, 10).join("\n");
    return /#\+build[^\n]*!js/.test(head);
  });
}

function readWebglTargets() {
  const targets = new Set();
  let project;
  try {
    project = JSON.parse(readFileSync(SUBLIME_PROJECT, "utf8"));
  } catch (error) {
    console.warn(`warn: could not read WebGL targets: ${error.message}`);
    return targets;
  }
  for (const system of project.build_systems ?? []) {
    for (const variant of system.variants ?? []) {
      const command = variant.cmd;
      if (!Array.isArray(command) || !command.includes("web")) continue;
      const buildIndex = command.indexOf("build.py");
      const target = command[buildIndex + 1];
      if (typeof target !== "string") continue;
      if (command.some((arg) => typeof arg === "string" && arg.includes("GPU_DEFAULT_BACKEND=GL"))) {
        targets.add(target);
      }
    }
  }
  return targets;
}

function copyShared() {
  const shared = path.join(STATIC_DIR, "shared");
  mkdirSync(shared, {recursive: true});
  for (const name of SHARED_FILES) {
    const source = path.join(WASM_DIR, name);
    if (!existsSync(source)) {
      console.warn(`warn: gpu/wasm/${name} missing, not copied`);
      continue;
    }
    cpSync(source, path.join(shared, name));
  }
}

function copyAssets(mode) {
  if (mode === "skip") return;
  if (!existsSync(ASSETS_SRC)) {
    console.warn("warn: examples/build/assets missing (submodule not checked out), assets skipped");
    return;
  }
  const destination = path.join(STATIC_DIR, "assets");
  rmSync(destination, {recursive: true, force: true});
  if (mode === "link") {
    try {
      symlinkSync(ASSETS_SRC, destination, "dir");
      console.log(`linked assets -> ${ASSETS_SRC}`);
      return;
    } catch (error) {
      console.warn(`warn: symlink failed (${error.message}), copying instead`);
    }
  }
  cpSync(ASSETS_SRC, destination, {
    recursive: true,
    filter: (source) => !source.endsWith(".git"),
  });
}

function main(argv) {
  const args = argv.slice(2);
  let assetsMode = "copy";
  const assetsIndex = args.indexOf("--assets");
  if (assetsIndex !== -1 && args[assetsIndex + 1]) assetsMode = args[assetsIndex + 1];
  if (!["copy", "link", "skip"].includes(assetsMode)) {
    console.error(`unknown --assets mode: ${assetsMode}`);
    process.exitCode = 1;
    return;
  }

  const discovered = discover();
  const webglTargets = readWebglTargets();

  if (args.includes("--list")) {
    for (const {name, dir} of discovered) {
      if (!isNativeOnly(dir, name)) console.log(name);
    }
    return;
  }
  if (args.includes("--list-webgl")) {
    for (const {name, dir} of discovered) {
      if (!isNativeOnly(dir, name) && webglTargets.has(name)) console.log(name);
    }
    return;
  }

  copyShared();
  copyAssets(assetsMode);

  const entries = [];
  let missing = 0;
  for (const {name, dir} of discovered) {
    const {title, excerpt} = parseReadme(dir);
    const web = !isNativeOnly(dir, name);
    const webgl = web && webglTargets.has(name);
    const destination = path.join(STATIC_DIR, "examples", name);
    mkdirSync(destination, {recursive: true});

    let screenshot = null;
    const images = readdirSync(dir).filter((file) => IMAGE_EXT.test(file)).sort();
    for (const image of images) {
      cpSync(path.join(dir, image), path.join(destination, image));
      if (screenshot === null && image === `${name}.png`) screenshot = image;
    }
    if (screenshot === null && images.length > 0) screenshot = images[0];

    const wasm = {
      webgpu: existsSync(path.join(destination, `webgpu_${name}.wasm`)),
      webgl2: webgl && existsSync(path.join(destination, `webgl_${name}.wasm`)),
    };
    if (web && !wasm.webgpu) missing += 1;

    entries.push({
      name,
      title,
      excerpt,
      screenshot,
      source: `${REPO_URL}/tree/main/examples/${name}`,
      category: CATEGORY_BY_NAME[name] ?? "Rendering",
      web,
      webgl,
      wasm,
    });
  }

  mkdirSync(path.dirname(DATA_FILE), {recursive: true});
  writeFileSync(DATA_FILE, `${JSON.stringify(entries, null, 2)}\n`);

  const live = entries.filter((entry) => entry.web).length;
  const webglCount = entries.filter((entry) => entry.webgl).length;
  const native = entries.filter((entry) => !entry.web).map((entry) => entry.name);
  console.log(
    `staged ${entries.length} examples (${live} browser, ${webglCount} WebGL2)` +
      (native.length ? `; native only: ${native.join(", ")}` : ""),
  );
  if (missing > 0) {
    console.log(
      `note: ${missing} WebGPU wasm file(s) not staged yet; run site/tools/build_web_all.py`,
    );
  }
}

main(process.argv);
