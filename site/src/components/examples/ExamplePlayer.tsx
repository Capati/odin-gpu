import {useEffect, useLayoutEffect, useRef, useState} from 'react';
import Link from '@docusaurus/Link';
import useBaseUrl from '@docusaurus/useBaseUrl';

import {
  detectBackendCapabilities,
  readBackendPreference,
  resolveBackend,
  writeBackendPreference,
  type Backend,
  type BackendCapabilities,
  type BackendChoice,
} from '../../lib/backend';
import type {ExampleEntry} from '../../lib/examples';
import styles from './ExamplePlayer.module.css';

const RUNTIME_SCRIPTS = ['odin.js', 'webgl.js', 'webgpu.js', 'utils.js'] as const;

const NO_WEBGPU_MESSAGE =
  'This demo needs WebGPU, which is not available in this browser. Open it in a recent desktop Chrome or Edge with hardware acceleration enabled.';
const NO_GRAPHICS_MESSAGE =
  'Neither WebGPU nor WebGL2 is available in this browser. Open the page in a recent browser with hardware acceleration enabled.';

type Status = 'loading' | 'ready' | 'error';

type OdinRuntime = {
  WasmMemoryInterface: new () => {
    setMemory: (memory: WebAssembly.Memory) => void;
    setIntSize: (size: number) => void;
  };
  WebGPUInterface: new (memory: unknown) => {getInterface: () => unknown};
  UtilsInterface: new (memory: unknown) => {getInterface: () => unknown};
  runWasm: (
    path: string,
    consoleElement: null,
    imports: Record<string, unknown>,
    memory: unknown,
    intSize: number,
  ) => Promise<void>;
};

declare global {
  interface Window {
    odin?: OdinRuntime;
  }
}

const scriptPromises = new Map<string, Promise<void>>();

function loadScript(src: string): Promise<void> {
  const cached = scriptPromises.get(src);
  if (cached) return cached;

  const promise = new Promise<void>((resolve, reject) => {
    const script = document.createElement('script');
    script.src = src;
    script.async = false;
    script.dataset.exampleRuntime = src;
    script.onload = () => resolve();
    script.onerror = () => {
      scriptPromises.delete(src);
      script.remove();
      reject(new Error(`Failed to load ${src}`));
    };
    document.head.appendChild(script);
  });
  scriptPromises.set(src, promise);
  return promise;
}

async function loadRuntime(baseUrl: string): Promise<void> {
  for (const name of RUNTIME_SCRIPTS) {
    await loadScript(`${baseUrl}shared/${name}`);
  }
}

/*
Examples open runtime files through their repository-relative "assets/..."
paths. The deployed site keeps one shared assets folder at the site root, so
rewrite those requests while a viewer is mounted.
*/
function installAssetRewrite(baseUrl: string): () => void {
  const rewrite = (target: string | URL): string | URL => {
    if (typeof target !== 'string') return target;
    if (target.startsWith('assets/')) return `${baseUrl}assets/${target.slice(7)}`;
    if (target.startsWith('./assets/')) return `${baseUrl}assets/${target.slice(9)}`;
    return target;
  };

  const originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (
    this: XMLHttpRequest,
    ...args: Parameters<XMLHttpRequest['open']>
  ) {
    const [method, url, ...rest] = args;
    return originalOpen.call(this, method, rewrite(url), ...rest);
  } as XMLHttpRequest['open'];

  const originalFetch = window.fetch;
  window.fetch = ((input: RequestInfo | URL, init?: RequestInit) =>
    originalFetch.call(window, rewrite(input as string | URL) as RequestInfo, init)) as typeof window.fetch;

  return () => {
    XMLHttpRequest.prototype.open = originalOpen;
    window.fetch = originalFetch;
  };
}

function webgpuStubInterface(): Record<string, () => number> {
  return new Proxy<Record<string, () => number>>({}, {get: () => () => 0});
}

function wasmFile(backend: Backend, name: string): string {
  const stem = name.replace(/[\\/]/g, '_');
  return `${backend === 'webgpu' ? 'webgpu' : 'webgl'}_${stem}.wasm`;
}

type FrameHookState = {
  active: boolean;
  firstFrame: boolean;
  pending: Set<number>;
  callbacks: Set<FrameRequestCallback>;
  onFirstFrame: () => void;
};

let frameGuardInstalled = false;
let nativeRequestAnimationFrame: typeof window.requestAnimationFrame | null = null;
let currentFrameHook: FrameHookState | null = null;
const blockedFrameCallbacks = new WeakSet<FrameRequestCallback>();

