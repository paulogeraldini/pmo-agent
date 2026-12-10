// ── CONFIG ──────────────────────────────────────────────
const ANTHROPIC_API_KEY = ''; // loaded dynamically via getKey() // deixe vazio — a chave é injetada pelo Claude.ai quando rodando lá
// Para uso local, insira sua chave aqui: 'sk-ant-...'

// ── AUTENTICAÇÃO DO TIME (Entra ID) ──────────────────────
// Enquanto USE_ENTRA = false, o board funciona EXATAMENTE como antes
// (PAT do Azure DevOps + chave da IA salvos no dispositivo).
// Depois de criar o App Registration e publicar a Function, preencha os 3
// valores abaixo e vire USE_ENTRA para true. Nada mais precisa mudar.
const USE_ENTRA        = true;
const ENTRA_CLIENT_ID  = '2f87f40e-81dd-48b9-8a2b-a3a6e30d8779';
const ENTRA_TENANT_ID  = 'ea055b04-db0c-43bc-bd91-cc2af6d4384b';
const CLAUDE_PROXY_URL = 'https://pmo-claude-proxy-hzesbgfrhaepdugf.brazilsouth-01.azurewebsites.net/api/claude';

const AZURE_DEVOPS_SCOPE = ['499b84ac-1321-427f-aa17-267ca6975798/user_impersonation'];
let msalInstance = null;
let msalReady = false;
function _apiScope() { return ['api://' + ENTRA_CLIENT_ID + '/access_as_user']; }

async function initAuth() {
  if (!USE_ENTRA) return null;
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

// Chamada de IA: proxy (token Entra) no modo time; senão, direto na Anthropic
// com a chave do dispositivo — igual ao comportamento original.
async function callClaude(body) {
  if (USE_ENTRA) {
    const token = await getApiToken();
    const r = await fetch(CLAUDE_PROXY_URL, {
      method: 'POST',
      headers: { 'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    });
    return r.json();
  }
  const r = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: { 'Content-Type':'application/json', 'x-api-key': getKey(), 'anthropic-version':'2023-06-01', 'anthropic-dangerous-direct-browser-access':'true' },
    body: JSON.stringify(body)
  });
  return r.json();
}

// Header do Azure DevOps: Bearer (Entra) no modo time, senão Basic (PAT).
async function authHeader() {
  if (USE_ENTRA && msalReady) { try { return 'Bearer ' + await getDevOpsToken(); } catch(e) { console.error(e); } }
  return 'Basic ' + btoa(':' + (cfg.pat || ''));
}

