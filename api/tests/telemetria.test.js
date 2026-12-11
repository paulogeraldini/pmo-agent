'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { criarVerificador } = require('../lib/auth');
const { criarRotas } = require('../lib/rotas');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { validarTelemetria, limpar } = require('../lib/telemetria');
const { TENANT, CLIENT, AGORA, criarEmissor } = require('./ajuda');

async function preparar({ semArmazenamento = false } = {}) {
  const emissor = await criarEmissor();
  const logs = [];
  let relogio = AGORA;
  const rotas = criarRotas({
    armazenamento: semArmazenamento ? null : criarArmazenamentoMemoria(),
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    agora: () => relogio,
    log: (o) => logs.push(o),
  });
  const token = await emissor.emitir();
  const chamar = (method, rota, { body, semToken } = {}) =>
    rotas.tratar({ method, rota, headers: semToken ? {} : { 'x-pmo-token': token }, body });
  return { chamar, logs, avancar: (ms) => { relogio += ms; } };
}

test('telemetria: exige login', async () => {
  const { chamar, logs } = await preparar();
  const r = await chamar('POST', 'telemetria', { semToken: true, body: { eventos: [{ mensagem: 'x' }] } });
  assert.equal(r.status, 401);
  assert.equal(logs.length, 0);
});

test('telemetria: registra o erro da interface como erro, sem o id do usuário em texto livre', async () => {
  const { chamar, logs } = await preparar();
  const r = await chamar('POST', 'telemetria', {
    body: { eventos: [{ tipo: 'erro', mensagem: 'Cannot read properties of undefined', origem: 'https://pmodados.coopertec.com.br/', pilha: 'at x (index.html:10:5)', versao: 'abc1234' }] },
  });
  assert.equal(r.status, 200);
  assert.deepEqual(r.corpo, { aceitos: 1 });
  assert.equal(logs.length, 1);
  assert.equal(logs[0].nivel, 'erro');
  assert.equal(logs[0].evento, 'interface-erro');
  assert.equal(logs[0].tipo, 'erro');
  assert.equal(logs[0].usuario, 'oid-ana');
  assert.equal(logs[0].mensagem, 'Cannot read properties of undefined');
});

test('telemetria: funciona mesmo sem armazenamento (o erro pode ser justamente esse)', async () => {
  const { chamar } = await preparar({ semArmazenamento: true });
  const r = await chamar('POST', 'telemetria', { body: { eventos: [{ mensagem: 'falha ao sincronizar' }] } });
  assert.equal(r.status, 200);
});

test('telemetria: apaga token, e-mail, CPF e segredo de URL antes de registrar', async () => {
  const { chamar, logs } = await preparar();
  const jwt = 'eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJlMTIz';
  await chamar('POST', 'telemetria', {
    body: { eventos: [{
      mensagem: `falhou para ana@coopertec.com.br com CPF 123.456.789-09 e 12345678909 usando ${jwt}`,
      origem: 'https://x/?token=abc123&code=zzz',
      pilha: 'Authorization: Bearer abc.def-123',
    }] },
  });
  const e = logs[0];
  const tudo = JSON.stringify(e);
  assert.ok(!tudo.includes('ana@coopertec.com.br'), 'e-mail vazou');
  assert.ok(!tudo.includes('123.456.789-09') && !tudo.includes('12345678909'), 'CPF vazou');
  assert.ok(!tudo.includes('eyJ'), 'token vazou');
  assert.ok(!tudo.includes('abc123') && !tudo.includes('zzz'), 'segredo da URL vazou');
  assert.ok(!tudo.includes('abc.def-123'), 'Bearer vazou');
  assert.match(e.mensagem, /\[e-mail\]/);
  assert.match(e.mensagem, /\[cpf\]/);
});

test('telemetria: limita tamanho e quantidade e rejeita lixo', async () => {
  const { chamar, logs } = await preparar();
  const longo = 'a'.repeat(5000);
  await chamar('POST', 'telemetria', { body: { eventos: [{ mensagem: longo, pilha: longo, origem: longo, versao: longo, tipo: 'qualquer' }] } });
  assert.equal(logs[0].mensagem.length, 300);
  assert.equal(logs[0].pilha.length, 800);
  assert.equal(logs[0].origem.length, 200);
  assert.equal(logs[0].versao.length, 40);
  assert.equal(logs[0].tipo, 'erro');
  const muitos = Array.from({ length: 11 }, () => ({ mensagem: 'x' }));
  assert.equal((await chamar('POST', 'telemetria', { body: { eventos: muitos } })).status, 400);
  assert.equal((await chamar('POST', 'telemetria', { body: {} })).status, 400);
  assert.equal((await chamar('POST', 'telemetria', { body: { eventos: [null, 5, { mensagem: '   ' }] } })).status, 400);
  assert.equal((await chamar('GET', 'telemetria')).status, 405);
});

test('validarTelemetria e limpar: casos de borda', () => {
  assert.equal(validarTelemetria(undefined).ok, false);
  assert.equal(limpar(undefined, 10), '');
  assert.equal(limpar('linha1\nlinha2\u0000', 50), 'linha1 linha2');
});

test('diagnóstico: devolve 500 de propósito, registra o erro e limita a 1 teste por minuto', async () => {
  const { chamar, logs, avancar } = await preparar();
  const r = await chamar('POST', 'diagnostico');
  assert.equal(r.status, 500);
  assert.equal(logs[0].evento, 'teste-de-alerta');
  assert.equal(logs[0].nivel, 'erro');
  assert.equal((await chamar('POST', 'diagnostico')).status, 429);
  avancar(61000);
  assert.equal((await chamar('POST', 'diagnostico')).status, 500);
  assert.equal((await chamar('POST', 'diagnostico', { semToken: true })).status, 401);
  assert.equal((await chamar('GET', 'diagnostico')).status, 405);
});

test('erro interno e saúde com falha são registrados como erro', async () => {
  const emissor = await criarEmissor();
  const logs = [];
  const armazenamento = {
    ping: async () => { throw new Error('storage fora'); },
    listarMovimentos: async () => { throw new Error('boom'); },
  };
  const rotas = criarRotas({
    armazenamento,
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    agora: () => AGORA,
    log: (o) => logs.push(o),
  });
  const token = await emissor.emitir();
  assert.equal((await rotas.tratar({ method: 'GET', rota: 'health' })).status, 503);
  assert.equal((await rotas.tratar({ method: 'GET', rota: 'moves', headers: { 'x-pmo-token': token }, query: {} })).status, 500);
  assert.deepEqual(logs.map((l) => [l.evento, l.nivel]), [['health-falhou', 'erro'], ['erro-interno', 'erro']]);
});