/*
Installs one persistent requestAnimationFrame guard for the whole page. A wasm
app calls requestAnimationFrame again after each async step; blocking its known
step callback stops the loop even if navigation happens while a step is still in
flight. Normal page callbacks continue through the native implementation.
*/
function ensureFrameGuard(): void {
  if (frameGuardInstalled) return;
  frameGuardInstalled = true;
  nativeRequestAnimationFrame = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = (callback: FrameRequestCallback) => {
    if (blockedFrameCallbacks.has(callback)) return 0;

    const hook = currentFrameHook;
    if (hook) {
      if (!hook.active) {
        blockedFrameCallbacks.add(callback);
        return 0;
      }
      hook.callbacks.add(callback);
      const id = nativeRequestAnimationFrame!.call(window, (time: number) => {
        hook.pending.delete(id);
        if (!hook.active) return;
        if (hook.firstFrame) {
          hook.firstFrame = false;
          hook.onFirstFrame();
        }
        callback(time);
      });
      hook.pending.add(id);
      return id;
    }

    return nativeRequestAnimationFrame!.call(window, callback);
  };
}

function installFrameHook(onFirstFrame: () => void): {
  stop: () => void;
  settle: () => void;
} {
  ensureFrameGuard();

  const state: FrameHookState = {
    active: true,
    firstFrame: true,
    pending: new Set<number>(),
    callbacks: new Set<FrameRequestCallback>(),
    onFirstFrame,
  };
  currentFrameHook = state;
  let settled = false;

  return {
    stop: () => {
      if (!state.active) return;
      state.active = false;
      for (const id of state.pending) window.cancelAnimationFrame(id);
      state.pending.clear();
      for (const callback of state.callbacks) blockedFrameCallbacks.add(callback);
      state.callbacks.clear();
      if (settled && currentFrameHook === state) currentFrameHook = null;
    },
    settle: () => {
      settled = true;
      if (!state.active && currentFrameHook === state) currentFrameHook = null;
    },
  };
}

async function bootDemo(
  wasmUrl: string,
  useWebGpu: boolean,
  onFirstFrame: () => void,
  registerStop: (stop: () => void) => void,
): Promise<void> {
  const odin = window.odin;
  if (!odin) {
    throw new Error('The Odin web runtime did not load');
  }

  const frameHook = installFrameHook(onFirstFrame);
  registerStop(frameHook.stop);

  const memory = new odin.WasmMemoryInterface();
  const wasmMemory = new WebAssembly.Memory({
    initial: 2000,
    maximum: 65536,
    shared: false,
  });
  memory.setMemory(wasmMemory);
  memory.setIntSize(4);

  const imports = {
    webgpu: useWebGpu
      ? new odin.WebGPUInterface(memory).getInterface()
      : webgpuStubInterface(),
    js_utils: new odin.UtilsInterface(memory).getInterface(),
  };

  try {
    await odin.runWasm(wasmUrl, null, imports, memory, 4);
    frameHook.settle();
  } catch (error) {
    frameHook.settle();
    frameHook.stop();
    throw error;
  }
}

