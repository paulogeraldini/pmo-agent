'use strict';
// Validação e normalização do que chega pela API (nada de confiar no navegador).

const FUSO = 'America/Sao_Paulo';
const DIA = new Intl.DateTimeFormat('en-CA', { timeZone: FUSO, year: 'numeric', month: '2-digit', day: '2-digit' });
const MS_DIA = 24 * 60 * 60 * 1000;

const ORIGENS = ['manual', 'devops'];
const MAX_MOVIMENTOS_POR_CHAMADA = 200;
const JANELA_HISTORICO_DIAS = 400;
const NOMES_PROIBIDOS = ['__proto__', 'constructor', 'prototype'];

const diaDe = (ts) => DIA.format(new Date(ts)); // AAAA-MM-DD no horário de Brasília

const inteiro = (v, min, max) => Number.isInteger(v) && v >= min && v <= max;
const texto = (v, max) => (typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, max) : '');

// Retorna { ok:true, valor } ou { ok:false, motivo }.
function validarMovimento(m, agora = Date.now()) {
  if (!m || typeof m !== 'object') return { ok: false, motivo: 'movimento inválido' };
  if (!Number.isInteger(m.ts) || m.ts < agora - JANELA_HISTORICO_DIAS * MS_DIA || m.ts > agora + MS_DIA) {
    return { ok: false, motivo: 'data fora da janela permitida' };
  }
  if (!inteiro(m.id, 1, 2_000_000_000)) return { ok: false, motivo: 'id inválido' };
  if (!inteiro(m.fromCol, -1, 4) || !inteiro(m.toCol, -1, 4)) return { ok: false, motivo: 'coluna inválida' };
  if (!ORIGENS.includes(m.source)) return { ok: false, motivo: 'origem inválida' };
  return {
    ok: true,
    valor: {
      ts: m.ts,
      id: m.id,
      title: texto(m.title, 300) || `Item #${m.id}`,
      fromCol: m.fromCol,
      toCol: m.toCol,
      toColName: texto(m.toColName, 40),
      areaShort: texto(m.areaShort, 80),
      assignedTo: texto(m.assignedTo, 120),
      source: m.source,
    },
  };
}

// Mesmo movimento = mesmo item, mesmas colunas, mesmo dia. A origem 'manual' vence a 'devops'.
const chaveMovimento = (m) => `${diaDe(m.ts)}|${m.id}|${m.fromCol}|${m.toCol}`;

function validarApelidos({ set, remove } = {}) {
  const definir = {};
  const remover = [];
  if (set !== undefined) {
    if (!set || typeof set !== 'object' || Array.isArray(set)) return { ok: false, motivo: 'set deve ser um objeto' };
    for (const [nome, email] of Object.entries(set)) {
      const n = texto(nome, 60);
      const e = texto(email, 120);
      if (!n || NOMES_PROIBIDOS.includes(n.toLowerCase())) return { ok: false, motivo: 'apelido inválido' };
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e)) return { ok: false, motivo: `e-mail inválido para ${n}` };
      definir[n] = e;
    }
  }
  if (remove !== undefined) {
    if (!Array.isArray(remove)) return { ok: false, motivo: 'remove deve ser uma lista' };
    for (const nome of remove) {
      const n = texto(nome, 60);
      if (n) remover.push(n);
    }
  }
  if (!Object.keys(definir).length && !remover.length) return { ok: false, motivo: 'nada a alterar' };
  return { ok: true, valor: { definir, remover } };
}

const CONFIG_PADRAO = { wipLimits: [0, 5, 3, 2, 0], staleWarnDays: 3, staleDangerDays: 7 };

function validarRegras(r) {
  if (!r || typeof r !== 'object') return { ok: false, motivo: 'regras inválidas' };
  const { wipLimits, staleWarnDays, staleDangerDays } = r;
  if (!Array.isArray(wipLimits) || wipLimits.length !== 5 || !wipLimits.every((n) => inteiro(n, 0, 50))) {
    return { ok: false, motivo: 'wipLimits deve ter 5 números de 0 a 50 (0 = sem limite)' };
  }
  if (!inteiro(staleWarnDays, 1, 60) || !inteiro(staleDangerDays, 1, 120) || staleDangerDays <= staleWarnDays) {
    return { ok: false, motivo: 'dias parado: alerta de 1 a 60 e crítico maior que o alerta' };
  }
  return { ok: true, valor: { wipLimits, staleWarnDays, staleDangerDays } };
}

module.exports = {
  FUSO, MS_DIA, ORIGENS, MAX_MOVIMENTOS_POR_CHAMADA, JANELA_HISTORICO_DIAS, CONFIG_PADRAO,
  diaDe, chaveMovimento, validarMovimento, validarApelidos, validarRegras,
};
