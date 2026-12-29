"use client";

import { useEffect, useRef, useState } from "react";
import {
  readBackendPreference,
  resolveBackend,
  writeBackendPreference,
  type Backend,
  type BackendCapabilities,
  type BackendChoice,
} from "../lib/backend";

const NO_WEBGPU_MSG =
  "This example requires WebGPU, which is not available in this browser. Open it in Chrome or Edge (desktop) with hardware acceleration enabled.";
const NO_GRAPHICS_MSG =
  "Neither WebGPU nor WebGL2 is available in this browser. Open this page in a recent browser with hardware acceleration enabled.";

type NavigatorWithGpu = Navigator & {
  gpu?: { requestAdapter: () => Promise<unknown> };
};

function hasJspi(): boolean {
  const wasm = WebAssembly as unknown as {
    promising?: unknown;
    Suspending?: unknown;
  };
  return typeof wasm.promising === "function" && typeof wasm.Suspending === "function";
}

async function canUseWebGpu(): Promise<boolean> {
  const nav = navigator as NavigatorWithGpu;
  if (!nav.gpu || !hasJspi()) return false;
  try {
    return (await nav.gpu.requestAdapter()) != null;
  } catch {
    return false;
  }
}

function canUseWebGl2(): boolean {
  try {
    const probe = document.createElement("canvas");
    const gl = probe.getContext("webgl2");
    if (!gl) return false;
    gl.getExtension("WEBGL_lose_context")?.loseContext();
    return true;
  } catch {
    return false;
  }
}

// The WebGPU JavaScript interface wraps its suspending imports in
// `WebAssembly.Suspending`, which browsers without JSPI lack. The WebGL2
// build never calls the WebGPU imports, so callable stubs satisfy
// instantiation without touching that API.
function webgpuStubInterface(): Record<string, () => number> {
  return new Proxy<Record<string, () => number>>({}, { get: () => () => 0 });
}

function wasmFilename(backend: Backend, name: string): string {
  const stem = name.replace(/[\\/]/g, "_");
  const prefix = backend === "webgpu" ? "webgpu" : "webgl";
  return `${prefix}_${stem}.wasm`;
}

async function boot(wasmPath: string, useWebGpu: boolean, onFirstFrame: () => void) {
  const odin = window.odin;
  if (!odin) {
    throw new Error("odin runtime failed to load");
  }
  const stats = new Stats();
  stats.showPanel(0); // 0: fps, 1: ms, 2: mb
  document.body.appendChild(stats.dom);

  const originalRAF = window.requestAnimationFrame;
  let firstFrame = true;
  window.requestAnimationFrame = function (callback: FrameRequestCallback) {
    return originalRAF.call(window, function (time: number) {
      if (firstFrame) {
        firstFrame = false;
        onFirstFrame();
      }
      stats.begin();
      callback(time);
      stats.end();
    });
  };

  const mem = new WebAssembly.Memory({ initial: 2000, maximum: 65536, shared: false });
  const memInterface = new odin.WasmMemoryInterface();
  memInterface.setMemory(mem);
  const utilsInterface = new odin.UtilsInterface(memInterface);
  memInterface.setIntSize(4);
  const imports: { webgpu: unknown; js_utils: unknown } = {
    webgpu: useWebGpu
      ? new odin.WebGPUInterface(memInterface).getInterface()
      : webgpuStubInterface(),
    js_utils: utilsInterface.getInterface(),
  };
  try {
    await odin.runWasm(wasmPath, null, imports, memInterface, 4);
  } catch (e) {
    window.requestAnimationFrame = originalRAF;
    throw e;
  }
}

interface Props {
  name: string;
  /** True when the example has a WebGL2 fallback build. */
  webgl?: boolean;
}

