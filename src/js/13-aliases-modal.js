// ── ALIASES MODAL ────────────────────────────────────────
function openAliasesModal() {
  renderAliases();
  document.getElementById('aliases-modal').style.display = 'flex';
}
function closeAliasesModal() {
  document.getElementById('aliases-modal').style.display = 'none';
}
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeAliasesModal(); });

