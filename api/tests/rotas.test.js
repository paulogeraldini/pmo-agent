'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { criarVerificador } = require('../lib/auth');
const { criarRotas } = require('../lib/rotas');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { diaDe } = require('../lib/validacao');
const { TENANT, CLIENT, AGORA, criarEmissor } = require('./ajuda');

const H = 60 * 60 * 1000;

async function preparar({ semArmazenamento = false } = {}) {
  const emissor = await criarEmissor();
  const armazenamento = semArmazenamento ? null : criarArmazenamentoMemoria();
  const rotas = criarRotas({
    armazenamento,
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    agora: () => AGORA,
  });
  const tokenAna = await emissor.emitir();
  const tokenBeto = await emissor.emitir({ oid: 'oid-beto', name: 'Beto Exemplo', preferred_username: 'beto@exemplo.com' });
  const chamar = (method, rota, { token, body, query } = {}) =>
    rotas.tratar({ method, rota, headers: token ? { 'x-pmo-token': token } : {}, body, query });
  return { armazenamento, chamar, tokenAna, tokenBeto, emissor };
}

const movimento = (extra = {}) => ({
  ts: AGORA - 2 * H, id: 101, title: 'Validar regra de tarifa', fromCol: 0, toCol: 1,
  toColName: 'Em Andamento', areaShort: 'Financeiro', assignedTo: 'Ana Exemplo', source: 'manual', ...extra,
});

test('health responde sem login e mostra se o armazenamento está de pé', async () => {
  const { chamar } = await preparar();
  const r = await chamar('GET', 'health');
  assert.equal(r.status, 200);
  assert.deepEqual(r.corpo, { ok: true, armazenamento: true });
  const sem = await preparar({ semArmazenamento: true });
  assert.equal((await sem.chamar('GET', 'health')).status, 503);
});

test('todas as rotas de dados exigem login', async () => {
  const { chamar } = await preparar();
  for (const [m, rota] of [['GET', 'moves'], ['POST', 'moves'], ['GET', 'config'], ['POST', 'config/aliases'], ['PUT', 'config/settings']]) {
    const r = await chamar(m, rota, { body: {} });
    assert.equal(r.status, 401, `${m} ${rota}`);
  }
  const ruim = await chamar('GET', 'moves', { token: 'lixo' });
  assert.equal(ruim.status, 401);
});

test('sem armazenamento configurado a API avisa em vez de quebrar', async () => {
  const { chamar, tokenAna } = await preparar({ semArmazenamento: true });
  assert.equal((await chamar('GET', 'moves', { token: tokenAna })).status, 503);
});

test('grava um movimento e a outra pessoa enxerga o mesmo histórico', async () => {
  const { chamar, tokenAna, tokenBeto } = await preparar();
  const gravou = await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento()] } });
  assert.equal(gravou.status, 200);
  assert.equal(gravou.corpo.aceitos, 1);

  const lista = await chamar('GET', 'moves', { token: tokenBeto });
  assert.equal(lista.status, 200);
  assert.equal(lista.corpo.total, 1);
  assert.equal(lista.corpo.movimentos[0].id, 101);
  assert.equal(lista.corpo.movimentos[0].author, 'Ana Exemplo');
});

test('gravar o mesmo movimento de novo não duplica', async () => {
  const { chamar, tokenAna, tokenBeto } = await preparar();
  await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento()] } });
  await chamar('POST', 'moves', { token: tokenBeto, body: { moves: [movimento({ ts: AGORA - H })] } }); // mesmo dia
  const lista = await chamar('GET', 'moves', { token: tokenAna });
  assert.equal(lista.corpo.total, 1);
});

test("'manual' vence 'devops' para o mesmo item, colunas e dia", async () => {
  const { chamar, tokenAna } = await preparar();
  await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento({ source: 'devops', ts: AGORA - 3 * H })] } });
  await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento({ source: 'manual', ts: AGORA - 2 * H })] } });
  const lista = await chamar('GET', 'moves', { token: tokenAna });
  assert.equal(lista.corpo.total, 1);
  assert.equal(lista.corpo.movimentos[0].source, 'manual');
  // a ordem de chegada não muda o resultado
  const { chamar: c2, tokenAna: t2 } = await preparar();
  await c2('POST', 'moves', { token: t2, body: { moves: [movimento({ source: 'manual' })] } });
  await c2('POST', 'moves', { token: t2, body: { moves: [movimento({ source: 'devops' })] } });
  assert.equal((await c2('GET', 'moves', { token: t2 })).corpo.movimentos[0].source, 'manual');
});

