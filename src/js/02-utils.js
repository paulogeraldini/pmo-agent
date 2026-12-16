// ── UTILS ────────────────────────────────────────────────
function normalizeState(s) {
  if (!s) return '';
  return s.toLowerCase()
    .normalize('NFD').replace(/[\u0300-\u036f]/g, '') // remove acentos
    .trim();
}
function colIndex(s) {
  if (!s) return 0;
  const sl = normalizeState(s);
  // ATENÇÃO: ordem importa — entradas mais específicas primeiro
  const MAP_NORM = [
    ['impedido qa', 3],
    ['to do', 0], ['backlog', 0], ['new', 0], ['open', 0], ['approved', 0], ['planejado', 0], ['prioridades', 0], ['apontar horas', 0],
    ['in progress', 1], ['em desenvolvimento', 1], ['em andamento', 1], ['active', 1], ['committed', 1], ['em teste qa', 1],
    ['subir para producao', 1], ['reanalise', 1], ['em validacao producao', 1], ['subir qa', 1],
    ['validacao area de negocios', 1], ['pronto para teste qa', 1], ['pronto para producao', 1],
    ['validacao pre-prod', 1], ['cross-sprint', 1], ['reanalise qa', 1],
    ['impedido', 2], ['blocked', 2], ['bloqueado', 2],
    ['done', 4], ['concluido', 4], ['closed', 4], ['resolved', 4], ['completed', 4], ['removed', 4]
  ];
  for (const [k, v] of MAP_NORM) { if (sl.includes(k)) return v; }
  return 0;
}
function priorityBadge(p) { return {'1':'b-purple','2':'b-red','3':'b-amber','4':'b-green'}[String(p||'')] || 'b-gray'; }
function priorityLabel(p) { return {'1':'crítica','2':'alta','3':'média','4':'baixa'}[String(p||'')] || esc(String(p||'')); }
async function hdrs()  { return { 'Content-Type':'application/json', 'Authorization': await authHeader() }; }
async function phdrs() { return { 'Content-Type':'application/json-patch+json', 'Authorization': await authHeader() }; }

function tagBadgeClass(tag) {
  const t = tag.toLowerCase();
  if (t.startsWith('sprint')) return 'b-purple';
  if (t === 'bug') return 'b-red';
  if (t === 'melhoria') return 'b-teal';
  if (t === 'novo-recurso') return 'b-blue';
  if (t === 'análise' || t === 'dados') return 'b-amber';
  if (t === 'suporte') return 'b-coral';
  return 'b-gray';
}

// Em dez/2026 o domínio de e-mail da empresa mudou de @coopertec.com.br para @coopercard.com.br.
// Apelidos gravados com o domínio antigo continuam valendo: o e-mail é ajustado na hora de atribuir.
const DOMINIO_EMAIL = 'coopercard.com.br';
// O DevOps pode conhecer a pessoa só pelo domínio antigo (enquanto a organização não migra as contas): troca um pelo outro.
function emailOutroDominio(email) {
  const e = String(email || '').trim();
  if (/@coopercard\.com\.br$/i.test(e)) return e.replace(/@coopercard\.com\.br$/i, '@coopertec.com.br');
  if (/@coopertec\.com\.br$/i.test(e)) return e.replace(/@coopertec\.com\.br$/i, '@coopercard.com.br');
  return null;
}
function emailCorporativo(email) {
  return String(email || '').trim().replace(/@coopertec\.com\.br$/i, '@' + DOMINIO_EMAIL);
}

function resolveAlias(name) {
  if (!name) return null;
  const n = name.toLowerCase().trim();
  for (const [a, e] of Object.entries(aliases)) {
    if (a.toLowerCase() === n || n.includes(a.toLowerCase())) return emailCorporativo(e);
  }
  return name.includes('@') ? emailCorporativo(name) : null;
}

// ── ESCAPE (S1) ──────────────────────────────────────────
// Todo texto vindo do DevOps, do Teams, da IA ou digitado pelo usuário passa por esc()
// antes de entrar em innerHTML. jsArg() serve para argumentos de onclick="...".
function esc(v) {
  return String(v == null ? '' : v)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;').replace(/`/g, '&#96;');
}
function jsArg(v) { return esc(JSON.stringify(v)); }

function setConnStatus(msg, type) {
  const el = document.getElementById('conn-status');
  el.innerHTML = msg;
  el.className = 'status-msg status-' + type;
}

