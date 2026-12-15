'use strict';
// F5: o card de alerta resolvido não pode repetir o texto de falha (confundiu na M2, 15/12) e mostra horário de Brasília.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const wf = JSON.parse(fs.readFileSync(path.join(__dirname, '..', '..', 'infra', 'observabilidade', 'alerta-teams.workflow.json'), 'utf8'));
const corpo = wf.actions.Card.inputs.body;

test('card resolvido troca título e descrição por uma mensagem de resolvido', () => {
  assert.match(corpo[1].text, /Resolvido: /);
  assert.match(corpo[2].text, /Resolved'\), 'O problema que disparou este alerta parou de acontecer/);
});

test('horários do card em horário de Brasília', () => {
  const fatos = corpo[3].facts;
  for (const titulo of ['Disparou em', 'Resolvido em']) {
    const f = fatos.find((x) => x.title === titulo);
    assert.ok(f, titulo);
    assert.match(f.value, /convertFromUtc\(.*'E\. South America Standard Time'/);
  }
  assert.ok(wf.actions.Dados.inputs.resolvido.includes('resolvedDateTime'));
});
