// ── DRAG AND DROP ────────────────────────────────────────
let draggedId = null;

function dragStart(e, id) {
  draggedId = id;
  setTimeout(() => e.target.classList.add('dragging'), 0);
}

function dragEnd(e) {
  e.target.classList.remove('dragging');
  draggedId = null;
}

async function dropCard(colIdx) {
  if (draggedId === null) return;
  const item = items.find(i => i.id === draggedId);
  if (!item || item.col === colIdx) return;
  const newState = colToState(colIdx, item.type);
  const prevCol = item.col;
  // Optimistic update
  item.col = colIdx;
  item.state = newState;
  renderBoard();
  try {
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems/${draggedId}?api-version=7.0`,
      { method:'PATCH', headers: await phdrs(), body:JSON.stringify([{op:'add',path:'/fields/System.State',value:newState}]) }
    );
    if (!r.ok) { const err = await r.json(); throw new Error(err.message||r.status); }
    recordMove(item, prevCol, colIdx);
  } catch(e) {
    // Rollback on error
    item.col = prevCol;
    item.state = colToState(prevCol, item.type);
    renderBoard();
    alert('Erro ao mover: ' + e.message);
  }
}

// ── RENDER BOARD ─────────────────────────────────────────
// WIP limits por coluna (0 = sem limite)
const WIP_LIMITS = [0, 5, 3, 2, 0];
// Valores iniciais; o servidor do time (S2) sobrescreve com as regras editáveis.
let STALE_WARN_DAYS = 3;
let STALE_DANGER_DAYS = 7;

function getStaleInfo(itemId, colIdx) {
  if (colIdx !== 1 && colIdx !== 2) return null;
  const moves = loadSprintMoves();
  const entries = moves
    .filter(m => m.id === itemId && m.toCol === colIdx)
    .sort((a, b) => b.ts - a.ts);
  if (!entries.length) return null;
  const daysSince = (Date.now() - entries[0].ts) / (1000 * 60 * 60 * 24);
  if (daysSince >= STALE_DANGER_DAYS) return { days: Math.floor(daysSince), level: 'danger' };
  if (daysSince >= STALE_WARN_DAYS)  return { days: Math.floor(daysSince), level: 'warning' };
  return null;
}

function renderBoard() {
  const fa = document.getElementById('filter-area')?.value || '';
  const ft = document.getElementById('filter-type')?.value || '';
  const fas = document.getElementById('filter-assignee')?.value || '';

  // Popular filtro responsável dinamicamente
  const assigneeEl = document.getElementById('filter-assignee');
  if (assigneeEl) {
    const current = assigneeEl.value;
    const names = [...new Set(items.map(i => i.assignedTo).filter(Boolean))].sort();
    assigneeEl.innerHTML = '<option value="">Todos</option>' +
      names.map(n => {
        const parts = n.split(' ');
        const label = parts.length > 1 ? `${parts[0]} ${parts[parts.length-1]}` : n;
        return `<option value="${esc(n)}" ${n === current ? 'selected' : ''}>${esc(label)}</option>`;
      }).join('');
  }

  const filtered = items.filter(i => {
    if (fa && !i.areaPath.includes(fa)) return false;
    if (ft && !i.tags.some(t => t.toLowerCase() === ft)) return false;
    if (fas && i.assignedTo !== fas) return false;
    return true;
  });
  const countEl = document.getElementById('filter-count');
  if (countEl) countEl.textContent = `${filtered.length} task${filtered.length !== 1 ? 's' : ''}`;

  const b = document.getElementById('board');
  b.innerHTML = '';
  COLS.forEach((col, ci) => {
    const cards = filtered.filter(c => c.col === ci);
    const allInCol = items.filter(c => c.col === ci).length;
    const wip = WIP_LIMITS[ci];
    const wipOver = wip > 0 && allInCol > wip;
    const wipWarn = wip > 0 && allInCol === wip;
    let wipBadge = '';

    // WIP especial para Concluído: contar cards > 30 dias
    const DONE_OLD_DAYS = 30;
    let doneOldCount = 0;
    let doneOldWarning = '';
    if (ci === 4) {
      const now = Date.now();
      doneOldCount = cards.filter(c => c.changedDate && (now - c.changedDate) > DONE_OLD_DAYS * 86400000).length;
      if (doneOldCount > 0) {
        doneOldWarning = `<div class="done-old-warning">🗂 ${doneOldCount} card${doneOldCount > 1 ? 's' : ''} concluído${doneOldCount > 1 ? 's' : ''} há mais de ${DONE_OLD_DAYS} dias — considere arquivar</div>`;
        wipBadge = `<span class="wip-badge wip-warn">${doneOldCount} antigos</span>`;
      }
    } else if (wip > 0) {
      const cls = wipOver ? 'wip-over' : wipWarn ? 'wip-warn' : 'wip-ok';
      wipBadge = `<span class="wip-badge ${cls}">${allInCol}/${wip}</span>`;
    }

    const div = document.createElement('div');
    div.className = 'col ' + COL_CLASSES[ci];
    div.dataset.col = ci;
    div.ondragover = e => { e.preventDefault(); div.classList.add('drag-over'); };
    div.ondragleave = () => div.classList.remove('drag-over');
    div.ondrop = e => { e.preventDefault(); div.classList.remove('drag-over'); dropCard(ci); };
    div.innerHTML = `
      <div class="col-header">
        <span class="col-title">${col}</span>
        <span class="col-count">${cards.length}</span>
        ${wipBadge}
      </div>
      ${doneOldWarning}
      ${cards.length === 0 ? '<div class="empty-col">Nenhuma task</div>' : ''}
      ${cards.map(c => {
        const stale = getStaleInfo(c.id, ci);
        const now = Date.now();
        const isDoneOld = ci === 4 && c.changedDate && (now - c.changedDate) > DONE_OLD_DAYS * 86400000;
        const daysOld = isDoneOld ? Math.floor((now - c.changedDate) / 86400000) : 0;
        const staleClass = isDoneOld ? 'done-old' : stale ? (stale.level === 'danger' ? 'stale-danger' : 'stale-warning') : '';
        const staleBadge = isDoneOld
          ? `<div class="card-done-badge">🗂 concluído há ${daysOld}d</div>`
          : stale
          ? `<div class="card-stale-badge">⏱ ${stale.days}d parado${stale.level === 'danger' ? ' ⚠️' : ''}</div>`
          : '';
        return `
        <div class="card ${staleClass}" draggable="true"
          ondragstart="dragStart(event,${c.id})"
          ondragend="dragEnd(event)"
          onclick="openItem(${c.id})">
          <div class="card-id">#${c.id} · ${esc(c.areaShort)}</div>
          <div class="card-title">${esc(c.title)}</div>
          <div class="card-meta">
            ${c.priority ? `<span class="badge ${priorityBadge(c.priority)}">${priorityLabel(c.priority)}</span>` : ''}
            ${c.assignedTo ? `<span class="badge b-teal">${esc(c.assignedTo.split(' ')[0])}</span>` : ''}
            ${c.hours ? `<span class="badge b-gray">${esc(c.hours)}h</span>` : ''}
            ${c.tags.slice(0, 2).map(t => `<span class="badge ${tagBadgeClass(t)}">${esc(t)}</span>`).join('')}
          </div>
          ${staleBadge}
        </div>`;
      }).join('')}`;
    b.appendChild(div);
  });
}

