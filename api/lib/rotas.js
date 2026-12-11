'use strict';
// Rotas da API do PMO Agent (S2). Funções puras: recebem a requisição já normalizada e devolvem
// { status, corpo }. O que é Azure (Table Storage, validação do token) entra por injeção,
// o que permite testar tudo sem Azure.

const { extrairToken } = require('./auth');
const { validarTelemetria } = require('./telemetria');
const { criarIntake, chaveConfere } = require('./intake');
const {
  MS_DIA, MAX_MOVIMENTOS_POR_CHAMADA, CONFIG_PADRAO,
  diaDe, chaveMovimento, validarMovimento, validarApelidos, validarRegras,
} = require('./validacao');

const MAX_APELIDOS = 200;
const DIAS_PADRAO = 180;

const resposta = (status, corpo, extra = {}) => ({ status, corpo, ...extra });
const erro = (status, mensagem, extra) => resposta(status, { erro: mensagem }, extra);

const particaoDe = (ts) => `m-${diaDe(ts).slice(0, 7)}`;

function criarRotas({ armazenamento, verificar, chaveIntake = '', agora = () => Date.now(), log = () => {} }) {
  async function autenticar(headers) {
    const token = extrairToken(headers);
    if (!token) return null;
    try {
      return await verificar(token);
    } catch (e) {
      log({ evento: 'token-recusado', motivo: e.code || e.message });
      return null;
    }
  }

  async function listarMovimentos(query) {
    const dias = Math.min(Math.max(parseInt(query.dias, 10) || DIAS_PADRAO, 1), 400);
    const desde = agora() - dias * MS_DIA;
    const linhas = await armazenamento.listarMovimentos({
      particaoDe: particaoDe(desde),
      particaoAte: particaoDe(agora() + MS_DIA),
    });
    // Mesmo movimento no mesmo dia: a origem 'manual' vence a 'devops'.
    const porChave = new Map();
    for (const l of linhas) {
      if (l.ts < desde) continue;
      const m = {
        ts: l.ts, id: l.id, title: l.title, fromCol: l.fromCol, toCol: l.toCol,
        toColName: l.toColName || '', areaShort: l.areaShort || '', assignedTo: l.assignedTo || '',
        source: l.source, author: l.author || '',
      };
      const chave = chaveMovimento(m);
      const atual = porChave.get(chave);
      if (!atual || (atual.source !== 'manual' && m.source === 'manual')) porChave.set(chave, m);
    }
    const movimentos = [...porChave.values()].sort((a, b) => a.ts - b.ts);
    return resposta(200, { movimentos, total: movimentos.length });
  }

  async function gravarMovimentos(corpo, usuario) {
    const lista = corpo && corpo.moves;
    if (!Array.isArray(lista) || !lista.length) return erro(400, 'envie { "moves": [ ... ] } com ao menos um movimento');
    if (lista.length > MAX_MOVIMENTOS_POR_CHAMADA) {
      return erro(413, `no máximo ${MAX_MOVIMENTOS_POR_CHAMADA} movimentos por chamada`);
    }
    const t = agora();
    const entidades = [];
    const rejeitados = [];
    lista.forEach((m, indice) => {
      const v = validarMovimento(m, t);
      if (!v.ok) { rejeitados.push({ indice, motivo: v.motivo }); return; }
      const x = v.valor;
      entidades.push({
        partitionKey: particaoDe(x.ts),
        rowKey: `${chaveMovimento(x)}|${x.source}`,
        ...x,
        author: usuario.nome,
        recordedAt: t,
      });
    });
    if (!entidades.length) return resposta(400, { erro: 'nenhum movimento válido', aceitos: 0, rejeitados });
    await armazenamento.upsertMovimentos(entidades);
    return resposta(200, { aceitos: entidades.length, rejeitados });
  }

  async function lerConfig() {
    const apelidos = (await armazenamento.lerDoc('apelidos')) || {};
    const regras = (await armazenamento.lerDoc('regras')) || CONFIG_PADRAO;
    return resposta(200, { apelidos, regras });
  }

  async function alterarApelidos(corpo) {
    const v = validarApelidos(corpo || {});
    if (!v.ok) return erro(400, v.motivo);
    let estourou = false;
    const apelidos = await armazenamento.atualizarDoc('apelidos', (atual) => {
      const novo = { ...(atual || {}) };
      for (const n of v.valor.remover) delete novo[n];
      Object.assign(novo, v.valor.definir);
      if (Object.keys(novo).length > MAX_APELIDOS) { estourou = true; return atual || {}; }
      return novo;
    });
    if (estourou) return erro(400, `no máximo ${MAX_APELIDOS} apelidos`);
    return resposta(200, { apelidos });
  }

  async function gravarRegras(corpo) {
    const v = validarRegras(corpo);
    if (!v.ok) return erro(400, v.motivo);
    const regras = await armazenamento.atualizarDoc('regras', () => v.valor);
    return resposta(200, { regras });
  }

  // F5: erros da interface viram registro de erro (o Application Insights recebe e o alerta observa).
  async function receberTelemetria(corpo, usuario) {
    const v = validarTelemetria(corpo);
    if (!v.ok) return erro(400, v.motivo);
    for (const e of v.valor) log({ nivel: 'erro', evento: 'interface-erro', usuario: usuario.id, ...e });
    return resposta(200, { aceitos: v.valor.length });
  }

  // F5: o administrador força um erro de servidor para conferir se o alerta chega no grupo do Teams.
  let ultimoTesteDeAlerta = 0;
  async function testarAlerta(_corpo, usuario) {
    const t = agora();
    if (t - ultimoTesteDeAlerta < 60000) return erro(429, 'aguarde 1 minuto entre os testes de alerta');
    ultimoTesteDeAlerta = t;
    log({ nivel: 'erro', evento: 'teste-de-alerta', usuario: usuario.id });
    return erro(500, 'falha provocada de propósito para testar o alerta');
  }

  // M2: a Logic App la-pmo-intake entrega as demandas da varredura do Teams. Autenticação por chave
  // compartilhada (cabeçalho X-Pmo-Intake-Key), pois quem chama é um fluxo, não uma pessoa.
  const intake = armazenamento ? criarIntake({ armazenamento, agora }) : null;
  const viaIntake = (acao) => async (corpo) => {
    const r = await intake[acao](corpo);
    if (acao === 'processarLote') {
      log({ evento: 'intake-lote', novas: r.corpo.itens ? r.corpo.itens.length : 0, duplicadas: r.corpo.duplicadas, rejeitadas: (r.corpo.rejeitadas || []).length });
    }
    return resposta(r.status, r.corpo);
  };

  const TABELA = {
    'intake/lote': { POST: viaIntake('processarLote'), auth: 'intake' },
    'intake/confirmar': { POST: viaIntake('confirmar'), auth: 'intake' },
    'intake/falha': { POST: viaIntake('falhar'), auth: 'intake' },
    'moves': { GET: listarMovimentos, POST: gravarMovimentos },
    'telemetria': { POST: receberTelemetria, semArmazenamento: true },
    'diagnostico': { POST: testarAlerta, semArmazenamento: true },
    'config': { GET: lerConfig },
    'config/aliases': { POST: alterarApelidos },
    'config/settings': { PUT: gravarRegras },
  };

  async function tratar({ method = 'GET', rota = '', headers = {}, query = {}, body }) {
    const metodo = String(method).toUpperCase();
    const caminho = String(rota).replace(/^\/+|\/+$/g, '').replace(/^api\//, '');

    if (caminho === 'health') {
      if (metodo !== 'GET') return erro(405, 'método não permitido', { headers: { Allow: 'GET' } });
      if (!armazenamento) return resposta(503, { ok: false, armazenamento: false });
      try {
        await armazenamento.ping();
        return resposta(200, { ok: true, armazenamento: true });
      } catch (e) {
        log({ nivel: 'erro', evento: 'health-falhou', motivo: e.message });
        return resposta(503, { ok: false, armazenamento: false });
      }
    }

    const metodos = TABELA[caminho];
    if (!metodos) return erro(404, 'rota não encontrada');
    if (!metodos[metodo]) {
      const mensagem = metodo === 'DELETE'
        ? 'o histórico não pode ser apagado por esta API'
        : 'método não permitido';
      return erro(405, mensagem, { headers: { Allow: Object.keys(metodos).filter((m) => typeof metodos[m] === 'function').join(', ') } });
    }

    if (metodos.auth === 'intake') {
      if (!chaveIntake) return erro(503, 'intake não configurado');
      if (!chaveConfere(String(headers['x-pmo-intake-key'] || ''), chaveIntake)) {
        return erro(401, 'chave do intake inválida', { headers: { 'WWW-Authenticate': 'Key' } });
      }
      if (!armazenamento) return erro(503, 'armazenamento não configurado');
      try {
        return await metodos[metodo](body, null);
      } catch (e) {
        log({ nivel: 'erro', evento: 'erro-interno', rota: caminho, motivo: e.message });
        return erro(500, 'não foi possível concluir; tente de novo');
      }
    }

    const usuario = await autenticar(headers);
    if (!usuario) return erro(401, 'entre com a sua conta Coopertec', { headers: { 'WWW-Authenticate': 'Bearer' } });
    if (!armazenamento && !metodos.semArmazenamento) return erro(503, 'armazenamento não configurado');

    try {
      return metodo === 'GET' ? await metodos.GET(query, usuario) : await metodos[metodo](body, usuario);
    } catch (e) {
      log({ nivel: 'erro', evento: 'erro-interno', rota: caminho, motivo: e.message });
      return erro(500, 'não foi possível concluir; tente de novo');
    }
  }

  return { tratar };
}

module.exports = { criarRotas };
