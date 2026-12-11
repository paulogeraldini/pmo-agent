// S2 (estado central): duas pessoas, em navegadores diferentes, veem os mesmos números.
// A API de verdade (api/lib) atende as chamadas do board; só o armazenamento é em memória e o
// login é substituído. Cada pessoa é um contexto de navegador separado (localStorage próprio).
import { test, expect } from '@playwright/test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { criarRotas } = require('../api/lib/rotas');
const { criarArmazenamentoMemoria } = require('../api/lib/armazenamento-memoria');

const HOST_DO_BOARD = new URL(process.env.BASE_URL || 'http://localhost:4173').host;
const CARD = 'Validar regra de cálculo de tarifa';

function criarServidor() {
  const armazenamento = criarArmazenamentoMemoria();
  const rotas = criarRotas({
    armazenamento,
    verificar: async (token) => {
      if (token !== 'token-de-demonstracao') throw new Error('token inválido');
      return { id: 'demo', nome: 'Pessoa de demonstração', email: 'demo@exemplo.com' };
    },
  });
  const servidor = { armazenamento, fora: false, chamadas: 0 };
  servidor.ligar = (context) =>
    context.route('**/api/**', async (route) => {
      servidor.chamadas++;
      if (servidor.fora) return route.fulfill({ status: 503, contentType: 'application/json', body: '{"erro":"fora do ar"}' });
      const req = route.request();
      const url = new URL(req.url());
      const r = await rotas.tratar({
        method: req.method(),
        rota: url.pathname.replace(/^\/api\//, ''),
        headers: req.headers(),
        query: Object.fromEntries(url.searchParams),
        body: req.postData() ? JSON.parse(req.postData()) : undefined,
      });
      return route.fulfill({ status: r.status, contentType: 'application/json', body: JSON.stringify(r.corpo) });
    });
  return servidor;
}

async function novaPessoa(browser, servidor) {
  const context = await browser.newContext({ locale: 'pt-BR', timezoneId: 'America/Sao_Paulo', viewport: { width: 1440, height: 900 } });
  await servidor.ligar(context);
  const page = await context.newPage();
  const erros = [];
  page.on('pageerror', (e) => erros.push(e.message));
  await page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());
  await page.goto('/?demo=1');
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('.card').first()).toBeVisible();
  return { context, page, erros };
}

const kpis = (page) => page.locator('#sprint-kpis').innerText();
const sincronizar = (page) => page.evaluate(() => sincronizarEstado(true));
const abrirSprint = async (page) => {
  await page.locator('#tab-btn-sprint').click();
  await expect(page.locator('#sprint-kpis')).not.toBeEmpty();
};

test('duas pessoas em máquinas diferentes veem exatamente os mesmos KPIs da sprint', async ({ browser }) => {
  const servidor = criarServidor();
  const ana = await novaPessoa(browser, servidor);
  const beto = await novaPessoa(browser, servidor);

  // A Ana move um card para Concluído; o movimento sobe para o servidor.
  await ana.page.locator('.card', { hasText: CARD }).click();
  await ana.page.locator('#modal .btn-move', { hasText: 'Concluído' }).click();
  await expect.poll(() => [...servidor.armazenamento._movimentos.values()].some((m) => m.source === 'manual' && m.toCol === 4)).toBe(true);
  await ana.page.keyboard.press('Escape');

  // Ao abrir a aba Sprint, a Ana importa o histórico do DevOps uma vez e ele sobe para o servidor.
  await abrirSprint(ana.page);
  const daOrigemDevops = () => [...servidor.armazenamento._movimentos.values()].filter((m) => m.source === 'devops').length;
  await expect.poll(daOrigemDevops).toBeGreaterThan(0);

  // O Beto nunca mexeu nesse card: tudo o que ele vê vem do servidor, e ele não reimporta do DevOps.
  await sincronizar(beto.page);
  await abrirSprint(beto.page);
  await sincronizar(ana.page);
  await expect.poll(async () => (await kpis(beto.page)) === (await kpis(ana.page))).toBe(true);

  const doBeto = await kpis(beto.page);
  expect(doBeto).toMatch(/concluído/i);
  const concluidos = Number(await beto.page.locator('#sprint-kpis .kpi-done .kpi-num').innerText());
  expect(concluidos).toBeGreaterThanOrEqual(1);
  // a importação consulta o histórico (/updates) de cada item; o Beto não precisa fazer isso
  const leuHistoricoDoDevops = (await beto.page.evaluate(() => window.__pmoDemo.calls)).some((c) => c.url.includes('/updates'));
  expect(leuHistoricoDoDevops).toBe(false);
  expect((await ana.page.evaluate(() => window.__pmoDemo.calls)).some((c) => c.url.includes('/updates'))).toBe(true);

  expect(ana.erros).toEqual([]);
  expect(beto.erros).toEqual([]);
  await ana.context.close();
  await beto.context.close();
});

