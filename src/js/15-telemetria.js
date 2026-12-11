// ── TELEMETRIA DA INTERFACE (F5) ─────────────────────────
// Erros de JavaScript do navegador viram um relato para a API (/api/telemetria). A API registra como
// erro no Application Insights e o alerta avisa o grupo Gerência Dados e BI quando se repetem.
// Regras: nunca quebra o board, não relata o mesmo erro duas vezes na sessão, no máximo 5 por minuto,
// e a API apaga token, e-mail e CPF do texto antes de gravar.
const TELEMETRIA_MAX_POR_MINUTO = 5;
let telemetriaVistos = new Set();
let telemetriaEnvios = [];

function telemetriaRegistrar(tipo, mensagem, pilha) {
  try {
    const texto = String(mensagem || '').slice(0, 300);
    if (!texto) return;
    const chave = tipo + '|' + texto;
    if (telemetriaVistos.has(chave)) return;
    const agora = Date.now();
    telemetriaEnvios = telemetriaEnvios.filter((t) => agora - t < 60000);
    if (telemetriaEnvios.length >= TELEMETRIA_MAX_POR_MINUTO) return;
    telemetriaVistos.add(chave);
    telemetriaEnvios.push(agora);
    telemetriaEnviar({ tipo, mensagem: texto, origem: location.origin + location.pathname, pilha: String(pilha || '').slice(0, 800) });
  } catch (e) { /* telemetria nunca quebra o board */ }
}

async function telemetriaEnviar(evento) {
  try {
    await estadoFetch('/telemetria', { method: 'POST', body: JSON.stringify({ eventos: [evento] }) });
  } catch (e) { /* sem rede ou sem login: o relato se perde; o erro do envio é capturado aqui e não gera novo relato */ }
}

window.addEventListener('error', (ev) => {
  // erro de carregamento de recurso (imagem, script) não tem mensagem útil e não é do nosso código
  if (!ev.message) return;
  telemetriaRegistrar('erro', ev.message + (ev.lineno ? ' (linha ' + ev.lineno + ')' : ''), ev.error && ev.error.stack);
});
window.addEventListener('unhandledrejection', (ev) => {
  const r = ev.reason;
  telemetriaRegistrar('promessa', (r && r.message) || String(r), r && r.stack);
});

// Botão do administrador: força um erro de servidor para conferir se o alerta chega no grupo.
async function testarAlertaDeErro() {
  const el = document.getElementById('monitoramento-status');
  const dizer = (texto, cor) => { if (el) { el.textContent = texto; el.style.color = cor || '#888'; } };
  dizer('Enviando erro de teste...');
  try {
    await estadoFetch('/diagnostico', { method: 'POST', body: '{}' });
    dizer('Não era para dar certo: o servidor não devolveu o erro de teste.', '#f87171');
  } catch (e) {
    if (e.status === 500) dizer('Erro de teste enviado. O aviso deve chegar no grupo Gerência Dados e BI em até 5 minutos.', '#4ade80');
    else if (e.status === 429) dizer('Aguarde 1 minuto entre os testes.', '#fbbf24');
    else dizer('Não foi possível enviar o teste: ' + e.message, '#f87171');
  }
}