function BackIcon() {
  return (
    <svg viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M12.5 8h-9m0 0L7 4.5M3.5 8 7 11.5"
        stroke="currentColor"
        strokeWidth="1.4"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

function SourceIcon() {
  return (
    <svg viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="m5.75 5-3 3 3 3m4.5-6 3 3-3 3M9 3.25 7 12.75"
        stroke="currentColor"
        strokeWidth="1.3"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

function replaceBackendQuery(choice: BackendChoice): void {
  const url = new URL(window.location.href);
  if (choice === 'auto') url.searchParams.delete('backend');
  else url.searchParams.set('backend', choice);
  window.location.replace(url.toString());
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export default function ExamplePlayer({example}: {example: ExampleEntry}) {
  const baseUrl = useBaseUrl('/');
  const stopLoopRef = useRef<(() => void) | null>(null);
  const [status, setStatus] = useState<Status>('loading');
  const [notice, setNotice] = useState<string | null>(null);
  const [caps, setCaps] = useState<BackendCapabilities | null>(null);
  const [choice, setChoice] = useState<BackendChoice>('auto');
  const [activeBackend, setActiveBackend] = useState<Backend | null>(null);

  // Layout-effect cleanup runs synchronously with the route commit, before the
  // browser can schedule another animation frame against the removed canvas.
  useLayoutEffect(
    () => () => {
      stopLoopRef.current?.();
      stopLoopRef.current = null;
    },
    [],
  );

  useEffect(() => {
    let disposed = false;
    const restoreAssetRewrite = installAssetRewrite(baseUrl);

    const timeout = window.setTimeout(() => {
      if (!disposed) setStatus('ready');
    }, 30000);
    const finish = () => {
      if (disposed) return;
      window.clearTimeout(timeout);
      setStatus('ready');
    };
    const fail = (message: string) => {
      if (disposed) return;
      window.clearTimeout(timeout);
      setNotice(message);
      setStatus('error');
    };

    const start = async () => {
      const capabilities = await detectBackendCapabilities();
      if (disposed) return;
      setCaps(capabilities);

      const param = new URLSearchParams(window.location.search).get('backend');
      const paramChoice: BackendChoice | null =
        param === 'webgpu' || param === 'webgl2' || param === 'auto' ? param : null;
      const requested = paramChoice ?? readBackendPreference();
      const resolved = resolveBackend(requested, capabilities, example.webgl);
      setChoice(resolved.effective);

      if (resolved.effective !== requested && paramChoice !== null) {
        const url = new URL(window.location.href);
        url.searchParams.delete('backend');
        window.history.replaceState(null, '', url);
      }

      if (resolved.backend === null) {
        fail(example.webgl ? NO_GRAPHICS_MESSAGE : NO_WEBGPU_MESSAGE);
        return;
      }

      const backend = resolved.backend;
      setActiveBackend(backend);
      const url = `${baseUrl}examples/${example.name}/${wasmFile(backend, example.name)}`;
      const canFallback =
        resolved.effective === 'auto' &&
        backend === 'webgpu' &&
        example.webgl &&
        capabilities.webgl2 &&
        example.wasm.webgl2;
      const fallback = () => {
        if (disposed || !canFallback) return false;
        replaceBackendQuery('webgl2');
        return true;
      };

      try {
        const response = await fetch(url, {method: 'HEAD'});
        if (disposed) return;
        if (!response.ok) {
          if (fallback()) return;
          const label = backend === 'webgpu' ? 'WebGPU' : 'WebGL2';
          fail(
            `The ${label} build for ${example.title} is not staged yet. Run ` +
              `python site/tools/build_web_all.py release only ${example.name} to build it.`,
          );
          return;
        }

        await loadRuntime(baseUrl);
        if (disposed) return;
        await bootDemo(url, backend === 'webgpu', finish, (stop) => {
          stopLoopRef.current = stop;
          if (disposed) stop();
        });
      } catch (error) {
        if (fallback()) return;
        fail(`Failed to start ${example.title}: ${errorText(error)}`);
      }
    };

    void start();

    return () => {
      disposed = true;
      window.clearTimeout(timeout);
      stopLoopRef.current?.();
      stopLoopRef.current = null;
      restoreAssetRewrite();
    };
  }, [baseUrl, example]);

  const selectBackend = (next: BackendChoice) => {
    writeBackendPreference(next);
    replaceBackendQuery(next);
  };

  // The wasm framework listens for pointer events on window and cancels touch
  // defaults, so keep toolbar gestures from reaching it and blocking the select.
  const stopCanvasInput = (event: React.SyntheticEvent) => {
    event.stopPropagation();
  };

  return (
    <div className={styles.viewer}>
      <header
        className={styles.toolbar}
        onPointerDown={stopCanvasInput}
        onPointerUp={stopCanvasInput}
        onPointerMove={stopCanvasInput}
        onPointerCancel={stopCanvasInput}
        onWheel={stopCanvasInput}
      >
        <div className={styles.left}>
          <Link
            to="/examples/"
            className={styles.iconButton}
            aria-label="Back to examples"
            title="Back to examples"
          >
            <BackIcon />
          </Link>
          <h1 className={styles.title}>{example.title}</h1>
          <span className={styles.category}>{example.category}</span>
        </div>

        <div className={styles.right}>
          {activeBackend && choice === 'auto' && (
            <span className={styles.activeBackend} title="Backend selected automatically">
              <span className={styles.dot} aria-hidden="true" />
              {activeBackend === 'webgpu' ? 'WebGPU' : 'WebGL2'}
            </span>
          )}
          <label className={styles.backendSelect} aria-label="Rendering backend">
            <span className={styles.backendLabel}>Backend</span>
            <select
              value={choice}
              disabled={!caps}
              onChange={(event) => selectBackend(event.target.value as BackendChoice)}
            >
              <option value="auto">Auto</option>
              <option value="webgpu" disabled={!caps?.webgpu}>
                WebGPU
              </option>
              <option value="webgl2" disabled={!example.webgl || !caps?.webgl2}>
                WebGL2
              </option>
            </select>
          </label>
          <a
            className={styles.iconButton}
            href={example.source}
            target="_blank"
            rel="noreferrer"
            aria-label={`View source for ${example.title} on GitHub`}
            title="View source on GitHub"
          >
            <SourceIcon />
          </a>
        </div>
      </header>

      <div className={styles.stage}>
        <canvas
          id="canvas"
          className={`${styles.canvas} ${status === 'error' ? styles.canvasHidden : ''}`}
        />

        {status === 'loading' && !notice && (
          <div className={styles.loading} aria-live="polite">
            <span className={styles.spinner} aria-hidden="true" />
            <span>Loading {example.title}…</span>
          </div>
        )}

        {notice && (
          <div className={styles.noticeWrap} role="alert">
            <div className={styles.notice}>
              <span className={styles.noticeMark} aria-hidden="true">
                !
              </span>
              <div>
                <p className={styles.noticeTitle}>Demo unavailable</p>
                <p className={styles.noticeText}>{notice}</p>
                <Link className={styles.noticeLink} to="/examples/">
                  ← Back to examples
                </Link>
              </div>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
