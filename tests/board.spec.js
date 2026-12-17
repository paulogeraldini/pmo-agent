// Fluxos principais do board, em modo demonstração (sem login e sem Azure DevOps reais).
import { test, expect } from '@playwright/test';

const COLUNAS = ['Backlog', 'Em Andamento', 'Impedido', 'Impedido QA', 'Concluído'];
const HOST_DO_BOARD = new URL(process.env.BASE_URL || 'http://localhost:4173').host;

// Isola o teste: só o próprio board responde; qualquer outro endereço é bloqueado
// (a biblioteca de login vem do CDN e é substituída no modo demonstração).
// A API do próprio board também não é chamada de verdade: nas prévias ela é a mesma da produção,
// e uma página fechada no meio de uma chamada vira erro 500 no Application Insights e alerta falso no grupo.
const isolar = async (page) => {
  await page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());
  await page.route('**/api/**', (route) => route.fulfill({ status: 503, contentType: 'application/json', body: '{"erro":"API desligada no teste"}' }));
};

async function abrirBoard(page, { antesDeConectar } = {}) {
  const erros = [];
  page.on('pageerror', (e) => erros.push(e.message));
  await isolar(page);
  await page.goto('/?demo=1');
  await expect(page.locator('#demo-banner')).toBeVisible();
  if (antesDeConectar) await page.evaluate(antesDeConectar);
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('#board-view')).toBeVisible();
  await expect(page.locator('.card').first()).toBeVisible();
  return erros;
}

const chamadas = (page) => page.evaluate(() => window.__pmoDemo.calls);

test('conecta e mostra as cinco colunas com os cards', async ({ page }) => {
  const erros = await abrirBoard(page);
  await expect(page.locator('.col-title')).toHaveText(COLUNAS);
  await expect(page.locator('.card')).toHaveCount(9);
  await expect(page.locator('#proj-name')).toHaveText('Dados e Business Intelligence');
  expect(erros).toEqual([]);
});

test('filtra por responsável', async ({ page }) => {
  await abrirBoard(page);
  await page.locator('#filter-assignee').selectOption({ label: 'Ana Exemplo' });
  await expect(page.locator('.card')).toHaveCount(3);
  await page.locator('#filter-assignee').selectOption({ label: 'Todos' });
  await expect(page.locator('.card')).toHaveCount(9);
});

test('move um card pelo detalhe e grava o novo estado no DevOps', async ({ page }) => {
  await abrirBoard(page);
  await page.locator('.card', { hasText: 'Validar regra de cálculo de tarifa' }).click();
  await expect(page.locator('#modal')).toHaveClass(/open/);
  await page.locator('#modal .btn-move', { hasText: 'Concluído' }).click();

  const patch = (await chamadas(page)).find((c) => c.method === 'PATCH');
  expect(patch.body).toEqual([{ op: 'add', path: '/fields/System.State', value: 'Done' }]);

  const colunaConcluido = page.locator('.col', { has: page.locator('.col-title', { hasText: /^Concluído$/ }) });
  await expect(colunaConcluido.locator('.card', { hasText: 'Validar regra de cálculo de tarifa' })).toBeVisible();
});

test('cria um card com a IA e envia para o DevOps', async ({ page }) => {
  await abrirBoard(page);
  await page.locator('#ai-input').fill('Revisar conciliação de tarifas do mês para o Financeiro');
  await page.getByRole('button', { name: /Gerar task/ }).click();
  await expect(page.locator('.preview-title')).toHaveText('Revisar conciliação de tarifas do mês para o Financeiro');

  await page.locator('#pf-hours').fill('3');
  await page.getByRole('button', { name: 'Criar no Azure DevOps' }).click();
  await expect(page.locator('#ai-preview')).toContainText('criado com sucesso');

  const ia = (await chamadas(page)).find((c) => c.url.includes('/api/claude'));
  expect(ia.body.model).toBe('claude-sonnet-5-5');

  const post = (await chamadas(page)).find((c) => c.method === 'POST' && c.url.includes('/workitems/'));
  expect(post.body).toEqual(
    expect.arrayContaining([
      { op: 'add', path: '/fields/System.Title', value: 'Revisar conciliação de tarifas do mês para o Financeiro' },
      { op: 'add', path: '/fields/Custom.HorasOriginais', value: 3 },
    ])
  );
});

