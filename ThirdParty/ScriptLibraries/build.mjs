// Bundles each vendored library into a single CommonJS file for Relay's
// JavaScriptCore scripting host, writes the combined license file and
// refreshes the built-files table in VENDOR.md. Run through ./build.sh.
//
// The host evaluates every output file inside
//   (function (module, exports, define, window, self, global, process, Buffer, setImmediate) {
//   <FILE SOURCE>
//   ;return module.exports;
//   })
// with window/self/global = globalThis and process/Buffer/setImmediate undefined,
// so each bundle assigns module.exports and carries its own Node shims.

import * as esbuild from 'esbuild';
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const outDir = join(here, '..', '..', 'Relay', 'Resources', 'Scripting');

// name: output suffix and entries/<name>.js; pkg: the npm package it pins.
const libraries = [
  { name: 'chai', pkg: 'chai', minify: true },
  { name: 'lodash', pkg: 'lodash', minify: true },
  { name: 'crypto-js', pkg: 'crypto-js', minify: true },
  { name: 'moment', pkg: 'moment', minify: true },
  { name: 'uuid', pkg: 'uuid', minify: false },
  { name: 'ajv', pkg: 'ajv', minify: true },
  // xml2js -> sax/readable-stream need Node's events, stream, string_decoder and
  // buffer; only this bundle gets the buffer package as the free `Buffer`.
  { name: 'xml2js', pkg: 'xml2js', minify: true, injectBuffer: true },
  { name: 'cheerio', pkg: 'cheerio', minify: true, note: 'cheerio/slim (htmlparser2 only)' },
];

const upstream = {
  chai: 'https://github.com/chaijs/chai',
  lodash: 'https://github.com/lodash/lodash',
  'crypto-js': 'https://github.com/brix/crypto-js',
  moment: 'https://github.com/moment/moment',
  uuid: 'https://github.com/uuidjs/uuid',
  ajv: 'https://github.com/ajv-validator/ajv',
  xml2js: 'https://github.com/Leonidas-from-XIV/node-xml2js',
  cheerio: 'https://github.com/cheeriojs/cheerio',
};

const packageJSON = (dir) => JSON.parse(readFileSync(join(here, dir, 'package.json'), 'utf8'));

// Package directory (relative to here) for a bundled input path, or null for
// files that aren't in node_modules (entries and shims).
function packageDirOf(input) {
  const match = input.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//);
  return match ? match[1] : null;
}

function licenseFilesOf(dir) {
  return readdirSync(join(here, dir))
    .filter((file) => /^(licen[cs]e|copying)/i.test(file))
    .sort();
}

// A few small packages ship no license file. Their license text comes from the
// README's License section or, failing that, the standard text of the SPDX
// license package.json declares, with its author as the copyright holder.
const ISC_TEXT = (holder) => `ISC License

Copyright (c) ${holder}

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.`;

