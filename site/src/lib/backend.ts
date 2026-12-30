export type Backend = 'webgpu' | 'webgl2';
export type BackendChoice = 'auto' | Backend;

export interface BackendCapabilities {
  webgpu: boolean;
  webgl2: boolean;
}

const STORAGE_KEY = 'odin-gpu:backend';

type NavigatorWithGpu = Navigator & {
  gpu?: {requestAdapter: () => Promise<unknown>};
};

function hasJspi(): boolean {
  const wasm = WebAssembly as typeof WebAssembly & {
    promising?: unknown;
    Suspending?: unknown;
  };
  return typeof wasm.promising === 'function' && typeof wasm.Suspending === 'function';
}

async function hasWebGpu(): Promise<boolean> {
  const nav = navigator as NavigatorWithGpu;
  if (!nav.gpu || !hasJspi()) return false;
  try {
    return (await nav.gpu.requestAdapter()) != null;
  } catch {
    return false;
  }
}

function hasWebGl2(): boolean {
  try {
    const probe = document.createElement('canvas');
    const gl = probe.getContext('webgl2');
    if (!gl) return false;
    gl.getExtension('WEBGL_lose_context')?.loseContext();
    return true;
  } catch {
    return false;
  }
}

export async function detectBackendCapabilities(): Promise<BackendCapabilities> {
  return {
    webgpu: await hasWebGpu(),
    webgl2: hasWebGl2(),
  };
}

export function readBackendPreference(): BackendChoice {
  try {
    const value = window.localStorage.getItem(STORAGE_KEY);
    return value === 'webgpu' || value === 'webgl2' ? value : 'auto';
  } catch {
    return 'auto';
  }
}

export function writeBackendPreference(choice: BackendChoice): void {
  try {
    if (choice === 'auto') window.localStorage.removeItem(STORAGE_KEY);
    else window.localStorage.setItem(STORAGE_KEY, choice);
  } catch {
    // Storage can be unavailable in private windows or embedded frames.
  }
}

export function resolveBackend(
  choice: BackendChoice,
  capabilities: BackendCapabilities,
  supportsWebgl: boolean,
): {effective: BackendChoice; backend: Backend | null} {
  const canWebGl2 = supportsWebgl && capabilities.webgl2;
  const effective: BackendChoice =
    (choice === 'webgpu' && !capabilities.webgpu) || (choice === 'webgl2' && !canWebGl2)
      ? 'auto'
      : choice;

  let backend: Backend | null = null;
  if (effective === 'webgpu') backend = 'webgpu';
  else if (effective === 'webgl2') backend = 'webgl2';
  else if (capabilities.webgpu) backend = 'webgpu';
  else if (canWebGl2) backend = 'webgl2';

  return {effective, backend};
}
