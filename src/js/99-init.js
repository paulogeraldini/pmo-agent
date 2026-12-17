// ── INIT ─────────────────────────────────────────────────
// S1: chaves de IA guardadas por versões antigas do board são apagadas do navegador.
try { localStorage.removeItem('anthropic_key'); } catch(e) {}
loadAliases();
// Os apelidos fixos sempre existem
Object.assign(aliases, ALIASES_PADRAO);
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
// Depois do login, traz do servidor o histórico, os apelidos e as regras do time (S2).
// M3: link vindo do Teams (?concluir= ou ?card=) conecta sozinho para abrir a ação.
ensureAuth().then(() => { if (acaoDaUrl()) connect(); return sincronizarEstado(true); }).catch(e => console.error('Falha no login Entra:', e));
