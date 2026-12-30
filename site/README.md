# Website

This website is built using [Docusaurus](https://docusaurus.io/), a modern static website generator.

## Installation

```bash
npm install
```

**Note**: feel free to use the package manager of your choice.

## Local Development

The examples gallery reads generated files that are ignored by git. Stage them from the
repository root before starting the site:

```bash
node site/tools/prep_examples.mjs
```

That writes `site/data/examples.json` plus the screenshots, browser runtime and shared
assets under `site/static/`. To build the WebAssembly demos locally, run:

```bash
python site/tools/build_web_all.py release
# or just one example:
python site/tools/build_web_all.py release only triangle
```

Then start the site:

```bash
npm run start
```

This command starts a local development server and opens up a browser window. Most changes are reflected live without having to restart the server.

## Build

```bash
npm run build
```

This command generates static content into the `build` directory and can be served using any static contents hosting service.

## Deployment

Using SSH:

```bash
USE_SSH=true npm run deploy
```

Not using SSH:

```bash
GIT_USER=<Your GitHub username> npm run deploy
```

If you are using GitHub Pages for hosting, this command is a convenient way to build the website and push to the `gh-pages` branch.
