// ── IMPORTAR HISTÓRICO DO AZURE DEVOPS ───────────────────
async function importHistoryFromDevOps(forceReimport) {
  if (sprintImporting) return;
  // S2: se qualquer pessoa do time já importou, o histórico veio do servidor e não precisa importar de novo.
  const alreadyDone = localStorage.getItem(SPRINT_IMPORT_KEY) || loadSprintMoves().some(m => m.source === 'devops');
  if (alreadyDone && !forceReimport) return;

  sprintImporting = true;
  const statusEl = document.getElementById('sprint-import-status');
  const btnEl    = document.getElementById('sprint-import-btn');
  if (statusEl) statusEl.style.display = 'block';
  if (btnEl)    btnEl.disabled = true;

  const HISTORY_START = new Date('2026-05-01T00:00:00.000Z');
  const imported = [];
  let processed = 0;

  try {
    // 1. Buscar IDs de todos os work items alterados desde 01/05
    const wiqlQuery = `SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject]=@project AND [System.WorkItemType] IN ('Task','Product Backlog Item') AND [System.AreaPath] UNDER '${cfg.proj}' AND [System.ChangedDate] >= '2026-05-01' ORDER BY [System.ChangedDate] DESC`;
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/wiql?api-version=7.0`,
      { method:'POST', headers: await hdrs(), body:JSON.stringify({ query: wiqlQuery }) }
    );
    if (!r.ok) throw new Error('WIQL HTTP ' + r.status);
    const wiqlData = await r.json();
    const ids = (wiqlData.workItems || []).map(w => w.id);

    if (statusEl) statusEl.innerHTML = `⏳ Importando histórico de ${ids.length} itens do Azure DevOps...`;

    // 2. Para cada item, buscar o histórico de updates em paralelo (lotes de 10)
    const BATCH = 10;
    // Carregar títulos dos itens para enriquecer o log
    const titleMap = {};
    items.forEach(i => { titleMap[i.id] = { title: i.title, areaShort: i.areaShort, assignedTo: i.assignedTo }; });

    for (let i = 0; i < ids.length; i += BATCH) {
      const batch = ids.slice(i, i + BATCH);
      await Promise.all(batch.map(async (id) => {
        try {
          const ru = await fetch(
            `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems/${id}/updates?api-version=7.0`,
            { headers: await hdrs() }
          );
          if (!ru.ok) return;
          const ud = await ru.json();
          const updates = ud.value || [];
          const meta = titleMap[id] || {};

          updates.forEach(upd => {
            const stateChange = upd.fields && upd.fields['System.State'];
            if (!stateChange) return;
            const newState = stateChange.newValue;
            if (!newState) return;
            const oldState = stateChange.oldValue || '';
            if (normalizeState(oldState) === normalizeState(newState)) return;

            // NUNCA usar revisedDate — o DevOps coloca 31/12/9998 quando é a revisão mais recente
            // Sempre usar System.ChangedDate.newValue que é a data real da mudança
            const rawDate = upd.fields?.['System.ChangedDate']?.newValue;
            if (!rawDate) return;
            const changedDate = new Date(rawDate);
            if (isNaN(changedDate.getTime())) return;
            if (changedDate < HISTORY_START) return;

            const fromCol = colIndex(oldState);
            const toCol   = colIndex(newState);

            // Filtrar ruído: só registrar se houve mudança real de coluna
            // OU se é a primeira transição do item (criação com estado já definido)
            const isRealMove = fromCol !== toCol;
            const isCreation = !stateChange.oldValue; // oldValue null = criação
            if (!isRealMove && !isCreation) return;

            const title = meta.title
              || upd.fields?.['System.Title']?.newValue
              || upd.fields?.['System.Title']?.oldValue
              || `Item #${id}`;

            const assignedTo = meta.assignedTo
              || upd.fields?.['System.AssignedTo']?.newValue?.displayName
              || '';

            imported.push({
              ts: changedDate.getTime(),
              id,
              title,
              fromCol,
              toCol,
              toColName: COLS[toCol] || newState,
              areaShort: meta.areaShort || '',
              assignedTo,
              rawNewState: newState, // debug: guardar estado original
              source: 'devops'
            });
          });
          processed++;
        } catch(e) { /* ignora erros individuais */ }
      }));

      if (statusEl) statusEl.innerHTML = `⏳ Processados ${Math.min(i + BATCH, ids.length)} de ${ids.length} itens...`;
    }

    // 3. Mesclar: manter apenas entradas 'manual' + novos dados do devops deduplicados
    const manualOnly = loadSprintMoves().filter(e => e.source === 'manual');
    // Deduplicar manuais também (mesmo id+fromCol+toCol no mesmo dia)
    const manualSeen = new Set();
    const manualDeduped = manualOnly.filter(m => {
      const day = new Date(m.ts).toDateString();
      const key = `${m.id}-${m.fromCol}-${m.toCol}-${day}`;
      if (manualSeen.has(key)) return false;
      manualSeen.add(key);
      return true;
    });
    const merged = [...manualDeduped, ...imported];
    // Deduplicar: priorizar 'manual' sobre 'devops' para o mesmo movimento (id+fromCol+toCol no mesmo dia)
    // Primeiro ordenar: manual antes de devops para o mesmo grupo
    merged.sort((a, b) => {
      if (a.source === 'manual' && b.source === 'devops') return -1;
      if (a.source === 'devops' && b.source === 'manual') return 1;
      return a.ts - b.ts;
    });
    const seen = new Set();
    const deduped = merged.filter(m => {
      const day = new Date(m.ts).toDateString();
      const key = `${m.id}-${m.fromCol}-${m.toCol}-${day}`;
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    });
    deduped.sort((a, b) => a.ts - b.ts);
    deduped.sort((a, b) => a.ts - b.ts);
    const sixMonthsAgo = Date.now() - 180 * 24 * 60 * 60 * 1000;
    const pruned = deduped.filter(e => e.ts >= sixMonthsAgo);
    localStorage.setItem(SPRINT_STORAGE_KEY, JSON.stringify(pruned));
    localStorage.setItem(SPRINT_IMPORT_KEY, new Date().toISOString());
    // S2: o histórico importado sobe para o servidor e passa a valer para o time todo.
    try { await enviarHistoricoCompleto(); estadoMarcar(true); }
    catch (e) { estadoMarcar(false); console.warn('histórico importado ainda não subiu; será reenviado:', e.message); }

    if (statusEl) {
      const breakdown = COLS.map((col, i) => {
        const n = imported.filter(m => m.toCol === i).length;
        return n > 0 ? `${col}: ${n}` : null;
      }).filter(Boolean).join(' · ');
      statusEl.innerHTML = `✅ ${imported.length} movimentações importadas de ${processed} itens.${breakdown ? '<br><span style="font-size:11px;color:#444">' + breakdown + '</span>' : ''}`;
    }
    setTimeout(() => {
      if (statusEl) statusEl.style.display = 'none';
      if (btnEl) btnEl.disabled = false;
      renderSprintDashboard();
    }, 2500);
  } catch(e) {
    if (statusEl) statusEl.innerHTML = `❌ Erro na importação: ${esc(e.message)}`;
    if (btnEl) btnEl.disabled = false;
  } finally {
    sprintImporting = false;
  }
}

