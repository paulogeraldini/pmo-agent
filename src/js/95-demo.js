// ── MODO DEMONSTRAÇÃO (F4) ───────────────────────────────
// Ativado só com ?demo=1 na URL. Substitui o login (MSAL), o Azure DevOps e a
// API do Claude por dados fictícios em memória, sem nenhuma chamada externa.
// Usado pelos testes automatizados e pelas prévias de cada pull request.
// Nada aqui roda no uso normal do board.
(function () {
  if (!new URLSearchParams(window.location.search).has('demo')) return;

  const AREA_ROOT = 'Dados e Business Intelligence';
  const now = Date.now();
  const daysAgo = (d) => new Date(now - d * 86400000).toISOString();

  const areas = {
    name: AREA_ROOT,
    children: ['Financeiro', 'Comercial e IM', 'Contabilidade', 'Operacional', 'Cobrança'].map((name) => ({ name })),
  };
  const iterationsTree = {
    name: AREA_ROOT,
    children: [{ name: 'Sprint 24', id: 24 }, { name: 'Sprint 25', id: 25 }],
  };

  const pessoa = (displayName) => ({ displayName, uniqueName: displayName.toLowerCase().replace(/[^a-z]+/g, '.') + '@exemplo.com' });
  const store = new Map();
  let nextId = 9001;
  const add = (title, state, area, assignee, priority, tags, changedDaysAgo, type) => {
    const id = nextId++;
    store.set(id, {
      id,
      fields: {
        'System.Id': id,
        'System.Title': title,
        'System.State': state,
        'System.WorkItemType': type || 'Task',
        'Microsoft.VSTS.Common.Priority': priority,
        'System.AreaPath': `${AREA_ROOT}\\${area}`,
        'System.AssignedTo': assignee ? pessoa(assignee) : undefined,
        'Custom.HorasOriginais': 4,
        'System.Tags': tags,
        'System.ChangedDate': daysAgo(changedDaysAgo),
      },
      updates: [
        { fields: { 'System.State': { newValue: 'To Do' }, 'System.ChangedDate': { newValue: daysAgo(changedDaysAgo + 3) } } },
        ...(state === 'To Do' ? [] : [{ fields: { 'System.State': { oldValue: 'To Do', newValue: state }, 'System.ChangedDate': { newValue: daysAgo(changedDaysAgo) } } }]),
      ],
    });
  };
  add('Painel de inadimplência por faixa de atraso', 'To Do', 'Cobrança', 'Ana Exemplo', 2, 'novo-recurso', 1);
  add('Ajustar medida de saldo médio no relatório comercial', 'To Do', 'Comercial e IM', 'Bruno Exemplo', 3, 'melhoria', 2);
  add('Extração mensal para conciliação contábil', 'In Progress', 'Contabilidade', 'Carla Exemplo', 2, 'suporte', 1);
  add('Corrigir atualização do dataset de transações', 'In Progress', 'Operacional', 'Ana Exemplo', 1, 'bug', 5);
  add('Validar regra de cálculo de tarifa', 'Impedido', 'Financeiro', 'Bruno Exemplo', 2, 'análise', 8);
  add('Homologar novo layout de faturas', 'Impedido QA', 'Financeiro', 'Carla Exemplo', 3, 'melhoria', 2);
  add('Documentar indicadores do playbook', 'Done', 'Financeiro', 'Ana Exemplo', 4, 'análise', 3);
  add('Carga histórica de cobranças 2025', 'Done', 'Cobrança', null, 3, '', 6);
  add('Portal de indicadores da diretoria', 'Backlog', 'Financeiro', null, 2, '', 4, 'Product Backlog Item');

  const calls = [];
  const json = (body, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  const wiResource = (w) => ({ id: w.id, fields: Object.fromEntries(Object.entries(w.fields).filter(([, v]) => v !== undefined)) });

  function devops(method, url, body) {
    const path = new URL(url).pathname;
    if (path.endsWith('/classificationnodes/areas')) return json(areas);
    if (path.endsWith('/classificationnodes/iterations')) return json(iterationsTree);
    if (path.endsWith('/_apis/wit/wiql')) {
      const q = (body && body.query) || '';
      const onlyPbi = q.includes("[System.WorkItemType]='Product Backlog Item'");
      const ids = [...store.values()]
        .filter((w) => !onlyPbi || w.fields['System.WorkItemType'] === 'Product Backlog Item')
        .map((w) => ({ id: w.id }));
      return json({ workItems: ids });
    }
    if (path.endsWith('/_apis/wit/workitems') && method === 'GET') {
      const ids = (new URL(url).searchParams.get('ids') || '').split(',').map(Number);
      return json({ value: ids.filter((id) => store.has(id)).map((id) => wiResource(store.get(id))) });
    }
    const upd = path.match(/\/workitems\/(\d+)\/updates$/);
    if (upd) return json({ value: (store.get(Number(upd[1])) || { updates: [] }).updates });
    const one = path.match(/\/workitems\/(\d+)$/);
    if (one && method === 'PATCH') {
      const w = store.get(Number(one[1]));
      if (!w) return json({ message: 'não encontrado' }, 404);
      for (const op of body || []) {
        if (op.path && op.path.startsWith('/fields/')) w.fields[op.path.slice(8)] = op.value;
      }
      w.fields['System.ChangedDate'] = new Date().toISOString();
      return json(wiResource(w));
    }
    const create = path.match(/\/workitems\/%24(.+)$|\/workitems\/\$(.+)$/);
    if (create && method === 'POST') {
      const type = decodeURIComponent(create[1] || create[2]);
      const id = nextId++;
      const fields = { 'System.Id': id, 'System.WorkItemType': type, 'System.State': 'To Do', 'System.ChangedDate': new Date().toISOString() };
      for (const op of body || []) if (op.path && op.path.startsWith('/fields/')) fields[op.path.slice(8)] = op.value;
      store.set(id, { id, fields, updates: [] });
      return json({ id, fields });
    }
    return json({ message: `rota de demonstração não prevista: ${method} ${path}` }, 404);
  }

  function claude(body) {
    const pedido = ((body && body.messages && body.messages[0] && body.messages[0].content) || '').toString();
    const card = {
      title: pedido.slice(0, 70) || 'Demanda de demonstração',
      description: 'Card gerado no modo demonstração, sem chamar a IA.',
      priority: '2',
      areaPath: `${AREA_ROOT}\\Financeiro`,
      assignedToAlias: null,
      workItemType: 'Task',
      iteration: null,
      pbiId: null,
      tags: ['análise'],
    };
    return json({ content: [{ type: 'text', text: JSON.stringify(card) }] });
  }

  const realFetch = window.fetch.bind(window);
  window.fetch = async (input, init = {}) => {
    const url = typeof input === 'string' ? input : input.url;
    const method = (init.method || 'GET').toUpperCase();
    let body = null;
    try { body = init.body ? JSON.parse(init.body) : null; } catch (e) { body = init.body; }
    if (url.startsWith('https://dev.azure.com/')) { calls.push({ method, url, body }); return devops(method, url, body); }
    if (url === CLAUDE_PROXY_URL || url.startsWith('https://api.anthropic.com/')) { calls.push({ method, url, body }); return claude(body); }
    return realFetch(input, init);
  };

  const account = { username: 'demo@exemplo.com', name: 'Pessoa de demonstração' };
  class InteractionRequiredAuthError extends Error {}
  window.msal = {
    InteractionRequiredAuthError,
    PublicClientApplication: class {
      async initialize() {}
      async handleRedirectPromise() { return null; }
      getActiveAccount() { return account; }
      getAllAccounts() { return [account]; }
      setActiveAccount() {}
      async loginRedirect() {}
      async acquireTokenSilent() { return { accessToken: 'token-de-demonstracao' }; }
      async acquireTokenPopup() { return { accessToken: 'token-de-demonstracao' }; }
    },
  };

  window.__pmoDemo = { calls, store };

  const showBanner = () => {
    const el = document.createElement('div');
    el.id = 'demo-banner';
    el.setAttribute('role', 'status');
    el.textContent = 'Modo demonstração: dados fictícios, nada é gravado no Azure DevOps.';
    el.style.cssText = 'position:fixed;left:50%;bottom:12px;transform:translateX(-50%);z-index:3000;background:#2a2410;color:#fcd34d;border:1px solid #5a4a14;border-radius:8px;padding:6px 14px;font-size:12px';
    document.body.appendChild(el);
  };
  if (document.body) showBanner(); else document.addEventListener('DOMContentLoaded', showBanner);
})();

