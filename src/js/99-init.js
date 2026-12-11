// ── INIT ─────────────────────────────────────────────────
// S1: chaves de IA guardadas por versões antigas do board são apagadas do navegador.
try { localStorage.removeItem('anthropic_key'); } catch(e) {}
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
loadConnCfg();
renderAliases();
// Dispara o login do Entra ID (redireciona ao portal se ainda não logado).
ensureAuth().catch(e => console.error('Falha no login Entra:', e));
