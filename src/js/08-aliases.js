// ── ALIASES ──────────────────────────────────────────────
// Apelidos que sempre existem (o board os recoloca se faltarem).
// Time de Dados (16/12/2026). A busca do apelido ignora maiúsculas, então basta um por pessoa.
const ALIASES_PADRAO = {
  'Paulo':    'paulo.geraldini@coopercard.com.br',
  'Gabriel':  'gabriel.preste@coopercard.com.br',
  'Matheus':  'matheus.nogaroli@coopercard.com.br',
  'Sadraque': 'sadraque.sampaio@coopercard.com.br'
};
function addAlias() {
  const name = document.getElementById('alias-name-in').value.trim();
  const email = emailCorporativo(document.getElementById('alias-email-in').value);
  if (!name || !email) return;
  aliases[name] = email;
  document.getElementById('alias-name-in').value = '';
  document.getElementById('alias-email-in').value = '';
  saveAliases();
  renderAliases();
  enviarAlteracaoApelidos({ set: { [name]: email } });
}
function removeAlias(name) {
  delete aliases[name];
  saveAliases();
  renderAliases();
  enviarAlteracaoApelidos({ remove: [name] });
}
function saveAliases() {
  try { localStorage.setItem('devops_board_aliases', JSON.stringify(aliases)); } catch(e) {}
}
function loadAliases() {
  try { const s = localStorage.getItem('devops_board_aliases'); if (s) aliases = JSON.parse(s); } catch(e) {}
}
function saveConnCfg(org, proj) {
  try { localStorage.setItem('devops_board_cfg', JSON.stringify({org, proj})); } catch(e) {}
}
function loadConnCfg() {
  try {
    const s = localStorage.getItem('devops_board_cfg');
    if (!s) return;
    const c = JSON.parse(s);
    document.getElementById('org').value = c.org || 'cooperpix';
    document.getElementById('proj').value = c.proj || 'Dados e Business Intelligence';
    // S1: PATs guardados por versões antigas do board são apagados do navegador
    if ('pat' in c) localStorage.setItem('devops_board_cfg', JSON.stringify({ org: c.org, proj: c.proj }));
  } catch(e) {}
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
      <span style="font-weight:600;color:#e8e6e0;min-width:120px;font-size:13px">${esc(k)}</span>
      <span style="color:#444;font-size:12px">→</span>
      <span style="color:#666;font-size:12px;flex:1">${esc(aliases[k])}</span>
      <span onclick="removeAlias(${jsArg(k)})" style="font-size:11px;color:#f87171;cursor:pointer;padding:3px 8px;border:1px solid #3a1212;border-radius:5px;background:#1a0808">remover</span>
    </div>`).join('');
}