test('o dia é o de Brasília: 23h30 de 10/12 e 00h30 de 11/12 são dias diferentes', async () => {
  const { chamar, tokenAna } = await preparar();
  const antes = Date.parse('2026-12-11T02:30:00Z'); // 23:30 de 10/12 em Brasília
  const depois = Date.parse('2026-12-11T03:30:00Z'); // 00:30 de 11/12 em Brasília
  assert.equal(diaDe(antes), '2026-12-10');
  assert.equal(diaDe(depois), '2026-12-11');
  await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento({ ts: antes }), movimento({ ts: depois })] } });
  assert.equal((await chamar('GET', 'moves', { token: tokenAna })).corpo.total, 2);
});

test('lista só a janela pedida e em ordem de data', async () => {
  const { chamar, tokenAna } = await preparar();
  const dia = 24 * H;
  await chamar('POST', 'moves', {
    token: tokenAna,
    body: { moves: [movimento({ id: 1, ts: AGORA - 100 * dia }), movimento({ id: 2, ts: AGORA - 5 * dia }), movimento({ id: 3, ts: AGORA - 20 * dia })] },
  });
  const tudo = await chamar('GET', 'moves', { token: tokenAna });
  assert.deepEqual(tudo.corpo.movimentos.map((m) => m.id), [1, 3, 2]);
  const curto = await chamar('GET', 'moves', { token: tokenAna, query: { dias: '30' } });
  assert.deepEqual(curto.corpo.movimentos.map((m) => m.id), [3, 2]);
});

test('rejeita movimentos inválidos e informa quais', async () => {
  const { chamar, tokenAna } = await preparar();
  const r = await chamar('POST', 'moves', {
    token: tokenAna,
    body: { moves: [movimento(), movimento({ id: 'abc' }), movimento({ toCol: 9 }), movimento({ source: 'hacker' }), movimento({ ts: AGORA - 900 * 24 * H }), movimento({ ts: AGORA + 5 * 24 * H }), null] },
  });
  assert.equal(r.status, 200);
  assert.equal(r.corpo.aceitos, 1);
  assert.deepEqual(r.corpo.rejeitados.map((x) => x.indice), [1, 2, 3, 4, 5, 6]);
  const tudoInvalido = await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento({ id: -1 })] } });
  assert.equal(tudoInvalido.status, 400);
});

test('limites da chamada e corpo mal formado', async () => {
  const { chamar, tokenAna } = await preparar();
  assert.equal((await chamar('POST', 'moves', { token: tokenAna, body: { moves: [] } })).status, 400);
  assert.equal((await chamar('POST', 'moves', { token: tokenAna, body: { moves: 'x' } })).status, 400);
  assert.equal((await chamar('POST', 'moves', { token: tokenAna })).status, 400);
  const muitos = Array.from({ length: 201 }, (_, i) => movimento({ id: i + 1 }));
  assert.equal((await chamar('POST', 'moves', { token: tokenAna, body: { moves: muitos } })).status, 413);
  const duzentos = Array.from({ length: 200 }, (_, i) => movimento({ id: i + 1 }));
  assert.equal((await chamar('POST', 'moves', { token: tokenAna, body: { moves: duzentos } })).corpo.aceitos, 200);
});

test('texto vindo do cliente é limpo e limitado antes de gravar', async () => {
  const { chamar, tokenAna, armazenamento } = await preparar();
  await chamar('POST', 'moves', {
    token: tokenAna,
    body: { moves: [movimento({ title: 'a'.repeat(1000) + '\u0000\n', assignedTo: '<img src=x onerror=alert(1)>', rawNewState: 'campo extra' })] },
  });
  const [linha] = [...armazenamento._movimentos.values()];
  assert.equal(linha.title.length, 300);
  assert.equal(linha.assignedTo, '<img src=x onerror=alert(1)>'); // guardado como texto; o board escapa ao exibir (S1)
  assert.equal('rawNewState' in linha, false);
});

test('não existe como apagar o histórico por esta API', async () => {
  const { chamar, tokenAna } = await preparar();
  await chamar('POST', 'moves', { token: tokenAna, body: { moves: [movimento()] } });
  const r = await chamar('DELETE', 'moves', { token: tokenAna });
  assert.equal(r.status, 405);
  assert.match(r.corpo.erro, /não pode ser apagado/);
  assert.equal((await chamar('GET', 'moves', { token: tokenAna })).corpo.total, 1);
  assert.equal((await chamar('PUT', 'moves', { token: tokenAna, body: {} })).status, 405);
});

test('apelidos: cadastra, remove e mantém o que as duas pessoas fizeram', async () => {
  const { chamar, tokenAna, tokenBeto } = await preparar();
  await chamar('POST', 'config/aliases', { token: tokenAna, body: { set: { Paulo: 'paulo@exemplo.com' } } });
  await chamar('POST', 'config/aliases', { token: tokenBeto, body: { set: { Gabriel: 'gabriel@exemplo.com' } } });
  let c = await chamar('GET', 'config', { token: tokenAna });
  assert.deepEqual(c.corpo.apelidos, { Paulo: 'paulo@exemplo.com', Gabriel: 'gabriel@exemplo.com' });
  await chamar('POST', 'config/aliases', { token: tokenAna, body: { remove: ['Paulo'] } });
  c = await chamar('GET', 'config', { token: tokenBeto });
  assert.deepEqual(c.corpo.apelidos, { Gabriel: 'gabriel@exemplo.com' });
});

