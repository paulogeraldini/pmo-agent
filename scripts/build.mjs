#!/usr/bin/env node
// Build do PMO Agent: junta src/ num único index.html (D5 do roadmap).
//
//   src/index.html        página com os marcadores <!-- @inline-css --> e <!-- @inline-js -->
//   src/styles/*.css      estilos, em ordem alfabética
//   src/js/*.js           scripts clássicos (mesmo escopo global), em ordem alfabética
//
// Saídas:
//   dist/index.html                 arquivo publicado no Azure Static Web Apps
//   dist/staticwebapp.config.json   configuração do Static Web Apps
//   index.html (raiz)               cópia para o GitHub Pages enquanto ele roda em paralelo (F3)
//
// Uso: node scripts/build.mjs            gera os arquivos
//      node scripts/build.mjs --check    falha se o index.html da raiz estiver desatualizado

import { readFileSync, writeFileSync, readdirSync, mkdirSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const src = join(root, 'src');
const dist = join(root, 'dist');

const readDir = (dir, ext) =>
  readdirSync(join(src, dir))
    .filter((f) => f.endsWith(ext))
    .sort()
    .map((f) => readFileSync(join(src, dir, f), 'utf8'))
    .join('');

// Bibliotecas de terceiros embutidas no arquivo único (S1): versão exata travada no
// package.json e hash conferido pelo npm via package-lock.json. Nada é carregado de CDN.
const VENDOR = [
  { file: 'node_modules/@azure/msal-browser/lib/msal-browser.min.js', header: '@azure/msal-browser v2.35.0' },
];

function vendor() {
  return VENDOR.map(({ file, header }) => {
    const path = join(root, file);
    if (!existsSync(path)) throw new Error(`${file} não encontrado. Rode: npm ci`);
    const code = readFileSync(path, 'utf8').replace(/\n\/\/# sourceMappingURL=.*$/m, '').trimEnd();
    if (!code.slice(0, 200).includes(header)) throw new Error(`${file} não é a versão esperada (${header})`);
    if (/<\/script/i.test(code)) throw new Error(`${file} contém "</script"`);
    return code + '\n';
  }).join('');
}

function build() {
  const template = readFileSync(join(src, 'index.html'), 'utf8');
  for (const marker of ['<!-- @inline-vendor -->\n', '<!-- @inline-css -->\n', '<!-- @inline-js -->\n']) {
    if (template.split(marker).length !== 2) throw new Error(`marcador ausente ou repetido: ${marker.trim()}`);
  }
  const css = readDir('styles', '.css');
  const js = readDir('js', '.js');
  if (/<\/script/i.test(js)) throw new Error('src/js contém "</script", o que quebraria o arquivo único');
  return template
    .replace('<!-- @inline-vendor -->\n', () => vendor())
    .replace('<!-- @inline-css -->\n', () => css)
    .replace('<!-- @inline-js -->\n', () => js);
}

const html = build();

if (process.argv.includes('--check')) {
  const current = existsSync(join(root, 'index.html')) ? readFileSync(join(root, 'index.html'), 'utf8') : '';
  if (current !== html) {
    console.error('index.html da raiz está desatualizado em relação a src/. Rode: npm run build');
    process.exit(1);
  }
  console.log('index.html da raiz confere com src/');
  process.exit(0);
}

mkdirSync(dist, { recursive: true });
writeFileSync(join(dist, 'index.html'), html);
writeFileSync(join(root, 'index.html'), html);
writeFileSync(join(dist, 'staticwebapp.config.json'), readFileSync(join(root, 'staticwebapp.config.json'), 'utf8'));
console.log(`build ok: ${(html.length / 1024).toFixed(1)} KB -> dist/index.html e index.html`);
