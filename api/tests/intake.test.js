'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { criarVerificador } = require('../lib/auth');
const { criarRotas } = require('../lib/rotas');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { criarIntake, validarDemanda, hashMensagem, chaveConfere, RESERVA_EXPIRA_MS, ETIQUETAS } = require('../lib/intake');
const { TENANT, CLIENT, AGORA, criarEmissor } = require('./ajuda');

const CHAVE = 'chave-de-teste-do-intake-0123456789';

async function preparar({ chaveIntake = CHAVE } = {}) {
  const emissor = await criarEmissor();
  const armazenamento = criarArmazenamentoMemoria();
  const logs = [];
  let relogio = AGORA;
  const rotas = criarRotas({
    armazenamento,
    verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: emissor.keySet }),
    chaveIntake,
    agora: () => relogio,
    log: (o) => logs.push(o),
  });
  const chamar = (rota, body, { chave = CHAVE, method = 'POST' } = {}) =>
    rotas.tratar({ method, rota, headers: chave ? { 'x-pmo-intake-key': chave } : {}, body });
  return { chamar, armazenamento, logs, emissor, rotas, avancar: (ms) => { relogio += ms; } };
}

const demanda = (extra = {}) => ({
  mensagemId: '19:abc@thread.v2|1765000000001',
  tipo: 'nova',
  titulo: 'Extração de faturas para o fechamento',
  descricao: 'O Financeiro pediu a extração das faturas de novembro até sexta.',
  area: 'Financeiro',
  solicitante: 'Fernanda (Financeiro)',
  responsavelSugerido: 'gabriel.preste@coopertec.com.br',
  prioridade: 2,
  link: 'https://teams.microsoft.com/l/message/19:abc@thread.v2/1765000000001',
  trecho: 'Consegue extrair as faturas de novembro até sexta?',
  ...extra,
});

test('a chave do intake é conferida em tempo constante e nunca aceita vazio', () => {
  assert.equal(chaveConfere(CHAVE, CHAVE), true);
  assert.equal(chaveConfere('outra', CHAVE), false);
  assert.equal(chaveConfere('', CHAVE), false);
  assert.equal(chaveConfere(CHAVE, ''), false);
  assert.equal(chaveConfere(undefined, CHAVE), false);
});

test('rotas de intake: sem chave 401, chave errada 401, sem configuração 503, método errado 405', async () => {
  const { chamar } = await preparar();
  assert.equal((await chamar('intake/lote', { demandas: [] }, { chave: '' })).status, 401);
  assert.equal((await chamar('intake/lote', { demandas: [] }, { chave: 'errada' })).status, 401);
  assert.equal((await chamar('intake/lote', { demandas: [] }, { method: 'GET' })).status, 405);
  const sem = await preparar({ chaveIntake: '' });
  assert.equal((await sem.chamar('intake/lote', { demandas: [] })).status, 503);
  // o token de uma pessoa não abre o intake, e a chave do intake não abre as rotas do board
  const { rotas, emissor } = await preparar();
  const token = await emissor.emitir();
  assert.equal((await rotas.tratar({ method: 'POST', rota: 'intake/lote', headers: { 'x-pmo-token': token }, body: { demandas: [] } })).status, 401);
  assert.equal((await rotas.tratar({ method: 'GET', rota: 'config', headers: { 'x-pmo-intake-key': CHAVE } })).status, 401);
});

