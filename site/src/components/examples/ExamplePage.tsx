import type {ReactNode} from 'react';
import Head from '@docusaurus/Head';

import type {ExampleEntry} from '../../lib/examples';
import ExamplePlayer from './ExamplePlayer';

export default function ExamplePage({example}: {example: ExampleEntry}): ReactNode {
  const description = example.excerpt || `Live odin-gpu demo: ${example.title}.`;

  return (
    <>
      <Head>
        <title>{`${example.title} | odin-gpu`}</title>
        <meta name="description" content={description} />
      </Head>
      <ExamplePlayer example={example} />
    </>
  );
}
