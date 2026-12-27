export type Backend = "webgpu" | "webgl2";
export type BackendChoice = "auto" | Backend;

export interface BackendCapabilities {
  webgpu: boolean;
  webgl2: boolean;
}

const STORAGE_KEY = "odin-gpu:backend";

export function readBackendPreference(): BackendChoice {
  try {
    const value = window.localStorage.getItem(STORAGE_KEY);
    return value === "webgpu" || value === "webgl2" ? value : "auto";
  } catch {
    return "auto";
  }
}

export function writeBackendPreference(choice: BackendChoice): void {
  try {
    if (choice === "auto") window.localStorage.removeItem(STORAGE_KEY);
    else window.localStorage.setItem(STORAGE_KEY, choice);
  } catch {
    // Storage can be blocked (private mode, embedded frames); keep auto.
  }
}

export function resolveBackend(
  choice: BackendChoice,
  caps: BackendCapabilities,
  supportsWebgl: boolean,
): { effective: BackendChoice; backend: Backend | null } {
  const canWebGl2 = supportsWebgl && caps.webgl2;
  const effective: BackendChoice =
    (choice === "webgpu" && !caps.webgpu) || (choice === "webgl2" && !canWebGl2)
      ? "auto"
      : choice;

  let backend: Backend | null = null;
  if (effective === "webgpu") backend = "webgpu";
  else if (effective === "webgl2") backend = "webgl2";
  else if (caps.webgpu) backend = "webgpu";
  else if (canWebGl2) backend = "webgl2";

  return { effective, backend };
}