test('apelido cadastrado por uma pessoa aparece para a outra', async ({ browser }) => {
  const servidor = criarServidor();
  const ana = await novaPessoa(browser, servidor);
  const beto = await novaPessoa(browser, servidor);

  await ana.page.evaluate(() => openAliasesModal());
  await ana.page.locator('#alias-name-in').fill('Carla');
  await ana.page.locator('#alias-email-in').fill('carla@exemplo.com');
  await ana.page.getByRole('button', { name: '+ Adicionar' }).click();
  await expect.poll(async () => (await servidor.armazenamento.lerDoc('apelidos'))?.Carla).toBe('carla@exemplo.com');

  await sincronizar(beto.page);
  await beto.page.evaluate(() => openAliasesModal());
  await expect(beto.page.locator('#alias-list')).toContainText('Carla');
  await expect(beto.page.locator('#alias-list')).toContainText('carla@exemplo.com');

  // remover também vale para todos
  await ana.page.evaluate(() => removeAlias('Carla'));
  await expect.poll(async () => (await servidor.armazenamento.lerDoc('apelidos'))?.Carla).toBeUndefined();
  await sincronizar(beto.page);
  await expect(beto.page.locator('#alias-list')).not.toContainText('Carla');

  await ana.context.close();
  await beto.context.close();
});

test('regras do board (WIP e dias parado) editadas por uma pessoa valem para todos', async ({ browser }) => {
  const servidor = criarServidor();
  const ana = await novaPessoa(browser, servidor);
  const beto = await novaPessoa(browser, servidor);

  await ana.page.evaluate(() => openAliasesModal());
  await ana.page.locator('#regra-wip-1').fill('2');
  await ana.page.locator('#regra-parado-alerta').fill('2');
  await ana.page.locator('#regra-parado-critico').fill('4');
  await ana.page.getByRole('button', { name: 'Salvar regras' }).click();
  await expect(ana.page.locator('#regras-status')).toHaveText('Regras salvas para todo o time.');

  await sincronizar(beto.page);
  expect(await beto.page.evaluate(() => [WIP_LIMITS[1], STALE_WARN_DAYS, STALE_DANGER_DAYS])).toEqual([2, 2, 4]);
  await beto.page.evaluate(() => openAliasesModal());
  await expect(beto.page.locator('#regra-wip-1')).toHaveValue('2');

  // regra inválida é recusada pelo servidor e a mensagem aparece
  await ana.page.locator('#regra-parado-critico').fill('1');
  await ana.page.getByRole('button', { name: 'Salvar regras' }).click();
  await expect(ana.page.locator('#regras-status')).toContainText('Não foi possível salvar');
  expect(await servidor.armazenamento.lerDoc('regras')).toMatchObject({ staleDangerDays: 4 });

  await ana.context.close();
  await beto.context.close();
});

test('com o servidor fora do ar o movimento fica na fila e sobe sozinho quando ele volta', async ({ browser }) => {
  const servidor = criarServidor();
  const ana = await novaPessoa(browser, servidor);
  servidor.fora = true;

  await ana.page.locator('.card', { hasText: CARD }).click();
  await ana.page.locator('#modal .btn-move', { hasText: 'Concluído' }).click();
  await expect(ana.page.locator('.col', { has: ana.page.locator('.col-title', { hasText: /^Concluído$/ }) }).locator('.card', { hasText: CARD })).toBeVisible();
  await expect.poll(() => ana.page.evaluate(() => lerFila().length)).toBe(1);
  expect(servidor.armazenamento._movimentos.size).toBe(0);

  servidor.fora = false;
  await sincronizar(ana.page);
  await expect.poll(() => ana.page.evaluate(() => lerFila().length)).toBe(0);
  expect([...servidor.armazenamento._movimentos.values()].filter((m) => m.source === 'manual' && m.id).length).toBe(1);

  await ana.context.close();
});

