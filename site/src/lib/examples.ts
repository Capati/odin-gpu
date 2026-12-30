import manifest from '../../data/examples.json';

export const EXAMPLE_CATEGORIES = [
  'Basics',
  'Rendering',
  'Compute',
  'Advanced',
  'RT',
  'UI',
  'Assets',
] as const;

export type ExampleCategory = (typeof EXAMPLE_CATEGORIES)[number];

export interface ExampleEntry {
  name: string;
  title: string;
  excerpt: string;
  screenshot: string | null;
  source: string;
  category: ExampleCategory;
  /** Browser-buildable; false for native-only examples. */
  web: boolean;
  /** Has a WebGL2 build target in addition to WebGPU. */
  webgl: boolean;
  /** Which browser builds are currently staged in site/static/examples. */
  wasm: {
    webgpu: boolean;
    webgl2: boolean;
  };
}

export const examples = manifest as ExampleEntry[];

export function examplePath(name: string): string {
  return `/examples/${name}/`;
}

export function exampleStaged(example: ExampleEntry): boolean {
  return example.web && (example.wasm.webgpu || (example.webgl && example.wasm.webgl2));
}
