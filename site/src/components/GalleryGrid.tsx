"use client";

import { useState } from "react";
import type { ExampleEntry } from "../lib/examples";
import { EXAMPLE_CATEGORIES } from "../lib/categories";
import { sitePath } from "../lib/site";

type Card = Pick<
  ExampleEntry,
  "name" | "title" | "excerpt" | "screenshot" | "source" | "web" | "webgl" | "category"
>;

const FILTERS = ["All", ...EXAMPLE_CATEGORIES] as const;

export default function GalleryGrid({ examples }: { examples: Card[] }) {
  const [filter, setFilter] = useState("");
  const [category, setCategory] = useState<string>("All");

  const q = filter.toLowerCase().trim();
  const shown = examples.filter((ex) => {
    const matchesCategory = category === "All" || ex.category === category;
    const matchesText =
      !q || `${ex.name} ${ex.title} ${ex.excerpt} ${ex.category}`.toLowerCase().includes(q);
    return matchesCategory && matchesText;
  });

  const counts = new Map<string, number>();
  for (const ex of examples) {
    counts.set(ex.category, (counts.get(ex.category) ?? 0) + 1);
  }

  const clearFilters = () => {
    setFilter("");
    setCategory("All");
  };

  return (
    <>
      <div className="mt-6 flex flex-col gap-3">
        <div className="flex flex-wrap items-center gap-3">
          <div className="relative w-full max-w-[26.25rem] flex-1">
            <svg
              aria-hidden="true"
              viewBox="0 0 20 20"
              fill="currentColor"
              className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-dim"
            >
              <path
                fillRule="evenodd"
                d="M9 3.5a5.5 5.5 0 1 0 3.473 9.773l3.877 3.877a.75.75 0 1 0 1.06-1.06l-3.877-3.878A5.5 5.5 0 0 0 9 3.5ZM5 9a4 4 0 1 1 8 0 4 4 0 0 1-8 0Z"
                clipRule="evenodd"
              />
            </svg>
            <input
              id="search"
              type="search"
              placeholder="Search examples…"
              aria-label="Search examples"
              value={filter}
              onChange={(e) => setFilter(e.target.value)}
              className="w-full rounded-lg border border-line bg-pre py-2 pl-9 pr-3 text-sm text-ink placeholder:text-dim focus:border-link focus:outline-none"
            />
          </div>
          <span className="text-[0.8125rem] text-dim">
            Showing <strong className="font-semibold text-ink">{shown.length}</strong> of{" "}
            {examples.length}
          </span>
        </div>

        <div
          role="group"
          aria-label="Filter examples by category"
          className="flex flex-wrap items-center gap-2"
        >
          {FILTERS.map((item) => {
            const count = item === "All" ? examples.length : (counts.get(item) ?? 0);
            const active = category === item;
            return (
              <button
                key={item}
                type="button"
                aria-pressed={active}
                onClick={() => setCategory(item)}
                className={`inline-flex cursor-pointer items-center gap-1.5 rounded-full border px-3 py-1 text-[0.8125rem] font-medium transition-colors ${
                  active
                    ? "border-link/50 bg-link/15 text-link"
                    : "border-line bg-panel text-dim hover:border-dim hover:text-ink"
                }`}
              >
                {item}
                <span
                  className={`text-[0.6875rem] ${active ? "text-link/80" : "text-dim/80"}`}
                >
                  {count}
                </span>
              </button>
            );
          })}
        </div>
      </div>

      <div
        id="grid"
        className="mt-6 grid grid-cols-[repeat(auto-fill,minmax(18.75rem,1fr))] gap-4"
      >
        {shown.map((ex) => (
          <article
            key={ex.name}
            className="group relative isolate flex flex-col overflow-hidden rounded-[0.625rem] border border-line bg-panel transition duration-200 hover:-translate-y-0.5 hover:border-dim hover:shadow-[0_0.75rem_2rem_rgba(0,0,0,0.25)]"
          >
            <div className="relative aspect-[16/9] overflow-hidden bg-well">
              {ex.screenshot ? (
                <img
                  className="block h-full w-full object-cover transition-transform duration-300 group-hover:scale-[1.03]"
                  src={sitePath(`examples/${ex.name}/${ex.screenshot}`)}
                  alt={`${ex.title} screenshot`}
                  loading="lazy"
                  decoding="async"
                />
              ) : (
                <span className="flex h-full w-full items-center justify-center text-[0.8125rem] text-dim">
                  No screenshot
                </span>
              )}
              <span className="absolute left-2.5 top-2.5 rounded-full border border-white/10 bg-page/80 px-2 py-0.5 text-[0.6875rem] font-medium text-ink backdrop-blur-sm">
                {ex.category}
              </span>
              {!ex.web && (
                <span className="absolute right-2.5 top-2.5 rounded-full border border-line bg-chip/90 px-2 py-0.5 text-[0.6875rem] font-medium text-dim">
                  Native only
                  <span className="sr-only"> (no live demo available)</span>
                </span>
              )}
              {ex.web && !ex.webgl && (
                <span className="absolute right-2.5 top-2.5 rounded-full border border-warn/30 bg-warnbg/90 px-2 py-0.5 text-[0.6875rem] font-medium text-warn">
                  WebGPU only
                  <span className="sr-only"> (requires WebGPU)</span>
                </span>
              )}
            </div>

            <div className="flex flex-1 flex-col gap-2 p-4">
              <h2 className="text-base font-semibold text-ink">
                {ex.web ? (
                  <a
                    className="text-ink after:absolute after:inset-0 after:content-[''] hover:text-link"
                    href={sitePath(`examples/${ex.name}/`)}
                  >
                    {ex.title}
                  </a>
                ) : (
                  <span className="text-ink">{ex.title}</span>
                )}
              </h2>

              <p className="flex-1 text-[0.8125rem] leading-[1.55] text-dim line-clamp-3">
                {ex.excerpt || "No description yet."}
              </p>

              <div className="relative z-10 mt-1 flex flex-wrap gap-2">
                {ex.web && (
                  <a
                    href={sitePath(`examples/${ex.name}/`)}
                    className="inline-flex items-center gap-1 rounded-md border border-link/30 bg-link/10 px-2.5 py-1 text-[0.75rem] font-medium text-link transition-colors hover:border-link/50 hover:bg-link/15"
                  >
                    Open live
                    <span aria-hidden="true">&rarr;</span>
                  </a>
                )}
                <a
                  href={ex.source}
                  aria-label={`Source for ${ex.title}`}
                  className="inline-flex items-center gap-1 rounded-md border border-line px-2.5 py-1 text-[0.75rem] font-medium text-dim transition-colors hover:border-dim hover:text-ink"
                >
                  Source
                </a>
              </div>
            </div>
          </article>
        ))}

        {shown.length === 0 && (
          <div className="col-span-full rounded-xl border border-dashed border-line bg-panel/40 px-4 py-12 text-center">
            <p className="text-sm text-dim">No examples match your filters.</p>
            <button
              type="button"
              onClick={clearFilters}
              className="mt-2 cursor-pointer text-[0.8125rem] text-link hover:underline"
            >
              Clear filters
            </button>
          </div>
        )}
      </div>
    </>
  );
}
