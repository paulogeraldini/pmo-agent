// ── ALIASES MODAL ────────────────────────────────────────
function openAliasesModal() {
  renderAliases();
  preencherFormularioRegras();
  renderEstadoStatus();
  document.getElementById('regras-status').textContent = '';
  document.getElementById('aliases-modal').style.display = 'flex';
  sincronizarEstado();
}
function closeAliasesModal() {
  document.getElementById('aliases-modal').style.display = 'none';
}
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeAliasesModal(); });