test('abre a aba Sprint com indicadores', async ({ page }) => {
  await abrirBoard(page);
  await page.locator('#tab-btn-sprint').click();
  await expect(page.locator('#tab-sprint')).toBeVisible();
  await expect(page.locator('#sprint-kpis')).not.toBeEmpty();
});

test('sem ?demo=1 o board não ativa dados fictícios', async ({ page }) => {
  await isolar(page);
  await page.goto('/');
  await expect(page.locator('#setup-view')).toBeVisible();
  await expect(page.locator('#demo-banner')).toHaveCount(0);
  expect(await page.evaluate(() => typeof window.__pmoDemo)).toBe('undefined');
});

test('apelido com o domínio antigo (@coopertec) atribui o card no domínio novo (@coopercard)', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  const r = await page.evaluate(() => {
    aliases['Ana Antiga'] = 'ana.antiga@coopertec.com.br';
    return {
      antigo: resolveAlias('Ana Antiga'),
      padrao: resolveAlias('Gabriel'),
      direto: resolveAlias('beto@CooperTec.com.br'),
      outro: resolveAlias('carla@exemplo.com'),
      gravado: aliases['Ana Antiga'],
    };
  });
  expect(r.antigo).toBe('ana.antiga@coopercard.com.br');
  expect(r.padrao).toBe('gabriel.preste@coopercard.com.br');
  expect(r.direto).toBe('beto@coopercard.com.br');
  expect(r.outro).toBe('carla@exemplo.com');
  expect(r.gravado).toBe('ana.antiga@coopertec.com.br'); // o apelido salvo não é alterado
});

// Erro visto em 15/12/2026: "monitor_window_timeout: Token acquisition in iframe failed due to timeout".
// A renovação silenciosa (iframe) falha com BrowserAuthError, que não é InteractionRequiredAuthError;
// o board deve abrir o login interativo em vez de mostrar "Falha na conexão".
const simularFalhaSilenciosa = async (codigo) => {
  while (typeof msalReady === 'undefined' || !msalReady) await new Promise((r) => setTimeout(r, 20));
  const silencioso = msalInstance.acquireTokenSilent.bind(msalInstance);
  const popup = msalInstance.acquireTokenPopup.bind(msalInstance);
  window.__login = { popups: 0, redirects: 0, falhou: false };
  msalInstance.acquireTokenSilent = async (req) => {
    if (!window.__login.falhou) {
      window.__login.falhou = true;
      const e = new Error(codigo + ': Token acquisition in iframe failed due to timeout.');
      e.errorCode = codigo;
      throw e;
    }
    return silencioso(req);
  };
  msalInstance.acquireTokenPopup = async (req) => { window.__login.popups++; return popup(req); };
  msalInstance.acquireTokenRedirect = async () => { window.__login.redirects++; };
};

test('renovação silenciosa com timeout do iframe abre o login em janela e conecta', async ({ page }) => {
  const erros = [];
  page.on('pageerror', (e) => erros.push(e.message));
  await isolar(page);
  await page.goto('/?demo=1');
  await page.evaluate(simularFalhaSilenciosa, 'monitor_window_timeout');
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('#board-view')).toBeVisible();
  const login = await page.evaluate(() => window.__login);
  expect(login).toEqual({ popups: 1, redirects: 0, falhou: true });
  await expect(page.locator('.card')).toHaveCount(9);
  expect(erros).toEqual([]);
});

test('erro de login que não pede interação continua aparecendo na tela', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  await page.evaluate(simularFalhaSilenciosa, 'network_error');
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('#conn-status')).toContainText('network_error');
  expect(await page.evaluate(() => window.__login.popups)).toBe(0);
});

