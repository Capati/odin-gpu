import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { getExampleCategory, type ExampleCategory } from "./categories";

export interface ExampleEntry {
  name: string;
  title: string;
  excerpt: string;
  screenshot: string | null;
  source: string;
  /** False for native-only examples (e.g. imgui): card shown, no live demo. */
  web: boolean;
  /** True when a WebGL2 build is available; false means WebGPU-only on the web. */
  webgl: boolean;
  category: ExampleCategory;
}

function resolveExamplesFile(): string {
  const cwd = process.cwd();
  const candidates = [
    path.join(cwd, "data", "examples.json"),
    path.join(cwd, "site", "data", "examples.json"),
    path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "data", "examples.json"),
  ];
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(
    `example manifest not found; run node site/tools/prep_examples.mjs first (looked in: ${candidates.join(", ")})`,
  );
}

/** Read the staged manifest (written by tools/prep_examples.mjs). Build-time only. */
export function getExamples(): ExampleEntry[] {
  const raw = JSON.parse(readFileSync(resolveExamplesFile(), "utf8")) as Omit<
    ExampleEntry,
    "category"
  >[];
  return raw.map((example) => ({
    ...example,
    category: getExampleCategory(example.name),
  }));
}
