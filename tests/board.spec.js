// Fluxos principais do board, em modo demonstração (sem login e sem Azure DevOps reais).
import { test, expect } from '@playwright/test';

const COLUNAS = ['Backlog', 'Em Andamento', 'Impedido', 'Impedido QA', 'Concluído'];
const HOST_DO_BOARD = new URL(process.env.BASE_URL || 'http://localhost:4173').host;

// Isola o teste: só o próprio board responde; qualquer outro endereço é bloqueado
// (a biblioteca de login vem do CDN e é substituída no modo demonstração).
const isolar = (page) => page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());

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

// Brecha conhecida (diagnóstico do roadmap): títulos entram no HTML sem escape.
// Este teste documenta o problema e falha de propósito até o item S1 corrigir.
// Quando S1 corrigir, o Playwright avisa que ele "passou inesperadamente": aí é só remover o test.fail.
test('título malicioso não executa script', async ({ page }) => {
  test.fail(true, 'corrigido no item S1 do roadmap');
  await abrirBoard(page, {
    antesDeConectar: () => {
      const id = 9900;
      window.__pmoDemo.store.set(id, {
        id,
        fields: {
          'System.Id': id,
          'System.Title': '<img src=x onerror="window.__xss=1">Card com título malicioso',
          'System.State': 'To Do',
          'System.WorkItemType': 'Task',
          'System.AreaPath': 'Dados e Business Intelligence\\Financeiro',
          'System.ChangedDate': new Date().toISOString(),
        },
        updates: [],
      });
    },
  });
  await page.waitForTimeout(300);
  expect(await page.evaluate(() => window.__xss)).toBeUndefined();
});

test('sem ?demo=1 o board não ativa dados fictícios', async ({ page }) => {
  await isolar(page);
  await page.goto('/');
  await expect(page.locator('#setup-view')).toBeVisible();
  await expect(page.locator('#demo-banner')).toHaveCount(0);
  expect(await page.evaluate(() => typeof window.__pmoDemo)).toBe('undefined');
});
