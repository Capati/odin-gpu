"use client";

import { useEffect, useRef, useState } from "react";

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

function wasmFilename(backend: "webgpu" | "webgl", name: string): string {
  const stem = name.replace(/[\\/]/g, "_");
  return `${backend}_${stem}.wasm`;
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
  const [fallback, setFallback] = useState(false);
  const booted = useRef(false);

  useEffect(() => {
    // Site hosts one shared assets/ folder at the site root, while examples
    // fetch relative "assets/..." paths. Rewrite those to the shared location.
    // The "./assets/..." form is tolerated too (model-file derived paths).
    // Harmless otherwise.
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
      let target: string | URL = url;
      if (typeof target === "string") {
        if (target.indexOf("assets/") === 0) {
          target = `../../assets/${target.slice(7)}`;
        } else if (target.indexOf("./assets/") === 0) {
          target = `../../assets/${target.slice(9)}`;
        }
      }
      origOpen.apply(this, [method, target, ...rest]);
    };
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
      setFallback(false);
      setNotice(msg);
      setLoading(false);
    };
    const exists = (url: string) =>
      fetch(url, { method: "HEAD" }).then(
        (res) => res.ok,
        () => true,
      );
    const startVariant = async (wasmPath: string, useWebGpu: boolean) => {
      if (!(await exists(wasmPath))) {
        fail(
          `Missing ${wasmPath} for this example. Build it first with site/tools/build_web_all.py, or wait for the Pages CI deploy.`,
        );
        return;
      }
      try {
        await boot(wasmPath, useWebGpu, finish);
      } catch (e) {
        fail(`Failed to start: ${e instanceof Error ? e.message : String(e)}`);
      }
    };
    const start = async () => {
      if (await canUseWebGpu()) {
        await startVariant(wasmFilename("webgpu", name), true);
        return;
      }
      if (!webgl) {
        fail(NO_WEBGPU_MSG);
        return;
      }
      if (!canUseWebGl2()) {
        fail(NO_GRAPHICS_MSG);
        return;
      }
      setFallback(true);
      await startVariant(wasmFilename("webgl", name), false);
    };
    void start();
    return () => window.clearTimeout(fallbackTimer);
  }, [name, webgl]);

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
      {fallback && (
        <div className="pointer-events-none fixed bottom-2 left-2 z-20 rounded-full border border-line bg-page/80 px-2.5 py-1 text-[0.6875rem] font-medium text-dim backdrop-blur-sm">
          WebGL2 fallback
        </div>
      )}
      <div id="wrap" className={noCanvas ? "nocanvas" : "h-full"}>
        <canvas id="canvas" className="block h-full w-full" />
      </div>
    </>
  );
}
