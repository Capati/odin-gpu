export const REPO_URL = "https://github.com/Capati/odin-gpu";
export const WGSL_CLI_URL = `${REPO_URL}/tree/main/gpu/shader/cmd/wgslc`;
export const ODIN_URL = "https://odin-lang.org/";
export const ASTRO_URL = "https://astro.build/";

export const SITE_NAME = "odin-gpu";
export const SITE_TAGLINE = "A modern graphics API for Odin";
export const SITE_DESCRIPTION =
  "A modern graphics API for Odin. One WebGPU-shaped API over Vulkan, DirectX 11, WebGPU and WebGL2/GLES, with a built-in WGSL compiler.";
export const SITE_ORIGIN = "https://capati.github.io";

const BASE_URL = import.meta.env.BASE_URL || "/";
const NORMALIZED_BASE = BASE_URL.endsWith("/") ? BASE_URL : `${BASE_URL}/`;

/** Resolve a site-root-relative path, honoring Astro's configured base path. */
export function sitePath(path = ""): string {
  return `${NORMALIZED_BASE}${path.replace(/^\/+/, "")}`;
}

export function canonicalURL(path = ""): string {
  return new URL(sitePath(path), SITE_ORIGIN).toString();
}

export interface Feature {
  tag: string;
  title: string;
  description: string;
}

export const FEATURES: Feature[] = [
  {
    tag: "API",
    title: "WebGPU-shaped API",
    description:
      "Instances, adapters, devices, pipelines, bind groups and command encoders modeled one-to-one after the WebGPU spec.",
  },
  {
    tag: "SHADERS",
    title: "Built-in WGSL compiler",
    description:
      "Write shaders in WGSL and let the built-in compiler handle the rest, generating the backend shader along with reflection metadata. No external shader tools or precompiled artifacts needed.",
  },
  {
    tag: "BACKENDS",
    title: "One API, many backends",
    description:
      "Vulkan, DirectX 11, WebGPU and WebGL2/GLES sit behind the same gpu package on desktop and in the browser.",
  },
  {
    tag: "TARGETS",
    title: "Native and WebAssembly",
    description:
      "Build desktop executables with Odin or WebAssembly demos for the browser from the same codebase.",
  },
  {
    tag: "PIPELINES",
    title: "Pipelines, bundles and queries",
    description:
      "Compute pipelines, render bundles, timestamp and occlusion queries, storage textures and external textures.",
  },
  {
    tag: "ADVANCED",
    title: "Modern GPU features",
    description:
      "Ray tracing, mesh shaders, bindless resources and multiview, with explicit rejection where a backend cannot support them.",
  },
];

export type BackendStatus = "implemented" | "progress" | "planned" | "parked";

export interface BackendInfo {
  name: string;
  status: BackendStatus;
  label: string;
  note: string;
}

export const BACKENDS: BackendInfo[] = [
  {
    name: "Vulkan",
    status: "progress",
    label: "In Progress",
    note: "Primary native backend; WGSL to SPIR-V and advanced Vulkan features.",
  },
  {
    name: "DirectX 11",
    status: "progress",
    label: "In Progress",
    note: "Windows downlevel fallback; runtime WGSL to HLSL through D3DCompile. Spec coverage not yet audited.",
  },
  {
    name: "WebGPU",
    status: "progress",
    label: "In Progress",
    note: "Browser WebGPU backend through WebAssembly, consuming WGSL directly.",
  },
  {
    name: "WebGL2 / GLES",
    status: "progress",
    label: "In Progress",
    note: "WebGL2 / GLSL ES 3.00 downlevel subset; no compute, storage, indirect or 1D textures. Spec coverage not yet audited.",
  },
  {
    name: "DirectX 12",
    status: "planned",
    label: "Planned",
    note: "Windows backend, not started yet.",
  },
  {
    name: "Metal",
    status: "planned",
    label: "Planned",
    note: "Apple platforms, possibly through MoltenVK first.",
  },
  {
    name: "OpenGL",
    status: "parked",
    label: "Parked",
    note: "Legacy desktop fallback, paused until Vulkan stabilizes.",
  },
];

export const FEATURED_EXAMPLES = [
  "rotating_cube",
  "game_of_life",
  "gltf_viewer",
  "microui",
];
