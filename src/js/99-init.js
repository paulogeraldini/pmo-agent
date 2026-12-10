// ── INIT ─────────────────────────────────────────────────
// Key storage helper - persiste no localStorage igual ao PAT
function getKey() {
  try { return localStorage.getItem('anthropic_key') || ''; } catch(e) { return ''; }
}
function saveKey(k) {
  try { localStorage.setItem('anthropic_key', k); } catch(e) {}
}
// Chave da IA só é pedida no modo local/PAT. No modo time (Entra) fica no servidor.
if (!USE_ENTRA && !getKey()) {
  const key = prompt('Cole sua chave da API Anthropic (sk-ant-...):\n\nEssa chave ficará salva no dispositivo — não será necessário inserir novamente.');
  if (key && key.startsWith('sk-ant-')) saveKey(key);
}
loadAliases();
// Always ensure Gabriel alias exists
aliases["Gabriel"] = "gabriel.preste@coopertec.com.br";
aliases["gabriel"] = "gabriel.preste@coopertec.com.br";
saveAliases();
// Pre-load area paths if not cached
try {
  const savedAreas = localStorage.getItem('devops_area_paths');
  if (!savedAreas) {
    areaPaths = [
      "Dados e Business Intelligence",
      "Dados e Business Intelligence\\svc.azureger",
      "Dados e Business Intelligence\\Administrativo",
      "Dados e Business Intelligence\\Comercial e IM",
      "Dados e Business Intelligence\\Dados e Analytics",
      "Dados e Business Intelligence\\Contabilidade",
      "Dados e Business Intelligence\\Call Center",
      "Dados e Business Intelligence\\Operacional",
      "Dados e Business Intelligence\\Financeiro",
      "Dados e Business Intelligence\\Cobrança",
      "Dados e Business Intelligence\\Tecnologia",
      "Dados e Business Intelligence\\Processos e Produtos",
      "Dados e Business Intelligence\\Crédito",
      "Dados e Business Intelligence\\GRCCI"
    ];
    localStorage.setItem('devops_area_paths', JSON.stringify(areaPaths));
  }
} catch(e) {}
loadPAT();
renderAliases();
// No modo time, dispara o login do Entra ID (redireciona ao portal se ainda não logado).
if (USE_ENTRA) { initAuth().catch(e => console.error('Falha no login Entra:', e)); }
