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

// A renovação silenciosa usa um iframe escondido. Ela falha quando a sessão do SPA venceu (24h),
// quando o navegador bloqueia cookies de terceiros ou quando a conta em cache mudou de nome
// (troca de domínio para @coopercard em dez/2026). Nesses casos o MSAL devolve um BrowserAuthError
// (ex.: monitor_window_timeout), não um InteractionRequiredAuthError, e o login precisa ser interativo.
const ERROS_QUE_PEDEM_LOGIN = [
  'monitor_window_timeout', 'interaction_required', 'login_required', 'consent_required',
  'no_tokens_found', 'no_account_error', 'token_renewal_error', 'block_iframe_reload'
];
// Janela de login bloqueada pelo navegador: cai para o login por redirecionamento.
const ERROS_DE_JANELA = ['popup_window_error', 'empty_window_error'];

function _pedeLogin(e) {
  if (typeof msal !== 'undefined' && msal.InteractionRequiredAuthError && e instanceof msal.InteractionRequiredAuthError) return true;
  return ERROS_QUE_PEDEM_LOGIN.includes(e && e.errorCode);
}

// Várias chamadas pedem token ao mesmo tempo; só uma janela de login abre por vez.
let loginInterativo = null;
async function _loginInterativo(scopes) {
  if (!loginInterativo) {
    loginInterativo = (async () => {
      try {
        const res = await msalInstance.acquireTokenPopup({ scopes });
        if (res && res.account) msalInstance.setActiveAccount(res.account);
        return res;
      } catch (e) {
        if (!ERROS_DE_JANELA.includes(e && e.errorCode)) throw e;
        await msalInstance.acquireTokenRedirect({ scopes });
        throw new Error('abrindo o login da Coopertec; depois de entrar, clique em Conectar de novo');
      }
    })().finally(() => { loginInterativo = null; });
  }
  return loginInterativo;
}

async function getToken(scopes) {
  let res;
  try {
    res = await msalInstance.acquireTokenSilent({ scopes });
  } catch (e) {
    if (!_pedeLogin(e)) throw e;
    await _loginInterativo(scopes);
    // O login interativo pode ter sido para outro escopo; com a sessão renovada, o silencioso resolve.
    res = await msalInstance.acquireTokenSilent({ scopes });
  }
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
  let d = null;
  try { d = await r.json(); } catch (e) { d = null; }
  if (!r.ok || (d && d.error)) throw new Error(mensagemErroIa(r.status, d));
  return d;
}

// Traduz a recusa do proxy da IA em uma mensagem que diga o que fazer (antes aparecia "Erro ao gerar: .").
function mensagemErroIa(status, d) {
  const e = d && d.error;
  const detalhe = String((e && (e.message || e.type)) || e || '').slice(0, 200);
  if (status === 401 || status === 403) {
    return `a IA recusou o seu login (HTTP ${status}). Se o seu e-mail mudou de domínio, ele precisa ser liberado no proxy da IA${detalhe ? ' (' + detalhe + ')' : ''}`;
  }
  return `a IA não respondeu (HTTP ${status})${detalhe ? ': ' + detalhe : ''}`;
}

// Header do Azure DevOps: sempre Bearer com o token Entra do usuário.
async function authHeader() {
  await ensureAuth();
  if (!msalReady) throw new Error('login Coopertec pendente; recarregue a página e entre com a sua conta');
  return 'Bearer ' + await getDevOpsToken();
}

