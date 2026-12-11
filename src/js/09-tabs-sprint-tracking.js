// ── TABS ─────────────────────────────────────────────────
function showTab(t) {
  const board = document.getElementById('tab-board');
  const sprint = document.getElementById('tab-sprint');
  const btnBoard = document.getElementById('tab-btn-board');
  const btnSprint = document.getElementById('tab-btn-sprint');
  if (t === 'sprint') {
    board.style.display = 'none';
    sprint.style.display = 'flex';
    btnBoard.classList.remove('active');
    btnSprint.classList.add('active');
    renderSprintDashboard();
    // S2: traz o histórico mais recente do time antes de decidir se precisa importar
    sincronizarEstado().then(() => {
      // Importação automática só se ninguém do time importou ainda
      if (cfg && cfg.org) importHistoryFromDevOps(false);
    });
  } else {
    board.style.display = 'flex';
    sprint.style.display = 'none';
    btnBoard.classList.add('active');
    btnSprint.classList.remove('active');
  }
}

// ── SPRINT TRACKING ──────────────────────────────────────
const SPRINT_STORAGE_KEY = 'pmo_sprint_moves';
const SPRINT_IMPORT_KEY  = 'pmo_sprint_imported'; // flag: já importou histórico?
let sprintOffset = 0; // 0 = sprint atual, -1 = anterior, etc.
let sprintImporting = false;

function sprintWindow(offset) {
  const now = new Date();
  const day = now.getDate();
  let sprintStart = new Date(now.getFullYear(), now.getMonth(), day <= 15 ? 1 : 16);
  sprintStart = new Date(sprintStart.getTime() + offset * 15 * 24 * 60 * 60 * 1000);
  const sprintEnd = new Date(sprintStart.getTime() + 15 * 24 * 60 * 60 * 1000 - 1);
  return { start: sprintStart, end: sprintEnd };
}

function formatSprintDate(d) {
  return d.toLocaleDateString('pt-BR', { day:'2-digit', month:'short' });
}

function recordMove(item, fromCol, toCol) {
  try {
    const raw = localStorage.getItem(SPRINT_STORAGE_KEY);
    const log = raw ? JSON.parse(raw) : [];
    // Evitar duplicata exata (mesmo id + toCol nos últimos 5s)
    const now = Date.now();
    const todayKey = new Date().toDateString();
    const dup = log.find(e => e.id === item.id && e.toCol === toCol && e.fromCol === fromCol && new Date(e.ts).toDateString() === todayKey);
    if (dup) return;
    const entry = {
      ts: now,
      id: item.id,
      title: item.title,
      fromCol,
      toCol,
      toColName: COLS[toCol],
      areaShort: item.areaShort || '',
      assignedTo: item.assignedTo || '',
      source: 'manual'
    };
    log.push(entry);
    const sixMonthsAgo = now - 180 * 24 * 60 * 60 * 1000;
    localStorage.setItem(SPRINT_STORAGE_KEY, JSON.stringify(log.filter(e => e.ts >= sixMonthsAgo)));
    // S2: o movimento também vai para o histórico compartilhado do time.
    enfileirarMovimentos([entry]);
  } catch(e) { console.warn('sprint record error:', e); }
}

function loadSprintMoves() {
  try {
    const raw = localStorage.getItem(SPRINT_STORAGE_KEY);
    return raw ? JSON.parse(raw) : [];
  } catch(e) { return []; }
}