test('janela de login bloqueada pelo navegador cai para o login por redirecionamento', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  await page.evaluate(simularFalhaSilenciosa, 'monitor_window_timeout');
  await page.evaluate(() => {
    msalInstance.acquireTokenPopup = async () => {
      window.__login.popups++;
      const e = new Error('popup_window_error'); e.errorCode = 'popup_window_error'; throw e;
    };
  });
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('#conn-status')).toContainText('abrindo o login da Coopertec');
  expect(await page.evaluate(() => window.__login)).toEqual({ popups: 1, redirects: 1, falhou: true });
});

test('quando o proxy da IA recusa o login, o board mostra o motivo e o que fazer', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  await page.evaluate(() => {
    const anterior = window.fetch;
    window.fetch = async (input, init) => {
      const url = typeof input === 'string' ? input : input.url;
      if (url === CLAUDE_PROXY_URL) return new Response(JSON.stringify({ error: 'forbidden' }), { status: 403, headers: { 'Content-Type': 'application/json' } });
      return anterior(input, init);
    };
  });
  await page.evaluate(async () => { document.getElementById('ai-input').value = 'teste de recusa da IA'; await generateCard(); });
  const msg = page.locator('#ai-preview');
  await expect(msg).toContainText('a IA recusou o seu login (HTTP 403)');
  await expect(msg).toContainText('forbidden');
  await expect(msg).not.toContainText('Erro ao gerar: .');
});

test('responsável desconhecido no DevOps: tenta de novo com o outro domínio de e-mail', async ({ page }) => {
  await abrirBoard(page);
  await page.evaluate(() => {
    const anterior = window.fetch;
    window.fetch = async (input, init = {}) => {
      const url = typeof input === 'string' ? input : input.url;
      if ((init.method || '').toUpperCase() === 'POST' && url.includes('/_apis/wit/workitems/')) {
        const corpo = JSON.parse(init.body);
        const resp = corpo.find((o) => o.path === '/fields/System.AssignedTo');
        if (resp && /@coopercard\.com\.br$/.test(resp.value)) {
          window.__pmoDemo.calls.push({ method: 'POST', url, body: corpo, recusado: true });
          return new Response(JSON.stringify({ message: "The identity value 'x' for field 'Assigned To' is an unknown identity." }), { status: 400, headers: { 'Content-Type': 'application/json' } });
        }
      }
      return anterior(input, init);
    };
  });
  await page.locator('#ai-input').fill('Atualizar o painel de cobrança para o Gabriel');
  await page.getByRole('button', { name: /Gerar task/ }).click();
  await expect(page.locator('.preview-title')).toBeVisible();
  await page.evaluate(() => { pending._resolvedEmail = resolveAlias('Gabriel'); });
  await page.locator('#pf-hours').fill('2');
  await page.getByRole('button', { name: 'Criar no Azure DevOps' }).click();
  await expect(page.locator('#ai-preview')).toContainText('criado com sucesso');
  const posts = (await chamadas(page)).filter((c) => c.method === 'POST' && c.url.includes('/workitems/'));
  const valor = (c) => c.body.find((o) => o.path === '/fields/System.AssignedTo').value;
  expect(valor(posts[0])).toBe('gabriel.preste@coopercard.com.br');
  expect(posts[0].recusado).toBe(true);
  expect(valor(posts[posts.length - 1])).toBe('gabriel.preste@coopertec.com.br');
});