function fallbackLicenseText(dir, pkg) {
  const readmePath = join(here, dir, 'README.md');
  if (existsSync(readmePath)) {
    const match = readFileSync(readmePath, 'utf8').match(/^##+ *Licen[cs]e *\n([\s\S]*?)(?=^#|(?![\s\S]))/m);
    if (match && match[1].trim()) return `(From the package README; it ships no license file.)\n\n${match[1].trim()}`;
  }
  if (pkg.license === 'ISC') {
    const author = typeof pkg.author === 'string' ? pkg.author : pkg.author?.name;
    if (author) return `(The package ships no license file; package.json declares ISC by ${author}.)\n\n${ISC_TEXT(author)}`;
  }
  return null;
}

// crypto-js captures the global `crypto` when it loads, then falls back to
// require('crypto') behind a `typeof require === 'function'` test that's always
// false in the host. Making that test true routes the fallback to
// shims/crypto.js, so randomness works even if the host defines
// globalThis.crypto after the bundle is loaded.
const patchCryptoJSRequire = {
  name: 'relay-crypto-js-require',
  setup(build) {
    build.onLoad({ filter: /[\\/]node_modules[\\/]crypto-js[\\/]core\.js$/ }, (args) => {
      const source = readFileSync(args.path, 'utf8');
      const test = "typeof require === 'function'";
      if (source.split(test).length !== 2) throw new Error(`crypto-js/core.js: expected one \`${test}\``);
      return { contents: source.replace(test, 'true'), loader: 'js' };
    });
  },
};

const bundledPackages = new Map(); // dir -> Set of output file names
const builtFiles = [];

mkdirSync(outDir, { recursive: true });

for (const library of libraries) {
  const version = packageJSON(`node_modules/${library.pkg}`).version;
  const fileName = `relay-vendor-${library.name}.js`;
  const result = await esbuild.build({
    absWorkingDir: here,
    entryPoints: [`entries/${library.name}.js`],
    bundle: true,
    format: 'cjs',
    platform: 'browser',
    target: 'es2019',
    minify: library.minify,
    legalComments: library.minify ? 'eof' : 'inline',
    banner: {
      js: `/*! Relay vendored bundle: ${library.note ?? library.pkg} ${version}. ` +
        `Generated by ThirdParty/ScriptLibraries/build.sh; do not edit. ` +
        `Licenses: relay-vendor-licenses.txt */`,
    },
    alias: {
      buffer: 'buffer',
      events: 'events',
      stream: 'stream-browserify',
      string_decoder: 'string_decoder',
      timers: './shims/timers.js',
      crypto: './shims/crypto.js',
    },
    inject: ['./shims/process.js', './shims/immediate.js', ...(library.injectBuffer ? ['./shims/buffer.js'] : [])],
    define: { 'process.env.NODE_ENV': '"production"' },
    plugins: [patchCryptoJSRequire],
    metafile: true,
    write: false,
    logLevel: 'warning',
  });

  const output = result.outputFiles[0].contents;
  writeFileSync(join(outDir, fileName), output);

  for (const input of Object.keys(result.metafile.inputs)) {
    const dir = packageDirOf(input);
    if (!dir) continue;
    if (!bundledPackages.has(dir)) bundledPackages.set(dir, new Set());
    bundledPackages.get(dir).add(fileName);
  }

  builtFiles.push({
    ...library,
    version,
    fileName,
    license: packageJSON(`node_modules/${library.pkg}`).license,
    bytes: output.length,
    sha256: createHash('sha256').update(output).digest('hex'),
  });
}

// Combined license file for every package that ended up in a bundle.
const sections = [...bundledPackages.keys()]
  .map((dir) => ({ dir, pkg: packageJSON(dir), files: licenseFilesOf(dir) }))
  .sort((a, b) => a.pkg.name.localeCompare(b.pkg.name) || a.pkg.version.localeCompare(b.pkg.version));

for (const section of sections) {
  if (section.files.length === 0) section.fallback = fallbackLicenseText(section.dir, section.pkg);
}
const missing = sections.filter((section) => section.files.length === 0 && !section.fallback);
if (missing.length) {
  throw new Error(`No license file found for: ${missing.map((s) => s.dir).join(', ')}`);
}

const rule = '='.repeat(78);
let licenses =
  'Third-party JavaScript bundled into Relay\'s scripting runtime\n' +
  '(Relay/Resources/Scripting/relay-vendor-*.js).\n\n' +
  'Generated by ThirdParty/ScriptLibraries/build.sh from the license files of\n' +
  'every npm package included in a bundle. Do not edit by hand.\n';
for (const { dir, pkg, files, fallback } of sections) {
  licenses += `\n${rule}\n${pkg.name} ${pkg.version} (${pkg.license})\n`;
  licenses += `Bundled in: ${[...bundledPackages.get(dir)].sort().join(', ')}\n${rule}\n`;
  for (const file of files) {
    licenses += `\n${readFileSync(join(here, dir, file), 'utf8').trim()}\n`;
  }
  if (fallback) licenses += `\n${fallback}\n`;
}
writeFileSync(join(outDir, 'relay-vendor-licenses.txt'), licenses);

// Refresh the generated table in VENDOR.md.
const vendorPath = join(here, 'VENDOR.md');
const begin = '<!-- BEGIN GENERATED: built files -->';
const end = '<!-- END GENERATED: built files -->';
const table = [
  '| Library | Version | Upstream | License | Built file | Size (bytes) | SHA-256 |',
  '| --- | --- | --- | --- | --- | ---: | --- |',
  ...builtFiles.map((f) =>
    `| ${f.note ?? f.pkg} | ${f.version} | ${upstream[f.pkg]} | ${f.license} | \`${f.fileName}\` | ${f.bytes} | \`${f.sha256}\` |`),
].join('\n');
if (existsSync(vendorPath)) {
  const vendor = readFileSync(vendorPath, 'utf8');
  const start = vendor.indexOf(begin);
  const stop = vendor.indexOf(end);
  if (start === -1 || stop === -1) throw new Error('VENDOR.md is missing the generated-table markers');
  writeFileSync(vendorPath, vendor.slice(0, start + begin.length) + '\n' + table + '\n' + vendor.slice(stop));
}

for (const f of builtFiles) {
  console.log(`${f.fileName.padEnd(26)} ${String(f.bytes).padStart(8)} bytes  ${f.sha256}`);
}
console.log(`relay-vendor-licenses.txt: ${sections.length} packages`);
console.log(`Output: ${relative(process.cwd(), outDir) || '.'}`);
