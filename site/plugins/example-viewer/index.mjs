import {existsSync, readFileSync} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const SITE_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const MANIFEST = path.join(SITE_DIR, 'data', 'examples.json');
const VIEWER_COMPONENT = path.join(SITE_DIR, 'src', 'components', 'examples', 'ExamplePage.tsx');

/**
 * Adds one full-page viewer route per browser-buildable example. The manifest
 * is written by site/tools/prep_examples.mjs before Docusaurus starts.
 */
export default function exampleViewerPlugin(context) {
  return {
    name: 'odin-gpu-example-viewer',
    async contentLoaded({actions}) {
      if (!existsSync(MANIFEST)) return;
      const examples = JSON.parse(readFileSync(MANIFEST, 'utf8'));
      const base = context.baseUrl.replace(/\/+$/, '');
      for (const example of examples) {
        if (!example.web) continue;
        actions.addRoute({
          path: `${base}/examples/${example.name}`,
          component: VIEWER_COMPONENT,
          exact: true,
          props: {example},
        });
      }
    },
  };
}
