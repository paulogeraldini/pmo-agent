// ── CONNECT ──────────────────────────────────────────────
async function connect() {
  const org = document.getElementById('org').value.trim();
  const proj = document.getElementById('proj').value.trim();
  if (!org || !proj) { setConnStatus('Preencha a organização e o projeto.', 'err'); return; }
  cfg = { org, proj };
  setConnStatus('Conectando<span class="dot">...</span>', 'loading');
  try {
    const r = await fetch(
      `https://dev.azure.com/${org}/${encodeURIComponent(proj)}/_apis/wit/wiql?api-version=7.0`,
      { method:'POST', headers: await hdrs(), body:JSON.stringify({ query:"SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project ORDER BY [System.ChangedDate] DESC" }) }
    );
    if (!r.ok) {
      const errText = await r.text();
      throw new Error('HTTP ' + r.status + ' — ' + errText.substring(0, 200));
    }
    setConnStatus('Conectado com sucesso!', 'ok');
    saveConnCfg(org, proj);
    await loadAreaPaths();
    await loadIterations();
    await loadPBIs();
    document.getElementById('setup-view').style.display = 'none';
    const bv = document.getElementById('board-view');
    bv.classList.add('visible');
    document.getElementById('proj-org').textContent = org;
    document.getElementById('proj-name').textContent = proj;
    renderAliases();
    await loadBoard();
  } catch(e) {
    setConnStatus('Falha na conexão. Confira a organização, o projeto e se você está logado com a conta Coopertec. Erro: ' + esc(e.message), 'err');
  }
}

function disconnect() {
  cfg = {}; items = []; areaPaths = [];
  document.getElementById('setup-view').style.display = 'block';
  document.getElementById('board-view').classList.remove('visible');
  document.getElementById('conn-status').className = 'status-msg';
}

