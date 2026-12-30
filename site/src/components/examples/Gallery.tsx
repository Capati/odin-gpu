import {useEffect, useMemo, useState} from 'react';
import Layout from '@theme/Layout';
import Link from '@docusaurus/Link';
import useBaseUrl from '@docusaurus/useBaseUrl';

import {
  EXAMPLE_CATEGORIES,
  examplePath,
  exampleStaged,
  examples,
  type ExampleEntry,
} from '../../lib/examples';
import {
  detectBackendCapabilities,
  readBackendPreference,
  resolveBackend,
  writeBackendPreference,
  type BackendCapabilities,
  type BackendChoice,
} from '../../lib/backend';
import styles from './Gallery.module.css';

const ALL = 'All';
const SCROLL_STORAGE_KEY = 'odin-gpu:examples-scroll';

type Tone = 'ok' | 'warn' | 'muted' | 'fail';

function SearchIcon() {
  return (
    <svg className={styles.searchIcon} viewBox="0 0 20 20" fill="none" aria-hidden="true">
      <circle cx="8.75" cy="8.75" r="5.25" stroke="currentColor" strokeWidth="1.5" />
      <path d="m12.75 12.75 3.5 3.5" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" />
    </svg>
  );
}

function ArrowIcon() {
  return (
    <svg className={styles.arrowIcon} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M3.5 8h9m0 0L9 4.5M12.5 8 9 11.5"
        stroke="currentColor"
        strokeWidth="1.4"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

function availability(example: ExampleEntry): {label: string; tone: Tone} {
  if (!example.web) return {label: 'Native only', tone: 'muted'};
  if (!exampleStaged(example)) return {label: 'Not staged', tone: 'warn'};
  if (example.webgl) return {label: 'WebGPU / WebGL2', tone: 'ok'};
  return {label: 'WebGPU only', tone: 'ok'};
}

function BackendStatus() {
  const [caps, setCaps] = useState<BackendCapabilities | null>(null);
  const [choice, setChoice] = useState<BackendChoice>('auto');

  useEffect(() => {
    const stored = readBackendPreference();
    setChoice(stored);
    let alive = true;
    detectBackendCapabilities().then((next) => {
      if (!alive) return;
      setCaps(next);
      const resolved = resolveBackend(stored, next, true);
      if (resolved.effective !== stored) setChoice(resolved.effective);
    });
    return () => {
      alive = false;
    };
  }, []);

  const select = (next: BackendChoice) => {
    setChoice(next);
    writeBackendPreference(next);
  };

  const resolved = caps ? resolveBackend(choice, caps, true) : null;
  const tone: Tone = !caps
    ? 'warn'
    : resolved?.backend === 'webgpu'
      ? 'ok'
      : resolved?.backend === 'webgl2'
        ? 'warn'
        : 'fail';
  const status = !caps
    ? 'Checking graphics support'
    : resolved?.backend === 'webgpu'
      ? 'WebGPU ready'
      : resolved?.backend === 'webgl2'
        ? 'WebGL2 fallback ready'
        : 'No browser graphics';

  return (
    <div className={styles.runtime} aria-label="Browser graphics status">
      <span className={styles.runtimeStatus} title={status}>
        <span className={`${styles.dot} ${styles[tone]}`} aria-hidden="true" />
        {status}
      </span>
      <label className={styles.backendSelect}>
        <span>Backend</span>
        <select
          value={choice}
          disabled={!caps}
          onChange={(event) => select(event.target.value as BackendChoice)}
        >
          <option value="auto">Auto</option>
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

export default function Gallery() {
  const baseUrl = useBaseUrl('/');
  const [query, setQuery] = useState('');
  const [category, setCategory] = useState<string>(ALL);

  useEffect(() => {
    document.title = 'Examples | odin-gpu';

    let savedScroll: number | null = null;
    try {
      const saved = window.sessionStorage.getItem(SCROLL_STORAGE_KEY);
      if (saved !== null) {
        window.sessionStorage.removeItem(SCROLL_STORAGE_KEY);
        const value = Number(saved);
        if (Number.isFinite(value) && value > 0) savedScroll = value;
      }
    } catch {
      // Session storage can be unavailable; falling back to the top is fine.
    }

    if (savedScroll !== null) {
      window.scrollTo(0, savedScroll);
    }
  }, []);

  const rememberScroll = (event: React.MouseEvent<HTMLAnchorElement>) => {
    if (
      event.defaultPrevented ||
      event.button !== 0 ||
      event.metaKey ||
      event.ctrlKey ||
      event.shiftKey ||
      event.altKey
    ) {
      return;
    }
    try {
      window.sessionStorage.setItem(SCROLL_STORAGE_KEY, String(window.scrollY));
    } catch {
      // Ignore storage failures; the link still navigates normally.
    }
  };

  const filtered = useMemo(() => {
    const needle = query.trim().toLowerCase();
    return examples.filter((example) => {
      if (category !== ALL && example.category !== category) return false;
      if (!needle) return true;
      const haystack = `${example.name} ${example.title} ${example.excerpt} ${example.category}`.toLowerCase();
      return haystack.includes(needle);
    });
  }, [category, query]);

  const filters = [ALL, ...EXAMPLE_CATEGORIES];

  return (
    <Layout
      title="Examples"
      description="Runnable odin-gpu examples, from a first clear pass to deferred shading, compute and glTF viewers. Browser demos built from the same Odin sources as the native examples."
    >
      <main className={styles.page}>
        <header className={styles.hero}>
          <p className={styles.eyebrow}>Examples</p>
          <h1 className={styles.title}>Small programs. Real GPU work.</h1>
          <p className={styles.lead}>
            From a single clear pass to deferred shading, compute and glTF viewers. Browser
            demos run the same Odin sources as the native examples; screenshots come straight
            from the repository.
          </p>
        </header>

        <section className={styles.browser} aria-label="Example browser">
          <div className={styles.toolbar}>
            <label className={styles.search}>
              <SearchIcon />
              <input
                type="search"
                value={query}
                placeholder="Search examples"
                aria-label="Search examples"
                onChange={(event) => setQuery(event.target.value)}
              />
            </label>
            <BackendStatus />
          </div>

          <div className={styles.filters} role="group" aria-label="Filter by category">
            {filters.map((item) => {
              const active = item === category;
              return (
                <button
                  key={item}
                  type="button"
                  aria-pressed={active}
                  onClick={() => setCategory(item)}
                  className={`${styles.filter} ${active ? styles.filterActive : ''}`}
                >
                  {item}
                </button>
              );
            })}
          </div>

          <div className={styles.resultBar}>
            <a href="https://github.com/Capati/odin-gpu/tree/main/examples">
              Browse example sources <span aria-hidden="true">↗</span>
            </a>
          </div>

          {filtered.length > 0 ? (
            <div className={styles.grid}>
              {filtered.map((example) => {
                const status = availability(example);
                const interactive = example.web && exampleStaged(example);
                const screenshot = example.screenshot
                  ? `${baseUrl}examples/${example.name}/${example.screenshot}`
                  : null;
                const title = interactive ? (
                  <Link
                    className={styles.cardLink}
                    to={examplePath(example.name)}
                    onClick={rememberScroll}
                  >
                    {example.title}
                  </Link>
                ) : (
                  <span>{example.title}</span>
                );

                return (
                  <article
                    key={example.name}
                    className={`${styles.card} ${interactive ? styles.cardLive : ''}`}
                  >
                    <div className={styles.thumb}>
                      {screenshot ? (
                        <img
                          src={screenshot}
                          alt={`${example.title} screenshot`}
                          loading="lazy"
                          decoding="async"
                        />
                      ) : (
                        <span className={styles.noShot}>No screenshot</span>
                      )}
                      {interactive && (
                        <span className={styles.openHint} aria-hidden="true">
                          Open demo <ArrowIcon />
                        </span>
                      )}
                    </div>

                    <div className={styles.cardBody}>
                      <div className={styles.cardMeta}>
                        <span className={styles.category}>{example.category}</span>
                        <span className={`${styles.status} ${styles[`status_${status.tone}`]}`}>
                          <span className={`${styles.dot} ${styles[status.tone]}`} aria-hidden="true" />
                          {status.label}
                        </span>
                      </div>
                      <h2 className={styles.cardTitle}>{title}</h2>
                      <p className={styles.excerpt}>{example.excerpt || 'No description yet.'}</p>
                      <div className={styles.cardFoot}>
                        <a className={styles.source} href={example.source}>
                          Source <span aria-hidden="true">↗</span>
                        </a>
                      </div>
                    </div>
                  </article>
                );
              })}
            </div>
          ) : (
            <div className={styles.empty}>
              <p>No examples match those filters.</p>
              <button
                type="button"
                onClick={() => {
                  setQuery('');
                  setCategory(ALL);
                }}
              >
                Clear filters
              </button>
            </div>
          )}
        </section>
      </main>
    </Layout>
  );
}
