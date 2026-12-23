#!/usr/bin/env node
// Guards the `gpu/lib/gl` WebGL bridge and the WebGL2 backend against drift:
//
//   1. `WebGLInterface` in `wasm/odin.js` matches `gpu/lib/gl/webgl/webgl.js`
//   2. every procedure declared in `foreign webgl` / `foreign webgl2` has an
//      implementation in the JS interface (using `@(link_name=...)` when set)
//   3. every `gl.<proc>(...)` call made by the `gles_*` backend resolves to a
//      wrapper in `gpu/lib/gl`
//
// Usage: node gpu/lib/gl/tools/check_webgl_backend.mjs

import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';

const ROOT = path.resolve(import.meta.dirname, '..', '..', '..', '..');
const GL_DIR = path.join(ROOT, 'gpu', 'lib', 'gl');
const WEBGL_DIR = path.join(GL_DIR, 'webgl');
const WEBGL_JS = path.join(WEBGL_DIR, 'webgl.js');
const ODIN_JS = path.join(ROOT, 'wasm', 'odin.js');
const GL_JS = path.join(GL_DIR, 'gl_js.odin');

const failures = [];

// 1. Embedded WebGLInterface copy is synchronized with the source of truth ---
{
	const source = fs.readFileSync(WEBGL_JS, 'utf8');
	const embedded = fs.readFileSync(ODIN_JS, 'utf8');

	const extractClass = (text) => {
		const start = text.indexOf('class WebGLInterface {');
		if (start < 0) return null;
		let depth = 0;
		for (let i = text.indexOf('{', start); i < text.length; i += 1) {
			if (text[i] === '{') depth += 1;
			else if (text[i] === '}') {
				depth -= 1;
				if (depth === 0) return text.slice(start, i + 1);
			}
		}
		return null;
	};

	const a = extractClass(source);
	const b = extractClass(embedded);
	if (a === null) failures.push('webgl.js has no WebGLInterface class');
	if (b === null) failures.push('wasm/odin.js has no WebGLInterface class');
	if (a !== null && b !== null && a.replace(/\r\n/g, '\n') !== b.replace(/\r\n/g, '\n')) {
		failures.push('wasm/odin.js WebGLInterface is out of sync with gpu/lib/gl/webgl/webgl.js');
	}
}

// 2. Every foreign declaration has a JS implementation -----------------------
{
	const declared = new Set();
	for (const file of ['webgl.odin', 'webgl2.odin']) {
		const text = fs.readFileSync(path.join(WEBGL_DIR, file), 'utf8');
		// Strip line comments so commented-out declarations are ignored.
		const clean = text.replace(/\/\/[^\n]*/g, '');
		const re =
			/(?:@\(link_name\s*=\s*"([^"]+)"\)\s*)?([A-Za-z_]\w*)\s*::\s*proc(?:\s+"[^"]*")?\s*\([^)]*\)[^\n]*---/g;
		for (const match of clean.matchAll(re)) {
			declared.add(match[1] ?? match[2]);
		}
	}

	const source = fs.readFileSync(WEBGL_JS, 'utf8');
	const implemented = new Set();
	for (const fn of ['getWebGL1Interface()', 'getWebGL2Interface()']) {
		const start = source.indexOf(fn);
		if (start < 0) {
			failures.push(`webgl.js has no ${fn}`);
			continue;
		}
		const bodyStart = source.indexOf('return {', start);
		if (bodyStart < 0) {
			failures.push(`webgl.js ${fn} does not return an interface object`);
			continue;
		}
		for (const line of source.slice(bodyStart).split(/\r?\n/)) {
			const match = /^ {12}([A-Za-z_]\w*)\s*:/.exec(line);
			if (match) implemented.add(match[1]);
			if (/^ {8}\};/.test(line)) break;
		}
	}

	for (const name of declared) {
		if (!implemented.has(name)) {
			failures.push(`foreign webgl procedure has no JS implementation: ${name}`);
		}
	}
}

// 3. Backend `gl.*` calls resolve to gl package wrappers ----------------------
{
	const wrappers = new Set();
	for (const file of fs.readdirSync(GL_DIR)) {
		if (!file.endsWith('.odin')) continue;
		const text = fs.readFileSync(path.join(GL_DIR, file), 'utf8');
		for (const match of text.matchAll(/^([a-z][A-Za-z0-9_]*)\s*::\s*proc\b/gm)) {
			wrappers.add(match[1]);
		}
		// `foo :: proc { bar, baz }` groups still declare `foo`.
		for (const match of text.matchAll(/^([a-z][A-Za-z0-9_]*)\s*::\s*proc\s*\{/gm)) {
			wrappers.add(match[1]);
		}
	}
	for (const file of fs.readdirSync(ROOT)) {
		if (!/^gles_.*\.odin$/.test(file)) continue;
		const text = fs.readFileSync(path.join(ROOT, file), 'utf8');
		const clean = text.replace(/\/\/[^\n]*/g, '');
		for (const match of clean.matchAll(/\bgl\.([a-z][A-Za-z0-9_]*)\s*\(/g)) {
			if (!wrappers.has(match[1])) {
				failures.push(`${file}: gl.${match[1]}(...) is not a wrapper in gpu/lib/gl`);
			}
		}
	}
}

if (failures.length > 0) {
	const unique = [...new Set(failures)];
	console.error(`${unique.length} WebGL bridge problem(s):`);
	for (const failure of unique) console.error(`  ${failure}`);
	process.exit(1);
}

console.log(
	'webgl bridge ok: WebGLInterface is synchronized and every foreign declaration used by the backend has a JS implementation',
);
