// ── AREA PATHS ───────────────────────────────────────────
async function loadAreaPaths() {
  try {
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/classificationnodes/areas?$depth=5&api-version=7.0`,
      { headers: await hdrs() }
    );
    if (!r.ok) throw new Error('HTTP ' + r.status);
    const d = await r.json();
    areaPaths = [];
    function walk(node, parent) {
      const path = parent ? `${parent}\\${node.name}` : node.name;
      areaPaths.push(path);
      if (node.children) node.children.forEach(c => walk(c, path));
    }
    walk(d, '');
    areaPaths = areaPaths.filter(p => p);
    try { localStorage.setItem('devops_area_paths', JSON.stringify(areaPaths)); } catch(e2) {}
    populateAreaFilter();
  } catch(e) {
    console.warn('area paths API failed:', e);
    try {
      const saved = localStorage.getItem('devops_area_paths');
      if (saved) { areaPaths = JSON.parse(saved); populateAreaFilter(); }
    } catch(e2) {}
  }
}

function populateAreaFilter() {
  const sel = document.getElementById('filter-area');
  sel.innerHTML = '<option value="">Todas</option>';
  areaPaths.forEach(p => {
    const short = p.split('\\').pop();
    const opt = document.createElement('option');
    opt.value = p; opt.textContent = short;
    sel.appendChild(opt);
  });
}

// ── LOAD ITERATIONS ─────────────────────────────────────
async function loadIterations() {
  try {
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/classificationnodes/iterations?$depth=5&api-version=7.0`,
      { headers: await hdrs() }
    );
    if (!r.ok) throw new Error(r.status);
    const d = await r.json();
    iterations = [];
    function walk(node, parent) {
      const path = parent ? `${parent}\\${node.name}` : node.name;
      iterations.push({ path, name: node.name, id: node.id });
      if (node.children) node.children.forEach(c => walk(c, path));
    }
    walk(d, '');
    iterations = iterations.filter(i => i.path);
    try { localStorage.setItem('devops_iterations', JSON.stringify(iterations)); } catch(e) {}
  } catch(e) {
    try {
      const saved = localStorage.getItem('devops_iterations');
      if (saved) iterations = JSON.parse(saved);
    } catch(e2) {}
  }
}

// ── LOAD PBIs ────────────────────────────────────────────
async function loadPBIs(search = '') {
  try {
    const searchClause = search
      ? `AND [System.Title] CONTAINS '${search}'`
      : '';
    const query = `SELECT [System.Id],[System.Title] FROM WorkItems WHERE [System.WorkItemType]='Product Backlog Item' ${searchClause} ORDER BY [System.ChangedDate] DESC`;
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/wiql?api-version=7.0`,
      { method:'POST', headers: await hdrs(), body:JSON.stringify({ query }) }
    );
    if (!r.ok) throw new Error(r.status);
    const data = await r.json();
    const ids = (data.workItems || []).slice(0, 20).map(w => w.id);
    if (!ids.length) { pbis = []; return; }
    const r2 = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems?ids=${ids.join(',')}&fields=System.Id,System.Title,System.State&api-version=7.0`,
      { headers: await hdrs() }
    );
    const d2 = await r2.json();
    pbis = (d2.value || []).map(w => ({
      id: w.id,
      title: w.fields['System.Title'],
      state: w.fields['System.State']
    }));
  } catch(e) { console.warn('pbis error:', e.message); pbis = []; }
}

// ── LOAD BOARD ───────────────────────────────────────────
async function loadBoard() {
  document.getElementById('board').innerHTML =
    '<div style="grid-column:1/-1;padding:20px;color:#555;font-size:13px">Carregando<span class="dot">...</span></div>';
  try {
    // Use search endpoint instead of WIQL
    const fields = 'System.Id,System.Title,System.State,Microsoft.VSTS.Common.Priority,System.AreaPath,System.AssignedTo,Custom.HorasOriginais,System.Tags,System.WorkItemType,System.ChangedDate';
    // Data dinâmica: 30 dias atrás no formato YYYY-MM-DD
    const cutoff = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString().split('T')[0];
    const r = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/wiql?api-version=7.0`,
      { method:'POST', headers: await hdrs(), body:JSON.stringify({
        query:`SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject]=@project AND [System.WorkItemType] IN ('Task','Product Backlog Item') AND [System.AreaPath] UNDER '${cfg.proj}' AND (
          [System.State] NOT IN ('Done','Concluído','Closed','Resolved','Completed','Removed')
          OR [System.ChangedDate] >= '${cutoff}'
        ) ORDER BY [System.ChangedDate] DESC`
      })}
    );
    if (!r.ok) {
      const t = await r.text();
      // Try fallback: load by area path
      throw new Error('HTTP ' + r.status + ': ' + t.substring(0,300));
    }
    const data = await r.json();
    const ids = (data.workItems || []).slice(0, 80).map(w => w.id);
    if (!ids.length) { items = []; renderBoard(); executarAcaoDaUrl(); return; }
    const r2 = await fetch(
      `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems?ids=${ids.join(',')}&fields=${fields}&api-version=7.0`,
      { headers: await hdrs() }
    );
    if (!r2.ok) throw new Error('HTTP ' + r2.status);
    const d2 = await r2.json();
    items = (d2.value || []).map(w => ({
      id: w.id,
      title: w.fields['System.Title'],
      state: w.fields['System.State'] || 'Backlog',
      type: w.fields['System.WorkItemType'] || 'Task',
      priority: w.fields['Microsoft.VSTS.Common.Priority'],
      areaPath: w.fields['System.AreaPath'] || '',
      areaShort: (w.fields['System.AreaPath'] || '').split('\\').pop(),
      assignedTo: w.fields['System.AssignedTo']?.displayName || w.fields['System.AssignedTo'] || null,
      hours: w.fields['Custom.HorasOriginais'] || null,
      tags: (w.fields['System.Tags'] || '').split(';').map(t => t.trim()).filter(Boolean),
      col: colIndex(w.fields['System.State'] || 'Backlog'),
      changedDate: w.fields['System.ChangedDate'] ? new Date(w.fields['System.ChangedDate']).getTime() : null
    }));
    renderBoard();
    executarAcaoDaUrl();
  } catch(e) {
    document.getElementById('board').innerHTML =
      `<div style="grid-column:1/-1;padding:20px;color:#f87171;font-size:13px">Erro ao carregar: ${esc(e.message)}</div>`;
  }
}