test('histórico que já existia no navegador sobe para o time na primeira sincronização, sem duplicar', async ({ browser }) => {
  const servidor = criarServidor();
  const context = await browser.newContext({ locale: 'pt-BR', timezoneId: 'America/Sao_Paulo' });
  await servidor.ligar(context);
  const page = await context.newPage();
  await page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());
  // histórico de antes do S2, guardado só neste navegador
  const antigo = [
    { ts: Date.now() - 3 * 3600 * 1000, id: 9001, title: 'Card antigo A', fromCol: 0, toCol: 1, toColName: 'Em Andamento', areaShort: 'Financeiro', assignedTo: 'Ana Exemplo', source: 'manual' },
    { ts: Date.now() - 2 * 3600 * 1000, id: 9002, title: 'Card antigo B', fromCol: 1, toCol: 4, toColName: 'Concluído', areaShort: 'Cobrança', assignedTo: 'Beto Exemplo', source: 'manual' },
  ];
  await page.addInitScript((m) => { if (!localStorage.getItem('pmo_sprint_moves')) localStorage.setItem('pmo_sprint_moves', JSON.stringify(m)); }, antigo);
  await page.goto('/?demo=1');
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('.card').first()).toBeVisible();

  await expect.poll(() => servidor.armazenamento._movimentos.size).toBe(2);
  await sincronizar(page);
  await sincronizar(page);
  expect(servidor.armazenamento._movimentos.size).toBe(2);
  const local = await page.evaluate(() => JSON.parse(localStorage.getItem('pmo_sprint_moves')).map((m) => m.id).sort());
  expect(local).toEqual([9001, 9002]);

  await context.close();
});

test('limpar o histórico no navegador não apaga o histórico do time', async ({ browser }) => {
  const servidor = criarServidor();
  const ana = await novaPessoa(browser, servidor);
  await ana.page.locator('.card', { hasText: CARD }).click();
  await ana.page.locator('#modal .btn-move', { hasText: 'Concluído' }).click();
  await expect.poll(() => servidor.armazenamento._movimentos.size).toBeGreaterThan(0);
  const antes = servidor.armazenamento._movimentos.size;

  ana.page.on('dialog', (d) => d.accept());
  await ana.page.evaluate(() => clearSprintData());
  await sincronizar(ana.page);
  expect(servidor.armazenamento._movimentos.size).toBe(antes);
  const local = await ana.page.evaluate(() => loadSprintMoves().length);
  expect(local).toBeGreaterThan(0); // a cópia voltou do servidor

  await ana.context.close();
});

test('texto do histórico que vem do servidor aparece como texto, nunca como código', async ({ browser }) => {
  const servidor = criarServidor();
  const maldoso = '<img src=x onerror="window.__xss=1">';
  // grava direto no armazenamento (como se alguém tivesse gravado fora da API): o board não pode confiar nele
  await servidor.armazenamento.upsertMovimentos([{
    partitionKey: `m-${new Date().toISOString().slice(0, 7)}`, rowKey: 'xss|1|0|1|manual',
    ts: Date.now() - 1000, id: 777, title: maldoso, fromCol: 0, toCol: 1, toColName: maldoso,
    areaShort: maldoso, assignedTo: maldoso, source: 'manual', author: maldoso,
  }]);
  const ana = await novaPessoa(browser, servidor);
  await sincronizar(ana.page);
  await abrirSprint(ana.page);
  await expect(ana.page.locator('#tab-sprint')).toContainText('<img src=x onerror=');
  expect(await ana.page.evaluate(() => window.__xss)).toBeUndefined();
  expect(await ana.page.locator('#tab-sprint img[src="x"]').count()).toBe(0);
  expect(ana.erros).toEqual([]);
  await ana.context.close();
});