export default function ExampleBoot({ name, webgl = false }: Props) {
  const [notice, setNotice] = useState<string | null>(null);
  const [noCanvas, setNoCanvas] = useState(false);
  const [loading, setLoading] = useState(true);
  const [choice, setChoice] = useState<BackendChoice>("auto");
  const [caps, setCaps] = useState<BackendCapabilities | null>(null);
  const [activeBackend, setActiveBackend] = useState<Backend | null>(null);
  const booted = useRef(false);

  useEffect(() => {
    // Site hosts one shared assets/ folder at the site root, while examples
    // fetch relative "assets/..." paths. Rewrite those to the shared location.
    // The "./assets/..." form is tolerated too (model-file derived paths).
    // Harmless otherwise.
    const rewriteAssetPath = (target: string | URL): string | URL => {
      if (typeof target !== "string") return target;
      if (target.indexOf("assets/") === 0) {
        return `../../assets/${target.slice(7)}`;
      }
      if (target.indexOf("./assets/") === 0) {
        return `../../assets/${target.slice(9)}`;
      }
      return target;
    };
    const origOpen = XMLHttpRequest.prototype.open as unknown as (
      this: XMLHttpRequest,
      ...args: unknown[]
    ) => void;
    XMLHttpRequest.prototype.open = function (
      this: XMLHttpRequest,
      method: string,
      url: string | URL,
      ...rest: unknown[]
    ) {
      origOpen.apply(this, [method, rewriteAssetPath(url), ...rest]);
    };
    // The wasm file loader uses fetch when JSPI is available; rewrite the
    // same example-relative asset paths there too.
    const origFetch = window.fetch.bind(window);
    window.fetch = ((input: RequestInfo | URL, init?: RequestInit) => {
      if (typeof input === "string") {
        return origFetch(rewriteAssetPath(input), init);
      }
      return origFetch(input, init);
    }) as typeof window.fetch;
    if (booted.current) return;
    booted.current = true;
    // Fallback so the spinner can never stick forever (e.g. RAF throttled
    // in a background tab, where the first frame fires only on focus).
    const fallbackTimer = window.setTimeout(() => setLoading(false), 30000);
    const finish = () => {
      window.clearTimeout(fallbackTimer);
      setLoading(false);
    };
    const fail = (msg: string) => {
      window.clearTimeout(fallbackTimer);
      setNoCanvas(true);
      setActiveBackend(null);
      setNotice(msg);
      setLoading(false);
    };
    const exists = (url: string) =>
      fetch(url, { method: "HEAD" }).then(
        (res) => res.ok,
        () => true,
      );
    const startVariant = async (
      wasmPath: string,
      useWebGpu: boolean,
      allowWebglFallback: boolean,
    ) => {
      if (!(await exists(wasmPath))) {
        fail(
          `Missing ${wasmPath} for this example. Build it first with site/tools/build_web_all.py, or wait for the Pages CI deploy.`,
        );
        return;
      }
      try {
        await boot(wasmPath, useWebGpu, finish);
      } catch (e) {
        // Some examples use WebGPU capabilities newer than the browser. In
        // auto mode prefer the working WebGL2 build over a broken canvas.
        if (useWebGpu && allowWebglFallback) {
          const fallbackPath = wasmFilename("webgl2", name);
          if (await exists(fallbackPath)) {
            const url = new URL(window.location.href);
            url.searchParams.set("backend", "webgl2");
            window.location.replace(url.toString());
            return;
          }
        }
        fail(`Failed to start: ${e instanceof Error ? e.message : String(e)}`);
      }
    };
    const start = async () => {
      const param = new URLSearchParams(window.location.search).get("backend");
      const paramChoice: BackendChoice | null =
        param === "webgpu" || param === "webgl2" || param === "auto" ? param : null;

      const webgl2Ok = canUseWebGl2();
      const webgpuOk = await canUseWebGpu();
      const caps: BackendCapabilities = { webgpu: webgpuOk, webgl2: webgl2Ok };
      setCaps(caps);

      const requested = paramChoice ?? readBackendPreference();
      const { effective, backend } = resolveBackend(requested, caps, webgl);
      setChoice(effective);
      if (effective !== requested && paramChoice !== null) {
        const url = new URL(window.location.href);
        url.searchParams.delete("backend");
        window.history.replaceState(null, "", url);
      }

      if (backend === null) {
        if (!webgl && !webgpuOk) fail(NO_WEBGPU_MSG);
        else fail(NO_GRAPHICS_MSG);
        return;
      }

      setActiveBackend(backend);
      const autoFallback = effective === "auto" && webgl && caps.webgl2;
      await startVariant(
        wasmFilename(backend, name),
        backend === "webgpu",
        autoFallback,
      );
    };
    void start();
    return () => window.clearTimeout(fallbackTimer);
  }, [name, webgl]);

  const selectBackend = (next: BackendChoice) => {
    setChoice(next);
    writeBackendPreference(next);
    const url = new URL(window.location.href);
    if (next === "auto") url.searchParams.delete("backend");
    else url.searchParams.set("backend", next);
    window.location.replace(url.toString());
  };

  return (
    <>
      {loading && (
        <div
          id="loader"
          className="fixed inset-0 z-10 flex flex-col items-center justify-center gap-3 bg-page/80"
        >
          <span
            aria-hidden="true"
            className="block h-10 w-10 animate-spin rounded-full border-2 border-line border-t-link"
          />
          <span className="text-sm text-dim">Loading demo…</span>
        </div>
      )}
      {notice && (
        <div
          id="notice"
          className="fixed inset-x-0 top-0 z-20 border-b border-line bg-warnbg px-3 py-2 text-[0.8125rem] text-warn"
        >
          {notice}
        </div>
      )}
      {caps && !noCanvas && (
        <div className="fixed bottom-2 left-2 z-20 flex items-center gap-2 rounded-lg border border-line bg-page/85 px-2.5 py-1.5 text-[0.75rem] text-dim backdrop-blur-sm">
          <label htmlFor="backend-select" className="font-medium">
            Backend
          </label>
          <select
            id="backend-select"
            value={choice}
            onChange={(e) => selectBackend(e.target.value as BackendChoice)}
            className="cursor-pointer rounded-md border border-line bg-panel px-2 py-1 text-[0.75rem] text-ink focus:border-link focus:outline-none"
          >
            <option value="auto">Auto (WebGPU, else WebGL2)</option>
            <option value="webgpu" disabled={!caps.webgpu}>
              WebGPU
            </option>
            <option value="webgl2" disabled={!webgl || !caps.webgl2}>
              WebGL2
            </option>
          </select>
          {choice === "auto" && activeBackend && (
            <span className="rounded-full bg-chip px-2 py-0.5 text-[0.6875rem] font-medium">
              {activeBackend === "webgpu" ? "WebGPU" : "WebGL2 fallback"}
            </span>
          )}
        </div>
      )}
      <div id="wrap" className={noCanvas ? "nocanvas" : "h-full"}>
        <canvas id="canvas" className="block h-full w-full touch-none select-none" />
      </div>
    </>
  );
}
