// ── ESTADO CENTRAL (S2) ──────────────────────────────────
// O histórico de movimentações, os apelidos e as regras do board (WIP e dias parado) passam a
// morar no servidor (Table Storage, via /api). Todo mundo do time vê os mesmos números.
// O navegador guarda só uma cópia para abrir rápido e para funcionar se o servidor cair:
// movimentos que não subiram ficam numa fila e são reenviados sozinhos.
const ESTADO_API = '/api';
const FILA_KEY = 'pmo_fila_envio';              // movimentos ainda não enviados ao servidor
const MIGRADO_KEY = 'pmo_s2_migrado';           // histórico e apelidos deste navegador já foram para o servidor
const ENVIO_COMPLETO_KEY = 'pmo_envio_completo_pendente'; // o histórico inteiro deste navegador precisa subir (migração ou importação do DevOps)
const APELIDOS_PENDENTES_KEY = 'pmo_apelidos_pendentes'; // apelido editado sem o servidor
const FILA_MAX = 5000;
const LOTE_ENVIO = 200;
const INTERVALO_SYNC_MS = 60000;
const SYNC_MIN_INTERVALO_MS = 15000;

let estadoOnline = null;       // null = ainda não tentou; true/false = resultado da última tentativa
let estadoUltimaSync = null;
let estadoSyncEmCurso = null;
let estadoDescargaEmCurso = null;

async function estadoFetch(caminho, opcoes = {}) {
  await ensureAuth();
  if (!msalReady) throw new Error('login pendente');
  const token = await getApiToken();
  const r = await fetch(ESTADO_API + caminho, {
    ...opcoes,
    headers: { 'X-Pmo-Token': token, 'Content-Type': 'application/json' },
  });
  let corpo = null;
  try { corpo = await r.json(); } catch (e) { /* resposta sem JSON (ex.: API fora do ar) */ }
  if (!r.ok || corpo === null) {
    const e = new Error((corpo && corpo.erro) || 'HTTP ' + r.status);
    e.status = r.status;
    throw e;
  }
  return corpo;
}

function estadoMarcar(online) {
  estadoOnline = online;
  if (online) estadoUltimaSync = new Date();
  renderEstadoStatus();
}

function renderEstadoStatus() {
  const el = document.getElementById('estado-status');
  if (!el) return;
  if (estadoOnline === null) { el.textContent = 'Sincronizando com o time...'; return; }
  if (estadoOnline) {
    const hora = estadoUltimaSync.toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });
    el.textContent = 'Dados compartilhados com o time · atualizado às ' + hora;
  } else {
    el.textContent = 'Sem conexão com o servidor do time. Usando os dados deste navegador; o que você fizer será enviado depois.';
  }
}

// ── Fila de envio ────────────────────────────────────────
function lerFila() {
  try { const f = JSON.parse(localStorage.getItem(FILA_KEY) || '[]'); return Array.isArray(f) ? f : []; } catch (e) { return []; }
}
function gravarFila(fila) {
  try { localStorage.setItem(FILA_KEY, JSON.stringify(fila.slice(-FILA_MAX))); } catch (e) { console.warn('fila de envio cheia:', e); }
}

const chaveFila = (m) => [m.source, m.id, m.fromCol, m.toCol, m.ts].join('|');

function enfileirarMovimentos(lista) {
  if (!lista || !lista.length) return Promise.resolve();
  const fila = lerFila();
  const vistos = new Set(fila.map(chaveFila));
  for (const m of lista) {
    if (vistos.has(chaveFila(m))) continue;
    vistos.add(chaveFila(m));
    fila.push(m);
  }
  gravarFila(fila);
  return descarregarFila();
}

// Envia a fila em lotes. Só tira da fila o que o servidor confirmou.
// Uma descarga por vez: quem chama durante uma descarga em curso espera pela mesma.
function descarregarFila() {
  if (estadoDescargaEmCurso) return estadoDescargaEmCurso;
  const p = (async () => {
    try {
      let fila = lerFila();
      while (fila.length) {
        const lote = fila.slice(0, LOTE_ENVIO);
        const r = await estadoFetch('/moves', { method: 'POST', body: JSON.stringify({ moves: lote }) });
        if (r.rejeitados && r.rejeitados.length) console.warn('movimentos recusados pelo servidor:', r.rejeitados);
        fila = lerFila().slice(lote.length); // a fila pode ter crescido durante o envio
        gravarFila(fila);
      }
      return true;
    } catch (e) {
      // 400 = o servidor recusou o lote inteiro (dados inválidos): descarta para não travar a fila.
      if (e.status === 400) { gravarFila(lerFila().slice(LOTE_ENVIO)); console.warn('lote descartado:', e.message); return false; }
      estadoMarcar(false);
      console.warn('envio adiado:', e.message);
      return false;
    }
  })();
  estadoDescargaEmCurso = p;
  // Libera só depois de registrar a promessa (uma fila vazia termina antes de a linha acima rodar).
  p.finally(() => { if (estadoDescargaEmCurso === p) estadoDescargaEmCurso = null; });
  return p;
}

// ── Sincronização ────────────────────────────────────────
function aplicarRegras(r) {
  if (!r) return;
  WIP_LIMITS.splice(0, WIP_LIMITS.length, ...r.wipLimits);
  STALE_WARN_DAYS = r.staleWarnDays;
  STALE_DANGER_DAYS = r.staleDangerDays;
}

