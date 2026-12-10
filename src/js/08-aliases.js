// ── ALIASES ──────────────────────────────────────────────
function addAlias() {
  const name = document.getElementById('alias-name-in').value.trim();
  const email = document.getElementById('alias-email-in').value.trim();
  if (!name || !email) return;
  aliases[name] = email;
  document.getElementById('alias-name-in').value = '';
  document.getElementById('alias-email-in').value = '';
  saveAliases();
  renderAliases();
}
function removeAlias(name) { delete aliases[name]; saveAliases(); renderAliases(); }
function saveAliases() {
  try { localStorage.setItem('devops_board_aliases', JSON.stringify(aliases)); } catch(e) {}
}
function loadAliases() {
  try { const s = localStorage.getItem('devops_board_aliases'); if (s) aliases = JSON.parse(s); } catch(e) {}
}
function savePAT(org, proj, pat) {
  try { localStorage.setItem('devops_board_cfg', JSON.stringify({org, proj, pat})); } catch(e) {}
}
function loadPAT() {
  try { const s = localStorage.getItem('devops_board_cfg'); if (s) { const c = JSON.parse(s); document.getElementById('org').value = c.org||'cooperpix'; document.getElementById('proj').value = c.proj||'Dados e Business Intelligence'; document.getElementById('pat').value = c.pat || ''; } } catch(e) {}
}
function renderAliases() {
  const el = document.getElementById('alias-list');
  if (!el) return;
  const keys = Object.keys(aliases);
  if (!keys.length) {
    el.innerHTML = '<div style="font-size:13px;color:#444;padding:16px 0;text-align:center">Nenhum alias cadastrado ainda.</div>';
    return;
  }
  el.innerHTML = keys.map(k => `
    <div style="display:flex;align-items:center;gap:10px;padding:10px 12px;background:#1a1a1a;border:1px solid #252525;border-radius:8px;margin-bottom:6px">
      <span style="font-weight:600;color:#e8e6e0;min-width:120px;font-size:13px">${k}</span>
      <span style="color:#444;font-size:12px">→</span>
      <span style="color:#666;font-size:12px;flex:1">${aliases[k]}</span>
      <span onclick="removeAlias('${k}')" style="font-size:11px;color:#f87171;cursor:pointer;padding:3px 8px;border:1px solid #3a1212;border-radius:5px;background:#1a0808">remover</span>
    </div>`).join('');
}

