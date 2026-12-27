"use client";

import { useEffect, useState } from "react";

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

type Backend = "checking" | "webgpu" | "webgl2" | "none";

export default function CapabilityCheck() {
  const [backend, setBackend] = useState<Backend>("checking");
  const [jspiMissing, setJspiMissing] = useState(false);

  useEffect(() => {
    const hasJspi = checkJspi();
    setJspiMissing(!hasJspi);
    const hasWebGl2 = checkWebGl2();
    checkWebGpu().then((hasWebGpu) => {
      if (hasWebGpu && hasJspi) setBackend("webgpu");
      else if (hasWebGl2) setBackend("webgl2");
      else setBackend("none");
    });
  }, []);

  const rows: Row[] = [];
  if (backend === "checking") {
    rows.push({
      key: "backend",
      label: "Backend",
      status: "checking",
      detail: "Checking available graphics backends…",
    });
  } else if (backend === "webgpu") {
    rows.push({
      key: "backend",
      label: "WebGPU",
      status: "ok",
      detail: "Available — demos use your GPU through WebGPU.",
    });
  } else if (backend === "webgl2") {
    rows.push({
      key: "backend",
      label: "WebGL2",
      status: "ok",
      detail: "Available — WebGPU is unavailable, so demos fall back to WebGL2.",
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
      className="mt-5 flex flex-wrap items-start gap-x-6 gap-y-2 rounded-xl border border-line bg-panel px-4 py-3 text-[0.8125rem] leading-[1.5] text-dim"
    >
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
  );
}