function preencherFormularioRegras() {
  WIP_LIMITS.forEach((n, i) => { const el = document.getElementById('regra-wip-' + i); if (el) el.value = n; });
  const a = document.getElementById('regra-parado-alerta'); if (a) a.value = STALE_WARN_DAYS;
  const c = document.getElementById('regra-parado-critico'); if (c) c.value = STALE_DANGER_DAYS;
}

function atualizarTelasDoEstado() {
  renderAliases();
  preencherFormularioRegras();
  if (typeof items !== 'undefined' && items.length) renderBoard();
  const sprint = document.getElementById('tab-sprint');
  if (sprint && sprint.style.display !== 'none') renderSprintDashboard();
}

// Envia lotes direto ao servidor (o servidor ignora repetidos: gravar de novo é seguro).
async function enviarEmLotes(lista) {
  for (let i = 0; i < lista.length; i += LOTE_ENVIO) {
    const r = await estadoFetch('/moves', { method: 'POST', body: JSON.stringify({ moves: lista.slice(i, i + LOTE_ENVIO) }) });
    if (r.rejeitados && r.rejeitados.length) console.warn('movimentos recusados pelo servidor:', r.rejeitados.length);
  }
}

// Sobe o histórico inteiro guardado neste navegador. Usado na migração e depois da importação do DevOps.
async function enviarHistoricoCompleto() {
  localStorage.setItem(ENVIO_COMPLETO_KEY, '1');
  await enviarEmLotes(loadSprintMoves());
  localStorage.removeItem(ENVIO_COMPLETO_KEY);
}

// Primeira vez com o servidor: o que existe neste navegador sobe para o time (sem duplicar).
async function migrarDadosLocais() {
  if (!localStorage.getItem(MIGRADO_KEY)) {
    localStorage.setItem(ENVIO_COMPLETO_KEY, '1');
    if (Object.keys(aliases).length) await estadoFetch('/config/aliases', { method: 'POST', body: JSON.stringify({ set: aliases }) });
    localStorage.setItem(MIGRADO_KEY, new Date().toISOString());
  }
  if (localStorage.getItem(ENVIO_COMPLETO_KEY)) await enviarHistoricoCompleto();
}

async function sincronizarEstado(forcar) {
  if (estadoSyncEmCurso) return estadoSyncEmCurso;
  if (!forcar && estadoUltimaSync && Date.now() - estadoUltimaSync.getTime() < SYNC_MIN_INTERVALO_MS) return;
  const p = (async () => {
    try {
      await descarregarFila();
      await migrarDadosLocais();
      if (localStorage.getItem(APELIDOS_PENDENTES_KEY) && Object.keys(aliases).length) {
        await estadoFetch('/config/aliases', { method: 'POST', body: JSON.stringify({ set: aliases }) });
        localStorage.removeItem(APELIDOS_PENDENTES_KEY);
      }

      const config = await estadoFetch('/config');
      if (Object.keys(config.apelidos).length) {
        aliases = { ...config.apelidos };
        Object.assign(aliases, ALIASES_PADRAO);
        saveAliases();
      }
      aplicarRegras(config.regras);

      const historico = await estadoFetch('/moves');
      const local = loadSprintMoves();
      if (!historico.movimentos.length && local.length) {
        // Servidor vazio mas este navegador tem histórico: sobe de novo em vez de apagar a cópia.
        await enviarHistoricoCompleto();
      } else {
        const naFila = lerFila();
        localStorage.setItem(SPRINT_STORAGE_KEY, JSON.stringify(historico.movimentos.concat(naFila)));
      }
      estadoMarcar(true);
      atualizarTelasDoEstado();
    } catch (e) {
      estadoMarcar(false);
      console.warn('sincronização adiada:', e.message);
    }
  })();
  estadoSyncEmCurso = p;
  p.finally(() => { if (estadoSyncEmCurso === p) estadoSyncEmCurso = null; });
  return p;
}

// ── Apelidos e regras: edição ────────────────────────────
async function enviarAlteracaoApelidos(alteracao) {
  try {
    const r = await estadoFetch('/config/aliases', { method: 'POST', body: JSON.stringify(alteracao) });
    aliases = { ...r.apelidos };
    Object.assign(aliases, ALIASES_PADRAO);
    saveAliases();
    renderAliases();
    estadoMarcar(true);
  } catch (e) {
    localStorage.setItem(APELIDOS_PENDENTES_KEY, '1');
    estadoMarcar(false);
    console.warn('apelido salvo só neste navegador:', e.message);
  }
}

function lerFormularioRegras() {
  const num = (id) => Number(document.getElementById(id).value);
  return {
    wipLimits: WIP_LIMITS.map((_, i) => num('regra-wip-' + i)),
    staleWarnDays: num('regra-parado-alerta'),
    staleDangerDays: num('regra-parado-critico'),
  };
}

async function salvarRegras() {
  const status = document.getElementById('regras-status');
  const say = (t, ok) => { status.textContent = t; status.style.color = ok ? '#4ade80' : '#f87171'; };
  try {
    const r = await estadoFetch('/config/settings', { method: 'PUT', body: JSON.stringify(lerFormularioRegras()) });
    aplicarRegras(r.regras);
    if (items.length) renderBoard();
    say('Regras salvas para todo o time.', true);
    estadoMarcar(true);
  } catch (e) {
    say('Não foi possível salvar: ' + e.message, false);
  }
}

// Mantém todo mundo em dia: atualiza enquanto a aba está aberta e quando volta a ficar visível.
setInterval(() => { if (!document.hidden) sincronizarEstado(); }, INTERVALO_SYNC_MS);
document.addEventListener('visibilitychange', () => { if (!document.hidden) sincronizarEstado(); });