test('apelidos: alterações simultâneas não se perdem', async () => {
  const { chamar, tokenAna } = await preparar();
  await Promise.all(
    Array.from({ length: 20 }, (_, i) => chamar('POST', 'config/aliases', { token: tokenAna, body: { set: { [`pessoa${i}`]: `p${i}@exemplo.com` } } }))
  );
  const c = await chamar('GET', 'config', { token: tokenAna });
  assert.equal(Object.keys(c.corpo.apelidos).length, 20);
});

test('apelidos: valida nome, e-mail e nomes perigosos', async () => {
  const { chamar, tokenAna } = await preparar();
  const casos = [
    { set: { Paulo: 'sem-arroba' } },
    { set: { '': 'a@b.com' } },
    { set: { __proto__x: 'a@b.com', constructor: 'a@b.com' } },
    { set: ['a@b.com'] },
    { remove: 'Paulo' },
    {},
  ];
  for (const body of casos) assert.equal((await chamar('POST', 'config/aliases', { token: tokenAna, body })).status, 400, JSON.stringify(body));
  const proto = await chamar('POST', 'config/aliases', { token: tokenAna, body: JSON.parse('{"set":{"__proto__":"a@b.com"}}') });
  assert.equal(proto.status, 400);
  assert.equal(({}).polluted, undefined);
});

test('regras do board: padrão, edição e validação', async () => {
  const { chamar, tokenAna, tokenBeto } = await preparar();
  const padrao = await chamar('GET', 'config', { token: tokenAna });
  assert.deepEqual(padrao.corpo.regras, { wipLimits: [0, 5, 3, 2, 0], staleWarnDays: 3, staleDangerDays: 7 });

  const nova = { wipLimits: [0, 4, 2, 2, 0], staleWarnDays: 2, staleDangerDays: 5 };
  assert.equal((await chamar('PUT', 'config/settings', { token: tokenAna, body: nova })).status, 200);
  assert.deepEqual((await chamar('GET', 'config', { token: tokenBeto })).corpo.regras, nova);

  for (const ruim of [
    { ...nova, wipLimits: [1, 2, 3] },
    { ...nova, wipLimits: [0, 4, 2, 2, 99] },
    { ...nova, wipLimits: [0, 4, 2, 2, 'x'] },
    { ...nova, staleDangerDays: 2 },
    { ...nova, staleWarnDays: 0 },
    {},
  ]) assert.equal((await chamar('PUT', 'config/settings', { token: tokenAna, body: ruim })).status, 400, JSON.stringify(ruim));
  assert.deepEqual((await chamar('GET', 'config', { token: tokenAna })).corpo.regras, nova);
});

test('rota desconhecida e método errado', async () => {
  const { chamar, tokenAna } = await preparar();
  assert.equal((await chamar('GET', 'nada', { token: tokenAna })).status, 404);
  const r = await chamar('GET', 'config/aliases', { token: tokenAna });
  assert.equal(r.status, 405);
  assert.equal(r.headers.Allow, 'POST');
});

test('erro do armazenamento vira resposta 500 sem vazar detalhe', async () => {
  const emissor = await criarEmissor();
  const logs = [];
  const rotas = criarRotas({
    armazenamento: {
      ping: async () => { throw new Error('segredo-interno'); },
      listarMovimentos: async () => { throw new Error('conexao=AccountKey=segredo'); },
    },
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    agora: () => AGORA,
    log: (o) => logs.push(o),
  });
  const token = await emissor.emitir();
  const r = await rotas.tratar({ method: 'GET', rota: 'moves', headers: { 'x-pmo-token': token } });
  assert.equal(r.status, 500);
  assert.equal(JSON.stringify(r.corpo).includes('segredo'), false);
  const h = await rotas.tratar({ method: 'GET', rota: 'health' });
  assert.equal(h.status, 503);
  assert.equal(JSON.stringify(h.corpo).includes('segredo'), false);
});

test('o token nunca aparece no log', async () => {
  const emissor = await criarEmissor();
  const logs = [];
  const rotas = criarRotas({
    armazenamento: criarArmazenamentoMemoria(),
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    agora: () => AGORA,
    log: (o) => logs.push(JSON.stringify(o)),
  });
  const token = await emissor.emitir({ aud: 'api://outra' });
  const r = await rotas.tratar({ method: 'GET', rota: 'moves', headers: { 'x-pmo-token': token } });
  assert.equal(r.status, 401);
  assert.ok(logs.length > 0);
  assert.equal(logs.join('').includes(token), false);
});