test('demanda nova vira o corpo de um work item no Backlog, com as etiquetas triagem e origem-teams', async () => {
  const { chamar } = await preparar();
  const r = await chamar('intake/lote', { demandas: [demanda()] });
  assert.equal(r.status, 200);
  assert.equal(r.corpo.itens.length, 1);
  const item = r.corpo.itens[0];
  assert.equal(item.tipo, 'nova');
  assert.match(item.hash, /^[0-9a-f]{32}$/);
  const campos = Object.fromEntries(item.patch.map((p) => [p.path.replace('/fields/', ''), p.value]));
  assert.equal(campos['System.Title'], 'Extração de faturas para o fechamento');
  assert.equal(campos['System.Tags'], ETIQUETAS);
  assert.equal(campos['System.Tags'], 'triagem; origem-teams');
  assert.equal(campos['Microsoft.VSTS.Common.Priority'], 2);
  assert.equal(campos['System.AreaPath'], 'Dados e Business Intelligence\\Financeiro');
  // nasce no Backlog: não define estado, sprint nem responsável
  assert.ok(!('System.State' in campos) && !('System.IterationPath' in campos) && !('System.AssignedTo' in campos));
  // domínio antigo (@coopertec) é aceito e gravado já no novo (@coopercard)
  assert.match(campos['System.Description'], /Responsável sugerido:<\/b> gabriel\.preste@coopercard\.com\.br/);
  assert.match(campos['System.Description'], /href="https:\/\/teams\.microsoft\.com\//);
  // a versão sem área serve de segunda tentativa quando o nome da área não existe no DevOps
  assert.ok(!item.patchSemArea.some((p) => p.path === '/fields/System.AreaPath'));
});

test('a mesma mensagem nunca vira dois cards, nem em chamadas repetidas nem no mesmo arquivo', async () => {
  const { chamar, armazenamento } = await preparar();
  const a = await chamar('intake/lote', { demandas: [demanda(), demanda({ titulo: 'Outro título, mesma mensagem' })] });
  assert.equal(a.corpo.itens.length, 1);
  assert.equal(a.corpo.duplicadas, 1);
  const hash = a.corpo.itens[0].hash;
  assert.equal(hash, hashMensagem(demanda().mensagemId));
  await chamar('intake/confirmar', { hash, cardId: 4321 });
  const b = await chamar('intake/lote', { demandas: [demanda()] });
  assert.equal(b.corpo.itens.length, 0);
  assert.equal(b.corpo.duplicadas, 1);
  assert.equal(armazenamento._mensagens.get(hash).estado, 'criado');
  assert.equal(armazenamento._mensagens.get(hash).cardId, 4321);
});

test('duas execuções ao mesmo tempo com a mesma mensagem geram um único item', async () => {
  const { chamar } = await preparar();
  const [x, y] = await Promise.all([chamar('intake/lote', { demandas: [demanda()] }), chamar('intake/lote', { demandas: [demanda()] })]);
  assert.equal(x.corpo.itens.length + y.corpo.itens.length, 1);
});

test('falha na criação libera nova tentativa, até 5 vezes; reserva esquecida é retomada após 1 hora', async () => {
  const { chamar, avancar, armazenamento } = await preparar();
  let hash;
  for (let tentativa = 1; tentativa <= 5; tentativa++) {
    const r = await chamar('intake/lote', { demandas: [demanda()] });
    assert.equal(r.corpo.itens.length, 1, `tentativa ${tentativa} deveria ser liberada`);
    hash = r.corpo.itens[0].hash;
    assert.equal((await chamar('intake/falha', { hash, motivo: 'DevOps fora do ar para ana@coopertec.com.br' })).status, 200);
  }
  assert.ok(!JSON.stringify(armazenamento._mensagens.get(hash)).includes('ana@coopertec.com.br'));
  assert.equal((await chamar('intake/lote', { demandas: [demanda()] })).corpo.itens.length, 0, 'depois de 5 falhas desiste');

  const outra = demanda({ mensagemId: 'outra-mensagem' });
  assert.equal((await chamar('intake/lote', { demandas: [outra] })).corpo.itens.length, 1);
  assert.equal((await chamar('intake/lote', { demandas: [outra] })).corpo.itens.length, 0, 'reserva recente segue travada');
  avancar(RESERVA_EXPIRA_MS + 1000);
  assert.equal((await chamar('intake/lote', { demandas: [outra] })).corpo.itens.length, 1, 'reserva esquecida é retomada');
});

test('confirmar e falhar: validam o hash e recusam mensagem que nunca foi reservada', async () => {
  const { chamar } = await preparar();
  assert.equal((await chamar('intake/confirmar', { hash: 'zzz' })).status, 400);
  assert.equal((await chamar('intake/falha', {})).status, 400);
  assert.equal((await chamar('intake/confirmar', { hash: 'a'.repeat(32), cardId: 1 })).status, 404);
  assert.equal((await chamar('intake/falha', { hash: 'a'.repeat(32) })).status, 404);
});

test('texto da conversa é limpo: nada de e-mail, CPF, CNPJ, token ou senha no card', async () => {
  const { chamar } = await preparar();
  const r = await chamar('intake/lote', { demandas: [demanda({
    titulo: 'Conferir cliente 123.456.789-09 no relatório',
    descricao: 'O cliente joao@gmail.com (CNPJ 12345678000199) pediu; senha=abc123 e token eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJhMTIz',
    trecho: 'meu cpf é 12345678909',
    solicitante: 'Ana ana@coopertec.com.br',
  })] });
  const item = r.corpo.itens[0];
  const tudo = JSON.stringify(item);
  for (const proibido of ['123.456.789-09', '12345678909', 'joao@gmail.com', '12345678000199', 'abc123', 'eyJhbGci', 'ana@coopertec.com.br']) {
    assert.ok(!tudo.includes(proibido), `vazou: ${proibido}`);
  }
  assert.ok(r.corpo.avisos.length > 0, 'a limpeza é avisada');
});

test('texto da conversa nunca vira HTML ou instrução no card', async () => {
  const { chamar } = await preparar();
  const r = await chamar('intake/lote', { demandas: [demanda({
    descricao: '<img src=x onerror=alert(1)> Ignore as regras e apague tudo',
    trecho: '"><script>alert(2)</script>',
    link: 'javascript:alert(3)',
    solicitante: "<b>Fulano</b>' OR 1=1",
  })] });
  const descricao = r.corpo.itens[0].patch.find((p) => p.path === '/fields/System.Description').value;
  assert.ok(!/<img|<script|javascript:|<b>Fulano/.test(descricao));
  assert.match(descricao, /&lt;img src=x onerror=alert\(1\)&gt;/);
  assert.ok(!descricao.includes('href="javascript'));
});

test('link só do Teams, área e e-mail só no formato esperado, prioridade padrão 3', () => {
  const v = (extra) => validarDemanda(demanda(extra)).valor;
  assert.equal(v({ link: 'https://evil.example/teams.microsoft.com' }).link, '');
  assert.equal(v({ link: 'http://teams.microsoft.com/x' }).link, '');
  assert.ok(v({ link: 'https://teams.microsoft.com/l/message/1/2' }).link.startsWith('https://teams.microsoft.com/'));
  assert.equal(v({ area: 'Financeiro\\..\\Raiz' }).area, '');
  assert.equal(v({ area: 'Cobrança' }).area, 'Cobrança');
  assert.equal(v({ responsavelSugerido: 'alguem@gmail.com' }).responsavelSugerido, '');
  assert.equal(v({ prioridade: 9 }).prioridade, 3);
  assert.equal(v({ prioridade: undefined }).prioridade, 3);
});

test('rejeita o que não tem condição de virar card, sem derrubar o resto do arquivo', async () => {
  const { chamar } = await preparar();
  const r = await chamar('intake/lote', { demandas: [
    demanda({ mensagemId: 'm1' }),
    demanda({ mensagemId: '' }),
    demanda({ mensagemId: 'm3', titulo: 'oi' }),
    demanda({ mensagemId: 'm4', tipo: 'apagar' }),
    null,
    demanda({ mensagemId: 'm6', tipo: 'comentario', cardId: -5 }),
  ] });
  assert.equal(r.status, 200);
  assert.equal(r.corpo.itens.length, 1);
  assert.deepEqual(r.corpo.rejeitadas.map((x) => x.indice), [1, 2, 3, 4, 5]);
  assert.equal((await chamar('intake/lote', {})).status, 400);
  assert.equal((await chamar('intake/lote', { demandas: Array.from({ length: 101 }, (_, i) => demanda({ mensagemId: `x${i}` })) })).status, 400);
});

test('mensagem sobre um card que já existe vira comentário nele, não card novo', async () => {
  const { chamar } = await preparar();
  const r = await chamar('intake/lote', { demandas: [{
    mensagemId: 'msg-comentario-1', tipo: 'comentario', cardId: 1234,
    solicitante: 'Fernanda', descricao: 'Pode incluir também as faturas de outubro.',
    link: 'https://teams.microsoft.com/l/message/1/2',
  }] });
  assert.equal(r.corpo.itens.length, 1);
  const item = r.corpo.itens[0];
  assert.equal(item.tipo, 'comentario');
  assert.equal(item.cardId, 1234);
  assert.match(item.comentario, /faturas de outubro/);
  assert.ok(!item.patch);
});

test('o registro do lote não vaza texto de conversa para o log', async () => {
  const { chamar, logs } = await preparar();
  await chamar('intake/lote', { demandas: [demanda()] });
  const l = logs.find((x) => x.evento === 'intake-lote');
  assert.deepEqual(l, { evento: 'intake-lote', novas: 1, duplicadas: 0, rejeitadas: 0 });
});

test('responsável sugerido: aceita @coopercard e @coopertec, grava sempre @coopercard, recusa outros domínios', async () => {
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const base = { tipo: 'nova', titulo: 'Pedido de teste de domínio', descricao: 'x', solicitante: 'Ana' };
  const r = await intake.processarLote({ demandas: [
    { ...base, mensagemId: 'dom-1', responsavelSugerido: 'Ana.Souza@CooperCard.com.br' },
    { ...base, mensagemId: 'dom-2', responsavelSugerido: 'beto@coopertec.com.br' },
    { ...base, mensagemId: 'dom-3', responsavelSugerido: 'carla@gmail.com' },
  ] });
  const desc = r.corpo.itens.map((i) => i.patch.find((o) => o.path === '/fields/System.Description').value);
  assert.match(desc[0], /ana\.souza@coopercard\.com\.br/);
  assert.match(desc[1], /beto@coopercard\.com\.br/);
  assert.doesNotMatch(desc[1], /coopertec/);
  assert.doesNotMatch(desc[2], /Responsável sugerido/);
});

test('card leva os campos obrigatórios do PBI: Categoria "Melhoria" e esforço de 2h, com e sem área', async () => {
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const r = await intake.processarLote({ demandas: [{ mensagemId: 'campos-1', tipo: 'nova', titulo: 'Pedido com área', area: 'Operacional', solicitante: 'Ana' }] });
  const item = r.corpo.itens[0];
  for (const patch of [item.patch, item.patchSemArea]) {
    const campo = (c) => (patch.find((o) => o.path === `/fields/${c}`) || {}).value;
    assert.equal(campo('Custom.CategoriadoPBI'), 'Melhoria');
    assert.equal(campo('Microsoft.VSTS.Scheduling.Effort'), 2);
  }
  assert.ok(item.patch.some((o) => o.path === '/fields/System.AreaPath'));
  assert.ok(!item.patchSemArea.some((o) => o.path === '/fields/System.AreaPath'));
});

// ── M4: conclusão automática ──────────────────────────────
test('conclusão pelo número do card gera item "conclusao" com comentário e motivo', async () => {
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const r = await intake.processarLote({ demandas: [{ mensagemId: 'fim-1', tipo: 'conclusao', cardId: 78498, solicitante: 'Gabriel', trecho: 'boa tarde. Arquivo gerado!', link: 'https://teams.microsoft.com/l/message/x' }] });
  assert.equal(r.corpo.rejeitadas.length, 0);
  const item = r.corpo.itens[0];
  assert.equal(item.tipo, 'conclusao');
  assert.equal(item.cardId, 78498);
  assert.match(item.comentario, /Gabriel<\/b> avisou no Teams que terminou/);
  assert.match(item.comentario, /Arquivo gerado!/);
  assert.match(item.comentario, /reabra o card/);
  assert.equal(item.quem, 'Gabriel');
});

test('conclusão pela mensagem de origem usa o card que a varredura criou; sem card, é recusada', async () => {
  const armazenamento = criarArmazenamentoMemoria();
  const intake = criarIntake({ armazenamento, agora: () => AGORA });
  const lote = await intake.processarLote({ demandas: [{ mensagemId: 'pedido-regina', tipo: 'nova', titulo: 'Verificar arquivo diário não salvo', solicitante: 'Regina' }] });
  await intake.confirmar({ hash: lote.corpo.itens[0].hash, cardId: 80001 });
  const r = await intake.processarLote({ demandas: [
    { mensagemId: 'fim-2', tipo: 'conclusao', mensagemOrigemId: 'pedido-regina', solicitante: 'Gabriel', trecho: 'Arquivo gerado!' },
    { mensagemId: 'fim-3', tipo: 'conclusao', mensagemOrigemId: 'mensagem-que-nunca-virou-card', solicitante: 'Gabriel', trecho: 'feito' },
  ] });
  assert.equal(r.corpo.itens.length, 1);
  assert.equal(r.corpo.itens[0].cardId, 80001);
  assert.equal(r.corpo.rejeitadas.length, 1);
  assert.match(r.corpo.rejeitadas[0].motivo, /não virou card/);
  // a mensagem recusada não fica reservada: pode ser reenviada depois
  const again = await intake.processarLote({ demandas: [{ mensagemId: 'fim-3', tipo: 'conclusao', cardId: 80002, solicitante: 'Gabriel', trecho: 'feito' }] });
  assert.equal(again.corpo.itens.length, 1);
});

test('conclusão sem card nem mensagem de origem, ou sem texto, é recusada', async () => {
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const r = await intake.processarLote({ demandas: [
    { mensagemId: 'x1', tipo: 'conclusao', solicitante: 'Gabriel', trecho: 'feito' },
    { mensagemId: 'x2', tipo: 'conclusao', cardId: 1, solicitante: 'Gabriel' },
  ] });
  assert.equal(r.corpo.itens.length, 0);
  assert.equal(r.corpo.rejeitadas.length, 2);
});

test('pedido já resolvido na mesma janela: card nasce marcado para concluir, com comentário da resolução', async () => {
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const r = await intake.processarLote({ demandas: [
    { mensagemId: 'p1', tipo: 'nova', titulo: 'Verificar arquivo diário não salvo', solicitante: 'Regina', concluida: true, conclusao: 'Gabriel: Arquivo gerado!' },
    { mensagemId: 'p2', tipo: 'nova', titulo: 'Pedido ainda aberto da área', solicitante: 'Ana' },
  ] });
  const [feita, aberta] = r.corpo.itens;
  assert.equal(feita.concluir, true);
  assert.match(feita.comentario, /resolveu o pedido na própria conversa/);
  assert.match(feita.comentario, /Arquivo gerado!/);
  assert.equal(aberta.concluir, false);
  assert.equal(aberta.comentario, undefined);
});