function renderSprintDashboard() {
  const win = sprintWindow(sprintOffset);
  const allMoves = loadSprintMoves();
  const moves = allMoves.filter(m => m.ts >= win.start.getTime() && m.ts <= win.end.getTime());

  // Period label
  const periodEl = document.getElementById('sprint-period-label');
  if (periodEl) periodEl.textContent = `${formatSprintDate(win.start)} — ${formatSprintDate(win.end)}`;

  // Nav buttons
  const nextBtn = document.getElementById('sprint-next-btn');
  if (nextBtn) nextBtn.disabled = sprintOffset >= 0;

  // Estado atual de cada card = última movimentação registrada (qualquer sprint)
  const currentColMap = new Map();
  [...allMoves].sort((a,b) => a.ts - b.ts).forEach(m => currentColMap.set(m.id, m.toCol));

  // Contar cards ÚNICOS por coluna
  // Para Concluído (col 4): só conta cards cujo último estado registrado é Concluído
  const counts = Array(5).fill(0);
  for (let i = 0; i < 5; i++) {
    const ids = new Set(moves.filter(m => m.toCol === i).map(m => m.id));
    if (i === 4) {
      counts[i] = [...ids].filter(id => currentColMap.get(id) === 4).length;
    } else {
      counts[i] = ids.size;
    }
  }
  const total = counts.reduce((a, b) => a + b, 0);

  // ── COMMITMENT: Planejado (→ Em Andamento) vs Entregue (→ Concluído) ──

  // Planejado = cards únicos que entraram em Em Andamento na sprint
  const plannedIds = [...new Set(moves.filter(m => m.toCol === 1).map(m => m.id))];
  // Concluído = cards que foram para Concluído na sprint E cujo último estado é Concluído
  const doneIds = [...new Set(
    moves
      .filter(m => m.toCol === 4)
      .map(m => m.id)
      .filter(id => currentColMap.get(id) === 4)
  )];
  const planned = plannedIds.length;
  const done    = doneIds.length;
  const rate    = planned > 0 ? Math.round((done / planned) * 100) : null;
  const rateClass = rate === null ? '' : rate >= 80 ? 'rate-good' : rate >= 50 ? 'rate-mid' : 'rate-low';
  const rateLabel = rate === null ? '—' : `${rate}%`;
  const maxBar = Math.max(planned, done, 1);

  const commitEl = document.getElementById('sprint-commitment');
  if (commitEl) {
    commitEl.innerHTML = `
      <div class="sprint-section-title" style="margin-bottom:12px">
        Planejado vs Entregue
        <span>${planned > 0 ? 'cards únicos' : 'sem dados'}</span>
      </div>
      <div class="commitment-row">
        <div style="flex:1">
          <div class="commitment-track">
            <div class="commitment-fill-planned" style="width:${(planned/maxBar*100).toFixed(1)}%"></div>
            <div class="commitment-fill-done"    style="width:${(done/maxBar*100).toFixed(1)}%"></div>
          </div>
          <div class="commitment-labels">
            <span>0</span>
            <span>${maxBar}</span>
          </div>
        </div>
        <div class="commitment-rate ${rateClass}">${rateLabel}</div>
      </div>
      <div class="commitment-nums">
        <span><span class="cn-dot" style="background:#1e3a5f;border:1px solid #2a5a8f"></span>Iniciados: <strong style="color:#60a5fa">${planned}</strong></span>
        <span><span class="cn-dot" style="background:#14532d;border:1px solid #22c55e44"></span>Concluídos: <strong style="color:#22c55e">${done}</strong></span>
        ${rate !== null ? `<span style="color:#555;margin-left:auto;font-size:11px">${rate >= 80 ? '✅ Ótimo ritmo' : rate >= 50 ? '⚠️ Ritmo moderado' : '🔴 Abaixo do esperado'}</span>` : ''}
      </div>`;
  }

  // KPI cards
  const COL_COLORS = ['#888','#3b82f6','#ef4444','#f59e0b','#22c55e'];
  const kpiClasses = ['kpi-todo','kpi-doing','kpi-blocked','kpi-blockedqa','kpi-done'];
  const kpiEl = document.getElementById('sprint-kpis');
  if (kpiEl) {
    kpiEl.innerHTML = COLS.map((col, i) => `
      <div class="kpi-card ${kpiClasses[i]}">
        <div class="kpi-num">${counts[i]}</div>
        <div class="kpi-label">${col}</div>
        <div class="kpi-sub">${counts[i] === 1 ? 'card único' : 'cards únicos'}</div>
      </div>`).join('');
  }

  // Bar chart
  const maxCount = Math.max(...counts, 1);
  const barEl = document.getElementById('sprint-bar-chart');
  const barTotalEl = document.getElementById('sprint-bar-total');
  if (barTotalEl) barTotalEl.textContent = `${total} total`;
  if (barEl) {
    if (total === 0) {
      barEl.innerHTML = '<div class="empty-sprint">Nenhuma movimentação registrada neste período.<br><span style="font-size:11px;color:#333">Mova cards no board para começar a registrar métricas.</span></div>';
    } else {
      barEl.innerHTML = COLS.map((col, i) => `
        <div class="bar-row">
          <div class="bar-label">${col}</div>
          <div class="bar-track">
            <div class="bar-fill" style="width:${(counts[i]/maxCount*100).toFixed(1)}%;background:${COL_COLORS[i]}22;border-left:3px solid ${COL_COLORS[i]}"></div>
          </div>
          <div class="bar-count" style="color:${COL_COLORS[i]}">${counts[i]}</div>
        </div>`).join('');
    }
  }

  // Activity log (most recent first)
  const logEl = document.getElementById('sprint-activity-log');
  const logCountEl = document.getElementById('sprint-log-count');
  if (logCountEl) logCountEl.textContent = `${moves.length} ${moves.length === 1 ? 'registro' : 'registros'}`;
  if (logEl) {
    if (!moves.length) {
      logEl.innerHTML = '<div class="empty-sprint">Nenhuma movimentação no período.</div>';
    } else {
      const sorted = [...moves].sort((a, b) => b.ts - a.ts);
      logEl.innerHTML = sorted.map(m => {
        const d = new Date(m.ts);
        const timeStr = d.toLocaleDateString('pt-BR', { day:'2-digit', month:'2-digit' }) +
          ' ' + d.toLocaleTimeString('pt-BR', { hour:'2-digit', minute:'2-digit' });
        const fromName = COLS[m.fromCol] || '?';
        const toColor = COL_COLORS[m.toCol] || '#888';
        return `
          <div class="act-item">
            <div class="act-dot" style="background:${toColor}"></div>
            <div class="act-info">
              <div class="act-title">#${esc(m.id)} ${esc(m.title)}</div>
              <div class="act-meta">${fromName} → <span style="color:${toColor}">${esc(m.toColName)}</span>${m.assignedTo ? ' · ' + esc(m.assignedTo.split(' ')[0]) : ''}${m.areaShort ? ' · ' + esc(m.areaShort) : ''}</div>
            </div>
            <div class="act-time">${timeStr}</div>
          </div>`;
      }).join('');
    }
  }
}

