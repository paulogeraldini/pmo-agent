'use strict';
// M2: o que o Claude grava (contrato do prompt) precisa ser aceito pela API, e a Logic App e o script
// de instalação precisam estar coerentes com as rotas. Evita que um dos lados mude sozinho.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { criarIntake } = require('../lib/intake');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { AGORA } = require('./ajuda');

const RAIZ = path.join(__dirname, '..', '..', 'automation', 'm2-intake');
const ler = (...p) => fs.readFileSync(path.join(RAIZ, ...p), 'utf8');

function exemploDoPrompt() {
  const md = ler('prompt-tarefa-agendada.md');
  const m = md.match(/```json\n([\s\S]*?)\n```/);
  assert.ok(m, 'o prompt precisa trazer o exemplo do contrato em JSON');
  return JSON.parse(m[1]);
}

test('o exemplo do prompt é aceito pela API (nada rejeitado)', async () => {
  const arquivo = exemploDoPrompt();
  assert.equal(arquivo.versao, 1);
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const { status, corpo: r } = await intake.processarLote({ demandas: arquivo.demandas });
  assert.equal(status, 200);
  assert.equal(r.rejeitadas.length, 0, JSON.stringify(r.rejeitadas));
  assert.equal(r.itens.length, 1);
  assert.equal(r.itens[0].patch.some((o) => o.path === '/fields/System.Tags' && /triagem/.test(o.value) && /origem-teams/.test(o.value)), true);
});

test('o prompt e o fontes.md estão em sincronia (build.sh rodado)', () => {
  const fontes = ler('src', 'fontes.md').trim();
  assert.ok(ler('prompt-tarefa-agendada.md').includes(fontes), 'rode automation/m2-intake/build.sh');
  assert.ok(ler('prompt-tarefa-agendada.md').includes('nunca responda, reaja'), 'regra de somente leitura presente');
});

test('o fontes.md não carrega e-mail, e sim as conversas do Teams', () => {
  const fontes = ler('src', 'fontes.md');
  assert.match(fontes, /Gerência Dados e BI/);
  assert.doesNotMatch(fontes, /## E-mails/);
});

test('o script de instalação embute a Logic App e o Bicep atuais', () => {
  const sh = ler('deploy-m2.sh');
  assert.ok(sh.includes(ler('src', 'workflow.json').trim()), 'deploy-m2.sh desatualizado: rode build.sh');
  assert.ok(sh.includes(ler('src', 'main.bicep').trim()), 'deploy-m2.sh desatualizado: rode build.sh');
  assert.doesNotMatch(sh, /@@/);
});

test('a Logic App usa só rotas e cabeçalhos que a API tem, e nunca apaga', () => {
  const wf = ler('src', 'workflow.json');
  for (const rota of ['intake/lote', 'intake/confirmar', 'intake/falha']) assert.ok(wf.includes(rota), rota);
  assert.ok(wf.includes('X-Pmo-Intake-Key'));
  assert.doesNotMatch(wf, /"method":\s*"(DELETE|PUT)"/i);
  const def = JSON.parse(wf);
  const nomes = [];
  (function varrer(a) { for (const [n, v] of Object.entries(a || {})) { nomes.push(n); varrer(v.actions); varrer(v.else && v.else.actions); Object.values(v.cases || {}).forEach((c) => varrer(c.actions)); varrer(v.default && v.default.actions); } })(def.actions);
  for (const esperado of ['Criar_card', 'Criar_card_sem_area', 'Comentar_no_card', 'Confirmar', 'Registrar_falha', 'Conferir_falhas']) {
    assert.ok(nomes.includes(esperado), `falta a ação ${esperado}`);
  }
});

test('a chave da Logic App é parâmetro seguro (não vai em texto no arquivo)', () => {
  const def = JSON.parse(ler('src', 'workflow.json'));
  assert.equal(def.parameters.intakeKey.type, 'SecureString');
  assert.doesNotMatch(ler('src', 'workflow.json'), /[0-9a-f]{48,}/);
});

test('a Logic App lê o site SharePoint da equipe (não o OneDrive pessoal)', () => {
  const wf = ler('src', 'workflow.json');
  assert.ok(wf.includes("['sharepointonline']"));
  assert.doesNotMatch(wf, /onedrive/i);
  assert.match(ler('src', 'main.bicep'), /sites\/CooperTec-DadoseBI/);
  assert.match(ler('prompt-tarefa-agendada.md'), /CooperTec-DadoseBI/);
});
