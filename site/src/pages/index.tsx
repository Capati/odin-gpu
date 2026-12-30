import type {ReactNode} from 'react';
import Link from '@docusaurus/Link';
import Layout from '@theme/Layout';
import CodeBlock from '@theme/CodeBlock';

import styles from './index.module.css';

const frameSnippet = `// examples/minimal — encode one frame
encoder := gpu.device_create_command_encoder(ctx.device)
defer gpu.command_encoder_release(encoder)

rpass := gpu.command_encoder_begin_render_pass(
    encoder,
    state.rpass.descriptor,
)
defer gpu.render_pass_release(rpass)

gpu.render_pass_set_pipeline(rpass, state.render_pipeline)
gpu.render_pass_draw(rpass, 6, 1, 0, 0)
gpu.render_pass_end(rpass)

cmdbuf := gpu.command_encoder_finish(encoder)
defer gpu.command_buffer_release(cmdbuf)

gpu.queue_submit(ctx.queue, {cmdbuf})
gpu.surface_texture_present(frame)`;

const features = [
  {
    tag: 'API',
    title: 'WebGPU-shaped API',
    description:
      'Instances, adapters, devices, pipelines, bind groups and command encoders modeled one-to-one after the WebGPU spec.',
  },
  {
    tag: 'Shaders',
    title: 'Built-in WGSL compiler',
    description:
      'Write shaders in WGSL and let the built-in compiler handle the rest, generating the backend shader along with reflection metadata. No external shader tools or precompiled artifacts needed.',
  },
  {
    tag: 'Backends',
    title: 'One API, many backends',
    description:
      'Vulkan, DirectX 11, WebGPU and OpenGL/WebGL2 sit behind the same gpu package on desktop and in the browser.',
  },
  {
    tag: 'Targets',
    title: 'Native and WebAssembly',
    description:
      'Build desktop executables with Odin or WebAssembly demos for the browser from the same codebase.',
  },
  {
    tag: 'Pipelines',
    title: 'Pipelines, bundles and queries',
    description:
      'Compute pipelines, render bundles, timestamp and occlusion queries, storage textures and external textures.',
  },
  {
    tag: 'Advanced',
    title: 'Modern GPU features',
    description:
      'Ray tracing, mesh shaders, bindless resources and multiview, with explicit rejection where a backend cannot support them.',
  },
];

export default function Home(): ReactNode {
  return (
    <Layout
      title="A modern graphics API for Odin"
      description="odin-gpu is a modern graphics API for Odin. One WebGPU-shaped API over Vulkan, DirectX 11, WebGPU and OpenGL/WebGL2, with a built-in WGSL compiler.">
      <main className={styles.page}>
        <section className={styles.hero}>
          <div className={styles.heroGlow} aria-hidden="true" />
          <div className={styles.heroCopy}>
            <span className={styles.badge}>
              <span className={styles.badgeDot} aria-hidden="true" />
              Work in progress &middot; Odin dev-2026-12
            </span>
            <h1 className={styles.title}>odin-gpu</h1>
            <p className={styles.lead}>
              A modern graphics API for <span className={styles.accent}>Odin</span>.
            </p>
            <p className={styles.summary}>
              One WebGPU-shaped API across native backends and the browser. Write shaders in a
              single WGSL language and let the built-in compiler target SPIR-V, HLSL or GLSL ES
              while WebGPU consumes it directly.
            </p>
            <div className={styles.actions}>
              <Link className={styles.primaryButton} to="/getting-started/">
                Get started <span aria-hidden="true">&rarr;</span>
              </Link>
              <Link className={styles.secondaryButton} to="/examples/">
                Browse examples
              </Link>
            </div>
          </div>

          <div className={styles.codeCard}>
            <CodeBlock language="odin" title="minimal.odin">
              {frameSnippet}
            </CodeBlock>
          </div>
        </section>

        <section className={styles.section} aria-labelledby="features-heading">
          <p className={styles.eyebrow}>Why odin-gpu</p>
          <h2 id="features-heading" className={styles.sectionTitle}>
            Built around WebGPU, made for Odin.
          </h2>
          <div className={styles.featureGrid}>
            {features.map((feature) => (
              <article key={feature.title} className={styles.featureCard}>
                <p className={styles.featureTag}>{feature.tag}</p>
                <h3 className={styles.featureTitle}>{feature.title}</h3>
                <p className={styles.featureText}>{feature.description}</p>
              </article>
            ))}
          </div>
        </section>

        <section className={styles.cta}>
          <div>
            <h2 className={styles.ctaTitle}>Drop it into your project.</h2>
            <p className={styles.ctaText}>
              Only the <code>gpu/</code> folder is required. Copy it next to your project, or add
              it as an Odin collection, then import it.
            </p>
          </div>
          <div className={styles.ctaActions}>
            <Link className={styles.primaryButton} to="/docs/">
              Read the docs <span aria-hidden="true">&rarr;</span>
            </Link>
            <a className={styles.secondaryButton} href="https://github.com/Capati/odin-gpu">
              GitHub
            </a>
          </div>
        </section>
      </main>
    </Layout>
  );
}
