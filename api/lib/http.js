'use strict';
// Liga as rotas ao Azure Functions (modelo clássico, função gerenciada do Static Web Apps)
// e monta o app uma única vez com a configuração do ambiente.

const { criarVerificador } = require('./auth');
const { criarArmazenamento } = require('./armazenamento');
const { criarRotas } = require('./rotas');

// Identificadores públicos do app do board (os mesmos já presentes no navegador).
const TENANT_ID = process.env.ENTRA_TENANT_ID || 'ea055b04-db0c-43bc-bd91-cc2af6d4384b';
const CLIENT_ID = process.env.ENTRA_CLIENT_ID || '2f87f40e-81dd-48b9-8a2b-a3a6e30d8779';

let app = null;
function obterApp(log) {
  if (!app) {
    app = criarRotas({
      armazenamento: process.env.TABLES_CONNECTION ? criarArmazenamento(process.env.TABLES_CONNECTION) : null,
      verificar: criarVerificador({ tenantId: TENANT_ID, clientId: CLIENT_ID }),
      chaveIntake: process.env.INTAKE_KEY || '',
      log,
    });
  }
  return app;
}

// O runtime entrega cabeçalhos, query e corpo em formatos diferentes conforme a versão.
const comoObjeto = (v) => {
  if (!v) return {};
  if (typeof v.entries === 'function' && typeof v.get === 'function') return Object.fromEntries([...v.entries()].map(([k, x]) => [k.toLowerCase(), x]));
  return Object.fromEntries(Object.entries(v).map(([k, x]) => [k.toLowerCase(), x]));
};

function lerCorpo(req) {
  if (req.body && typeof req.body === 'object' && !Buffer.isBuffer(req.body)) return req.body;
  const bruto = typeof req.body === 'string' ? req.body : req.rawBody;
  if (!bruto) return undefined;
  try { return JSON.parse(bruto); } catch (e) { return undefined; }
}

function adaptar(rota) {
  return async function (context, req) {
    // nivel 'erro' vai para o log de erro: é o que o Application Insights marca como gravidade 3 e os alertas observam
    const log = (o) => (o && o.nivel === 'erro' ? context.log.error : context.log)(JSON.stringify(o));
    const r = await obterApp(log).tratar({
      method: req.method,
      rota,
      headers: comoObjeto(req.headers),
      query: comoObjeto(req.query),
      body: lerCorpo(req),
    });
    context.res = {
      status: r.status,
      headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...(r.headers || {}) },
      body: JSON.stringify(r.corpo),
    };
  };
}

module.exports = { adaptar, comoObjeto, lerCorpo };
