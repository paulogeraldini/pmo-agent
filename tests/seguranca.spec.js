// S1 — blindagem: texto de fora não executa script, segredos não ficam no navegador e a página só fala com quem deve.
import { test, expect } from '@playwright/test';

const HOST_DO_BOARD = new URL(process.env.BASE_URL || 'http://localhost:4173').host;
// Isola o teste: só o próprio board responde; qualquer outro endereço é bloqueado
// (a biblioteca de login vem do CDN e é substituída no modo demonstração).
// A API do próprio board também não é chamada de verdade: nas prévias ela é a mesma da produção,
// e uma página fechada no meio de uma chamada vira erro 500 no Application Insights e alerta falso no grupo.
const isolar = async (page) => {
  await page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());
  await page.route('**/api/**', (route) => route.fulfill({ status: 503, contentType: 'application/json', body: '{"erro":"API desligada no teste"}' }));
};

const ATAQUE = (campo) => `<img src=x onerror="window.__xss=(window.__xss||[]).concat('${campo}')">`;

// Card fictício com código malicioso em todos os campos que vêm do Azure DevOps
function plantarCardMalicioso(ataques) {
  const id = 9900;
  window.__pmoDemo.store.set(id, {
    id,
    fields: {
      'System.Id': id,
      'System.Title': ataques.titulo + 'Card com título malicioso',
      'System.State': 'In Progress',
      'System.WorkItemType': 'Task',
      'System.AreaPath': 'Dados e Business Intelligence\\' + ataques.area,
      'System.AssignedTo': { displayName: ataques.responsavel + ' Pessoa', uniqueName: 'x@exemplo.com' },
      'System.Tags': ataques.tag,
      'Custom.HorasOriginais': 2,
      'System.ChangedDate': new Date().toISOString(),
    },
    updates: [
      { fields: { 'System.State': { newValue: 'To Do' }, 'System.ChangedDate': { newValue: new Date(Date.now() - 86400000).toISOString() } } },
      { fields: { 'System.State': { oldValue: 'To Do', newValue: 'In Progress' }, 'System.ChangedDate': { newValue: new Date().toISOString() } } },
    ],
  });
}

async function abrir(page) {
  await isolar(page);
  await page.goto('/?demo=1');
  await page.evaluate(plantarCardMalicioso, {
    titulo: ATAQUE('titulo'), area: ATAQUE('area'), responsavel: ATAQUE('responsavel'), tag: ATAQUE('tag'),
  });
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('.card').first()).toBeVisible();
}

test('código no título, área, responsável e etiqueta aparece como texto no board e no detalhe', async ({ page }) => {
  await abrir(page);
  const card = page.locator('.card', { hasText: 'Card com título malicioso' });
  await expect(card).toContainText('<img src=x');
  await card.click();
  await expect(page.locator('#modal')).toHaveClass(/open/);
  await expect(page.locator('#m-body')).toContainText('<img src=x');
  await page.keyboard.press('Escape');
  await page.locator('#tab-btn-sprint').click();
  await expect(page.locator('#sprint-activity-log')).toContainText('Card com título malicioso');
  await page.waitForTimeout(300);
  expect(await page.evaluate(() => window.__xss)).toBeUndefined();
});

test('código vindo da IA aparece como texto na prévia do card', async ({ page }) => {
  await abrir(page);
  await page.locator('#ai-input').fill(ATAQUE('ia'));
  await page.getByRole('button', { name: /Gerar task/ }).click();
  await expect(page.locator('.preview-title')).toContainText('<img src=x');
  await page.waitForTimeout(300);
  expect(await page.evaluate(() => window.__xss)).toBeUndefined();
});

test('PAT e chave de IA de versões antigas são apagados do navegador', async ({ page }) => {
  await page.addInitScript(() => {
    if (sessionStorage.getItem('semeado')) return;
    sessionStorage.setItem('semeado', '1');
    localStorage.setItem('anthropic_key', 'sk-ant-teste-antigo');
    localStorage.setItem('devops_board_cfg', JSON.stringify({ org: 'cooperpix', proj: 'Dados e Business Intelligence', pat: 'pat-antigo' }));
  });
  await isolar(page);
  await page.goto('/?demo=1');
  await expect(page.locator('#demo-banner')).toBeVisible();
  const guardado = await page.evaluate(() => ({ chave: localStorage.getItem('anthropic_key'), cfg: localStorage.getItem('devops_board_cfg') }));
  expect(guardado.chave).toBeNull();
  expect(JSON.parse(guardado.cfg)).toEqual({ org: 'cooperpix', proj: 'Dados e Business Intelligence' });
  await expect(page.locator('#pat')).toHaveCount(0);
});

test('a página bloqueia conexões com endereços fora da lista permitida', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  const resultado = await page.evaluate(async () => {
    const violacoes = [];
    document.addEventListener('securitypolicyviolation', (e) => violacoes.push(e.violatedDirective));
    try { await fetch('https://exemplo-externo.com/coleta'); } catch (e) { /* bloqueado */ }
    await new Promise((r) => setTimeout(r, 100));
    return violacoes;
  });
  expect(resultado).toContain('connect-src');
});

test('a biblioteca de login vem embutida, sem depender de CDN', async ({ page }) => {
  await isolar(page);
  await page.goto('/?demo=1');
  const html = await page.content();
  expect(html).not.toContain('alcdn.msauth.net/browser');
  expect(html).toContain('@azure/msal-browser v2.35.0');
});
