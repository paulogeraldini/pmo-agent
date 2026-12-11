// ── OPEN ITEM MODAL ──────────────────────────────────────
function openItem(id) {
  const item = items.find(i => i.id === id);
  if (!item) return;
  const url = `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_workitems/edit/${id}`;
  document.getElementById('m-title').textContent = item.title;
  document.getElementById('m-body').innerHTML = `
    <div class="modal-field"><strong>ID</strong> #${item.id}</div>
    <div class="modal-field"><strong>Estado</strong> ${esc(item.state)}</div>
    <div class="modal-field"><strong>Área</strong> ${esc(item.areaShort || '—')}</div>
    ${item.assignedTo ? `<div class="modal-field"><strong>Responsável</strong> ${esc(item.assignedTo)}</div>` : ''}
    ${item.hours ? `<div class="modal-field"><strong>Estimativa</strong> ${esc(item.hours)}h</div>` : ''}
    ${item.priority ? `<div class="modal-field"><strong>Prioridade</strong> ${priorityLabel(item.priority)}</div>` : ''}
    ${item.tags.length ? `<div class="modal-field"><strong>Tags</strong><div class="modal-tags">${item.tags.map(t => `<span class="badge ${tagBadgeClass(t)}">${esc(t)}</span>`).join('')}</div></div>` : ''}
    <a class="modal-link" href="${esc(url)}" target="_blank" rel="noopener">↗ Abrir no Azure DevOps</a>
    <div class="modal-section">
      <div class="modal-section-title">Mover para</div>
      <div class="modal-moves">
        ${COLS.filter((_, i) => i !== item.col).map((col, _, arr) => {
          const idx = COLS.indexOf(col);
          return `<button class="btn-move" onclick="moveItem(${id},${idx})">${col}</button>`;
        }).join('')}
      </div>
    </div>`;
  document.getElementById('modal').classList.add('open');
}

function closeModal() { document.getElementById('modal').classList.remove('open'); }
function closeModalOutside(e) { if (e.target.id === 'modal') closeModal(); }
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    closeModal();
    document.getElementById('export-modal')?.classList.remove('open');
  }
});

// ── MOVE ITEM ────────────────────────────────────────────
async function moveItem(id, colIdx) {
  closeModal();
  const item = items.find(i => i.id === id);
  if (!item) return;
  const newState = colToState(colIdx, item.type);
  const prevCol = item.col;
  try {
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems/${id}?api-version=7.0`,
      { method:'PATCH', headers: await phdrs(), body:JSON.stringify([{op:'add',path:'/fields/System.State',value:newState}]) }
    );
    if (!r.ok) { const e = await r.json(); throw new Error(e.message||r.status); }
    recordMove(item, prevCol, colIdx);
    item.state = newState;
    item.col = colIdx;
    renderBoard();
  } catch(e) { alert('Erro ao mover item: ' + e.message); }
}

