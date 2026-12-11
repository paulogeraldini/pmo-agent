'use strict';
// Telemetria da interface (F5): o navegador relata erros de JavaScript e a API os registra como erro,
// que o Application Insights recebe e os alertas observam. O que vem do navegador é dado não confiável:
// o tamanho é limitado e segredo ou dado pessoal é apagado antes de gravar.

const TIPOS = ['erro', 'promessa', 'api'];
const MAX_EVENTOS = 10;
const LIMITES = { mensagem: 300, origem: 200, pilha: 800, versao: 40 };

// Ordem importa: o token vem antes do e-mail e do CPF para não ficar pedaço dele.
const SEGREDOS = [
  [/eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{4,}/g, '[token]'],
  [/bearer\s+[\w.~+/=-]+/gi, 'Bearer [oculto]'],
  [/\b(?:pat|key|secret|password|senha|token|sig|code)=[^\s&"']+/gi, '[segredo]'],
  [/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g, '[e-mail]'],
  [/\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g, '[cpf]'],
  [/\b\d{14}\b/g, '[cnpj]'],
];

function limpar(valor, max) {
  if (typeof valor !== 'string') return '';
  let t = valor.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
  for (const [padrao, troca] of SEGREDOS) t = t.replace(padrao, troca);
  return t.slice(0, max);
}

// Retorna { ok:true, valor:[evento] } ou { ok:false, motivo }.
function validarTelemetria(corpo) {
  const lista = corpo && Array.isArray(corpo.eventos) ? corpo.eventos : null;
  if (!lista || !lista.length) return { ok: false, motivo: 'envie "eventos" com ao menos um item' };
  if (lista.length > MAX_EVENTOS) return { ok: false, motivo: `no máximo ${MAX_EVENTOS} eventos por chamada` };
  const valor = [];
  for (const e of lista) {
    if (!e || typeof e !== 'object') continue;
    const mensagem = limpar(e.mensagem, LIMITES.mensagem);
    if (!mensagem) continue;
    valor.push({
      tipo: TIPOS.includes(e.tipo) ? e.tipo : 'erro',
      mensagem,
      origem: limpar(e.origem, LIMITES.origem),
      pilha: limpar(e.pilha, LIMITES.pilha),
      versao: limpar(e.versao, LIMITES.versao),
    });
  }
  if (!valor.length) return { ok: false, motivo: 'nenhum evento válido' };
  return { ok: true, valor };
}

module.exports = { validarTelemetria, limpar, MAX_EVENTOS };
