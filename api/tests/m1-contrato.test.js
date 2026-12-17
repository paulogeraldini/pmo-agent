'use strict';
// M1/M3: o aviso de card novo traz o botão Concluir (abre o board com ?concluir=<id>) e o instalador PowerShell é seguro de repetir.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const RAIZ = path.join(__dirname, '..', '..', 'automation', 'm1-aviso-teams');
const ler = (...p) => fs.readFileSync(path.join(RAIZ, ...p), 'utf8');

test('card da M1 tem o botão Concluir apontando para o board com ?concluir=<id>', () => {
  const wf = JSON.parse(ler('src', 'workflow.json'));
  const acoes = wf.actions.Validar_origem.actions.Card.inputs.actions;
  const concluir = acoes.find((a) => a.title === 'Concluir');
  assert.ok(concluir, 'botão Concluir');
  assert.equal(concluir.type, 'Action.OpenUrl');
  assert.match(concluir.url, /parameters\('boardUrl'\).*'concluir=', outputs\('Campos'\)\?\['id'\]/);
  assert.equal(acoes[0].title, 'Concluir', 'Concluir vem primeiro');
});

test('endereço padrão do board é o domínio oficial (não o GitHub Pages)', () => {
  assert.match(ler('src', 'main.bicep'), /param boardUrl string = 'https:\/\/pmodados\.coopertec\.com\.br\/'/);
  assert.match(ler('src', 'deploy.template.ps1'), /'https:\/\/pmodados\.coopertec\.com\.br\/'/);
});

test('instalador PowerShell da M1: chave no cofre, sem exit, BOM, sem % ou & nas URLs do az, em dia com o modelo', () => {
  const bruto = fs.readFileSync(path.join(RAIZ, 'deploy-m1.ps1'));
  assert.deepEqual([...bruto.subarray(0, 3)], [0xef, 0xbb, 0xbf]);
  const ps = bruto.toString('utf8').replace(/\r\n/g, '\n');
  assert.ok(ps.includes(ler('src', 'workflow.json').trim()), 'rode automation/m1-aviso-teams/build.sh');
  assert.ok(ps.includes(ler('src', 'main.json').trim()), 'rode automation/m1-aviso-teams/build.sh');
  assert.doesNotMatch(ps, /^\s*exit\b/m);
  assert.match(ps, /keyvault secret show --vault-name \$COFRE -n \$SEGREDO_CHAVE/);
  assert.deepEqual(ps.split('\n').filter((l) => /\baz(Cli)?\b.*--url\s+\S*[%&]/.test(l)), []);
  assert.doesNotMatch(ps, /Write-Host[^\n]*\$CHAVE/, 'a chave nunca é impressa');
});

test('instaladores PowerShell: nenhuma variável difere de outra só por maiúsculas (no PowerShell são a mesma)', () => {
  for (const arq of [path.join(RAIZ, 'deploy-m1.ps1'), path.join(RAIZ, '..', 'm2-intake', 'deploy-m2.ps1')]) {
    const ps = fs.readFileSync(arq, 'utf8')
      .replace(/@'\r?\n[\s\S]*?\r?\n'@/g, '')        // conteúdo embutido (JSON do modelo)
      .split(/\r?\n/).filter((l) => !l.trim().startsWith('#')).join('\n');
    const porMinuscula = new Map();
    for (const m of ps.matchAll(/\$([A-Za-z_]\w*)/g)) {
      const k = m[1].toLowerCase();
      if (!porMinuscula.has(k)) porMinuscula.set(k, new Set());
      porMinuscula.get(k).add(m[1]);
    }
    const colisoes = [...porMinuscula.values()].filter((s) => s.size > 1).map((s) => [...s].join('/'));
    assert.deepEqual(colisoes, [], `${path.basename(arq)}: ${colisoes.join(', ')}`);
  }
});

test('instalador da M1 só considera o gancho em dia com a marca do cofre e marca depois de recriar', () => {
  const ps = ler('src', 'deploy.template.ps1');
  assert.match(ps, /\$marca -eq 'sincronizado'/);
  assert.match(ps, /secret set-attributes --vault-name \$COFRE -n \$SEGREDO_CHAVE --tags hook=sincronizado/);
});
