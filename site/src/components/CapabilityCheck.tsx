"use client";

import { useEffect, useState } from "react";

type Status = "checking" | "ok" | "fail";

const DOT: Record<Status, string> = {
  checking: "animate-pulse bg-[#d29922]",
  ok: "bg-[#3fb950]",
  fail: "bg-[#f85149]",
};

function checkJspi(): boolean {
  try {
    if (typeof WebAssembly !== "object") return false;
    const wasm = WebAssembly as unknown as { Suspending?: unknown };
    return typeof wasm.Suspending === "function";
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

interface Row {
  key: string;
  label: string;
  status: Status;
  detail: string;
}

export default function CapabilityCheck() {
  const [gpu, setGpu] = useState<Status>("checking");
  const [jspi, setJspi] = useState<Status>("checking");

  useEffect(() => {
    setJspi(checkJspi() ? "ok" : "fail");
    checkWebGpu().then((ok) => setGpu(ok ? "ok" : "fail"));
  }, []);

  const rows: Row[] = [
    {
      key: "webgpu",
      label: "WebGPU",
      status: gpu,
      detail:
        gpu === "ok"
          ? "Available — demos can use your GPU."
          : gpu === "fail"
            ? "Unavailable — use Chrome or Edge on desktop with hardware acceleration enabled, over HTTPS or localhost."
            : "Checking for a GPU adapter…",
    },
    {
      key: "jspi",
      label: "JSPI",
      status: jspi,
      detail:
        jspi === "ok"
          ? "Available — WASM can call async browser APIs (used for adapter/device setup)."
          : jspi === "fail"
            ? "Unavailable — update Chrome/Edge to version 126 or newer."
            : "Checking…",
    },
  ];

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
