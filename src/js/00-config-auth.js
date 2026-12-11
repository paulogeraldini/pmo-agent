// ── AUTENTICAÇÃO (Entra ID) ──────────────────────────────
// Desde o S1 o board só funciona com o login Coopertec: o Azure DevOps recebe o token
// do Entra ID e a IA passa pelo proxy (a chave da Anthropic fica no servidor).
// Não existe mais PAT nem chave de IA no navegador.
const ENTRA_CLIENT_ID  = '2f87f40e-81dd-48b9-8a2b-a3a6e30d8779';
const ENTRA_TENANT_ID  = 'ea055b04-db0c-43bc-bd91-cc2af6d4384b';
const CLAUDE_PROXY_URL = 'https://pmo-claude-proxy-hzesbgfrhaepdugf.brazilsouth-01.azurewebsites.net/api/claude';

// Modelo de IA da criação de cards. O claude-sonnet-4-5 foi aposentado pela Anthropic em 30/11/2026.
// Troca de modelo: só esta linha (no U5 passa a vir da configuração da API).
const AI_MODEL = 'claude-sonnet-5-5';

const AZURE_DEVOPS_SCOPE = ['499b84ac-1321-427f-aa17-267ca6975798/user_impersonation'];
let msalInstance = null;
let msalReady = false;
function _apiScope() { return ['api://' + ENTRA_CLIENT_ID + '/access_as_user']; }

async function initAuth() {
  if (typeof msal === 'undefined') { console.error('MSAL não carregou'); return null; }
  msalInstance = new msal.PublicClientApplication({
    auth: {
      clientId: ENTRA_CLIENT_ID,
      authority: 'https://login.microsoftonline.com/' + ENTRA_TENANT_ID,
      redirectUri: window.location.origin + window.location.pathname
    },
    cache: { cacheLocation: 'localStorage' }
  });
  if (typeof msalInstance.initialize === 'function') { await msalInstance.initialize(); }
  const resp = await msalInstance.handleRedirectPromise();
  if (resp && resp.account) msalInstance.setActiveAccount(resp.account);
  const acct = msalInstance.getActiveAccount() || msalInstance.getAllAccounts()[0];
  if (!acct) { await msalInstance.loginRedirect({ scopes: _apiScope() }); return null; }
  msalInstance.setActiveAccount(acct);
  msalReady = true;
  return acct;
}

async function getToken(scopes) {
  const res = await msalInstance.acquireTokenSilent({ scopes }).catch((e) => {
    if (e instanceof msal.InteractionRequiredAuthError) return msalInstance.acquireTokenPopup({ scopes });
    throw e;
  });
  return res.accessToken;
}
const getApiToken    = () => getToken(_apiScope());
const getDevOpsToken = () => getToken(AZURE_DEVOPS_SCOPE);

// O login começa na carga da página; quem precisa de token espera por ele.
let authPromise = null;
function ensureAuth() {
  if (!authPromise) authPromise = initAuth();
  return authPromise;
}

// Chamada de IA: sempre pelo proxy, com o token Entra do usuário.
async function callClaude(body) {
  await ensureAuth();
  if (!msalReady) throw new Error('login Coopertec pendente; recarregue a página e entre com a sua conta');
  const token = await getApiToken();
  const r = await fetch(CLAUDE_PROXY_URL, {
    method: 'POST',
    headers: { 'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: JSON.stringify(body)
  });
  return r.json();
}

// Header do Azure DevOps: sempre Bearer com o token Entra do usuário.
async function authHeader() {
  await ensureAuth();
  if (!msalReady) throw new Error('login Coopertec pendente; recarregue a página e entre com a sua conta');
  return 'Bearer ' + await getDevOpsToken();
}

