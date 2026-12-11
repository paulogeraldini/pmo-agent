// F5 (observabilidade): erros da interface chegam à API como erro, sem dado sensível, e o
// administrador consegue forçar um erro de teste. A API de verdade (api/lib) atende as chamadas.
import { test, expect } from '@playwright/test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { criarRotas } = require('../api/lib/rotas');
const { criarArmazenamentoMemoria } = require('../api/lib/armazenamento-memoria');

const HOST_DO_BOARD = new URL(process.env.BASE_URL || 'http://localhost:4173').host;

function criarServidor() {
  const logs = [];
  const rotas = criarRotas({
    armazenamento: criarArmazenamentoMemoria(),
    verificar: async (token) => {
      if (token !== 'token-de-demonstracao') throw new Error('token inválido');
      return { id: 'demo', nome: 'Pessoa de demonstração', email: 'demo@exemplo.com' };
    },
    log: (o) => logs.push(o),
  });
  const servidor = { logs, fora: false, chamadasTelemetria: 0 };
  servidor.ligar = (context) =>
    context.route('**/api/**', async (route) => {
      const req = route.request();
      const url = new URL(req.url());
      if (url.pathname.endsWith('/telemetria')) servidor.chamadasTelemetria++;
      if (servidor.fora) return route.fulfill({ status: 503, contentType: 'application/json', body: '{"erro":"fora do ar"}' });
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

async function abrirBoard(browser, servidor) {
  const context = await browser.newContext({ locale: 'pt-BR', timezoneId: 'America/Sao_Paulo', viewport: { width: 1440, height: 900 } });
  await servidor.ligar(context);
  const page = await context.newPage();
  await page.route((url) => url.host !== HOST_DO_BOARD, (route) => route.abort());
  await page.goto('/?demo=1');
  await page.getByRole('button', { name: 'Conectar' }).click();
  await expect(page.locator('.card').first()).toBeVisible();
  return { context, page };
}

const erroDaInterface = (servidor) => servidor.logs.filter((l) => l.evento === 'interface-erro');

test('erro de JavaScript no navegador chega à API como erro, sem e-mail nem CPF, e só uma vez', async ({ browser }) => {
  const servidor = criarServidor();
  const { context, page } = await abrirBoard(browser, servidor);

  const disparar = () => page.evaluate(() => {
    setTimeout(() => { throw new Error('falha ao somar para ana@coopertec.com.br, CPF 123.456.789-09'); }, 0);
  });
  await disparar();
  await expect.poll(() => erroDaInterface(servidor).length).toBe(1);
  const e = erroDaInterface(servidor)[0];
  expect(e.nivel).toBe('erro');
  expect(e.tipo).toBe('erro');
  expect(e.mensagem).toContain('[e-mail]');
  expect(e.mensagem).toContain('[cpf]');
  expect(JSON.stringify(e)).not.toContain('ana@coopertec.com.br');
  expect(JSON.stringify(e)).not.toContain('123.456.789-09');

  // o mesmo erro repetido na sessão não gera novo relato
  const antes = servidor.chamadasTelemetria;
  await disparar();
  await disparar();
  await page.waitForTimeout(500);
  expect(servidor.chamadasTelemetria).toBe(antes);

  // o board continua utilizável
  await expect(page.locator('.card').first()).toBeVisible();
  await context.close();
});

test('promessa rejeitada sem tratamento também é relatada', async ({ browser }) => {
  const servidor = criarServidor();
  const { context, page } = await abrirBoard(browser, servidor);
  await page.evaluate(() => { Promise.reject(new Error('rede caiu no meio')); });
  await expect.poll(() => erroDaInterface(servidor).some((l) => l.tipo === 'promessa' && l.mensagem === 'rede caiu no meio')).toBe(true);
  await context.close();
});

test('no máximo 5 relatos por minuto, mesmo com uma tempestade de erros diferentes', async ({ browser }) => {
  const servidor = criarServidor();
  const { context, page } = await abrirBoard(browser, servidor);
  const antes = servidor.chamadasTelemetria;
  await page.evaluate(() => {
    for (let i = 0; i < 12; i++) setTimeout(() => { throw new Error('erro diferente ' + i); }, i * 5);
  });
  await expect.poll(() => servidor.chamadasTelemetria - antes).toBe(5);
  await page.waitForTimeout(1200);
  expect(servidor.chamadasTelemetria - antes).toBe(5);
  await context.close();
});

test('com a API fora do ar, o erro não é relatado e o board não quebra', async ({ browser }) => {
  const servidor = criarServidor();
  const { context, page } = await abrirBoard(browser, servidor);
  servidor.fora = true;
  const antes = servidor.chamadasTelemetria;
  await page.evaluate(() => { setTimeout(() => { throw new Error('erro com a API fora'); }, 0); });
  await expect.poll(() => servidor.chamadasTelemetria - antes).toBe(1);
  expect(erroDaInterface(servidor)).toHaveLength(0);
  await page.locator('.card').first().click();
  await expect(page.locator('#modal')).toBeVisible();
  await context.close();
});

test('o botão "Testar alerta de erro" força o erro de servidor e explica o que esperar', async ({ browser }) => {
  const servidor = criarServidor();
  const { context, page } = await abrirBoard(browser, servidor);
  await page.getByRole('button', { name: /Responsáveis/ }).click();
  await page.getByRole('button', { name: 'Testar alerta de erro' }).click();
  await expect(page.locator('#monitoramento-status')).toContainText('em até 5 minutos');
  expect(servidor.logs.some((l) => l.evento === 'teste-de-alerta' && l.nivel === 'erro')).toBe(true);

  // segundo clique dentro de 1 minuto: a API segura o teste repetido
  await page.getByRole('button', { name: 'Testar alerta de erro' }).click();
  await expect(page.locator('#monitoramento-status')).toContainText('Aguarde 1 minuto');
  await context.close();
});