test('PBI criado pelo board leva Categoria do PBI e horas no esforço (não em Horas Originais)', async ({ page }) => {
  await abrirBoard(page);
  await page.locator('#ai-input').fill('Novo dashboard de inadimplência para a Cobrança');
  await page.getByRole('button', { name: /Gerar task/ }).click();
  await expect(page.locator('.preview-title')).toBeVisible();
  await page.locator('#pf-type').selectOption('Product Backlog Item');
  await expect(page.locator('#pf-categoria')).toHaveValue('Melhoria');
  await page.locator('#pf-categoria').selectOption('Cartão');
  await page.locator('#pf-hours').fill('8');
  await page.getByRole('button', { name: 'Criar no Azure DevOps' }).click();
  await expect(page.locator('#ai-preview')).toContainText('criado com sucesso');
  const post = (await chamadas(page)).filter((c) => c.method === 'POST' && c.url.includes('/workitems/')).pop();
  expect(decodeURIComponent(post.url)).toContain('$Product Backlog Item');
  expect(post.body).toEqual(expect.arrayContaining([
    { op: 'add', path: '/fields/Custom.CategoriadoPBI', value: 'Cartão' },
    { op: 'add', path: '/fields/Microsoft.VSTS.Scheduling.Effort', value: 8 },
  ]));
  expect(post.body.some((o) => o.path === '/fields/Custom.HorasOriginais')).toBe(false);
});

test('aba de responsáveis traz os quatro do time com seus apelidos', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  const r = await page.evaluate(() => {
    renderAliases();
    return {
      texto: document.getElementById('alias-list').innerText,
      paulo: resolveAlias('paulo'), gabriel: resolveAlias('Gabriel'), matheus: resolveAlias('MATHEUS'), sadraque: resolveAlias('sadraque'),
    };
  });
  for (const nome of ['Paulo', 'Gabriel', 'Matheus', 'Sadraque']) expect(r.texto).toContain(nome);
  expect(r.paulo).toBe('paulo.geraldini@coopercard.com.br');
  expect(r.gabriel).toBe('gabriel.preste@coopercard.com.br');
  expect(r.matheus).toBe('matheus.nogaroli@coopercard.com.br');
  expect(r.sadraque).toBe('sadraque.sampaio@coopercard.com.br');
});

// M3: botão "Concluir" do card no Teams abre o board com ?concluir=<id>
const idDemo = async (page, titulo) => {
  await isolar(page);
  await page.goto('/?demo=1');
  return page.evaluate((t) => [...window.__pmoDemo.store.values()].find((w) => w.fields['System.Title'] === t).id, titulo);
};

test('link ?concluir= conecta sozinho, pede confirmação e conclui o card', async ({ page }) => {
  const id = await idDemo(page, 'Validar regra de cálculo de tarifa');
  await page.goto(`/?demo=1&concluir=${id}`);
  await expect(page.locator('#modal')).toHaveClass(/open/);
  await expect(page.locator('#m-title')).toHaveText(`Concluir o card #${id}?`);
  await expect(page).not.toHaveURL(/concluir=/);
  await page.locator('#btn-confirmar-conclusao').click();
  const patch = (await chamadas(page)).find((c) => c.method === 'PATCH' && c.url.includes(`/workitems/${id}`));
  expect(patch.body).toEqual([{ op: 'add', path: '/fields/System.State', value: 'Done' }]);
  const colunaConcluido = page.locator('.col', { has: page.locator('.col-title', { hasText: /^Concluído$/ }) });
  await expect(colunaConcluido.locator('.card', { hasText: 'Validar regra de cálculo de tarifa' })).toBeVisible();
});

test('link ?concluir= de card que não está aberto no board avisa sem mudar nada', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1&concluir=99999');
  await expect(page.locator('#modal')).toHaveClass(/open/);
  await expect(page.locator('#m-body')).toContainText('não está entre os cards abertos');
  expect((await chamadas(page)).some((c) => c.method === 'PATCH')).toBe(false);
});

test('link ?card= abre o card com as opções de mover (Reabrir da conclusão automática)', async ({ page }) => {
  const id = await idDemo(page, 'Validar regra de cálculo de tarifa');
  await page.goto(`/?demo=1&card=${id}`);
  await expect(page.locator('#modal')).toHaveClass(/open/);
  await expect(page.locator('#m-title')).toHaveText('Validar regra de cálculo de tarifa');
  await expect(page.locator('#modal .btn-move', { hasText: 'Em Andamento' })).toBeVisible();
});
