"use client";

import { useEffect, useState } from "react";
import {
  readBackendPreference,
  resolveBackend,
  writeBackendPreference,
  type Backend,
  type BackendCapabilities,
  type BackendChoice,
} from "../lib/backend";

type Status = "checking" | "ok" | "warn" | "fail";

const DOT: Record<Status, string> = {
  checking: "animate-pulse bg-[#d29922]",
  ok: "bg-[#3fb950]",
  warn: "bg-[#d29922]",
  fail: "bg-[#f85149]",
};

function checkJspi(): boolean {
  try {
    if (typeof WebAssembly !== "object") return false;
    const wasm = WebAssembly as unknown as {
      promising?: unknown;
      Suspending?: unknown;
    };
    return typeof wasm.promising === "function" && typeof wasm.Suspending === "function";
  } catch {
    return false;
  }
}

async function checkWebGpu(): Promise<boolean> {
  try {
    const nav = navigator as Navigator & {
      gpu?: { requestAdapter: () => Promise<unknown> };
    };
    if (!nav.gpu) return false;
    return (await nav.gpu.requestAdapter()) != null;
  } catch {
    return false;
  }
}

function checkWebGl2(): boolean {
  try {
    const canvas = document.createElement("canvas");
    const gl = canvas.getContext("webgl2");
    if (!gl) return false;
    gl.getExtension("WEBGL_lose_context")?.loseContext();
    return true;
  } catch {
    return false;
  }
}

interface Row {
  key: string;
  label: string;
  status: Status;
  detail: string;
}

type BackendStatus = "checking" | Backend | "none";

export default function CapabilityCheck() {
  const [status, setStatus] = useState<BackendStatus>("checking");
  const [choice, setChoice] = useState<BackendChoice>("auto");
  const [caps, setCaps] = useState<BackendCapabilities | null>(null);
  const [jspiMissing, setJspiMissing] = useState(false);

  useEffect(() => {
    const hasJspi = checkJspi();
    setJspiMissing(!hasJspi);
    const webgl2Ok = checkWebGl2();
    checkWebGpu().then((webgpuOk) => {
      const capabilities: BackendCapabilities = {
        webgpu: webgpuOk && hasJspi,
        webgl2: webgl2Ok,
      };
      setCaps(capabilities);
      const { effective, backend } = resolveBackend(
        readBackendPreference(),
        capabilities,
        true,
      );
      setChoice(effective);
      setStatus(backend ?? "none");
    });
  }, []);

  const selectBackend = (next: BackendChoice) => {
    if (!caps) return;
    const { effective, backend } = resolveBackend(next, caps, true);
    setChoice(effective);
    writeBackendPreference(effective);
    setStatus(backend ?? "none");
  };

  const rows: Row[] = [];
  if (status === "checking") {
    rows.push({
      key: "backend",
      label: "Backend",
      status: "checking",
      detail: "Checking available graphics backends…",
    });
  } else if (status === "webgpu") {
    rows.push({
      key: "backend",
      label: "WebGPU",
      status: "ok",
      detail:
        choice === "webgpu"
          ? "Selected — demos use the WebGPU backend."
          : "Available — demos use your GPU through WebGPU.",
    });
  } else if (status === "webgl2") {
    rows.push({
      key: "backend",
      label: "WebGL2",
      status: "ok",
      detail:
        choice === "webgl2"
          ? "Selected — demos use the WebGL2 backend."
          : "Available — WebGPU is unavailable, so demos fall back to WebGL2.",
    });
  } else {
    rows.push({
      key: "backend",
      label: "Graphics",
      status: "fail",
      detail: "Unavailable — this browser supports neither WebGPU nor WebGL2.",
    });
  }
  if (jspiMissing) {
    rows.push({
      key: "jspi",
      label: "JSPI",
      status: "warn",
      detail: "Not supported — WebGPU demos need it; WebGL2 fallback does not.",
    });
  }

  return (
    <div
      id="notice"
      className="mt-5 flex flex-wrap items-center justify-between gap-x-6 gap-y-3 rounded-xl border border-line bg-panel px-4 py-3 text-[0.8125rem] leading-[1.5] text-dim"
    >
      <div className="flex flex-wrap items-start gap-x-6 gap-y-2">
        {rows.map((row) => (
          <div key={row.key} className="flex items-start gap-2">
            <span
              aria-hidden="true"
              title={row.status}
              className={`mt-[0.1875rem] inline-block h-2.5 w-2.5 shrink-0 rounded-full ${DOT[row.status]}`}
            />
            <span>
              <strong className="font-semibold text-ink">{row.label}</strong> — {row.detail}
            </span>
          </div>
        ))}
      </div>
      <label
        htmlFor="gallery-backend-select"
        className="flex shrink-0 items-center gap-2 text-[0.75rem]"
      >
        <span className="font-medium">Backend</span>
        <select
          id="gallery-backend-select"
          value={choice}
          disabled={!caps}
          onChange={(e) => selectBackend(e.target.value as BackendChoice)}
          className="cursor-pointer rounded-md border border-line bg-pre px-2 py-1 text-[0.75rem] text-ink focus:border-link focus:outline-none disabled:cursor-default disabled:opacity-60"
        >
          <option value="auto">Auto (WebGPU, else WebGL2)</option>
          <option value="webgpu" disabled={!caps?.webgpu}>
            WebGPU
          </option>
          <option value="webgl2" disabled={!caps?.webgl2}>
            WebGL2
          </option>
        </select>
      </label>
    </div>
  );
}
