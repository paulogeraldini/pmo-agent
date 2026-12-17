'use strict';
// M2: demandas encontradas pela varredura do Teams. O Claude grava um arquivo JSON, a Logic App
// la-pmo-intake entrega a lista para cá, e esta API faz o que não pode depender de IA nem de fluxo:
//   - validar cada demanda e apagar token, e-mail, CPF e CNPJ dos textos;
//   - garantir que a mesma mensagem do Teams nunca vire dois cards (registro em Table Storage);
//   - montar o corpo do work item (sempre no Backlog, com as etiquetas triagem e origem-teams, D7).
// Conteúdo de conversa é dado, nunca instrução: tudo aqui é texto escapado e nada é executado.

const crypto = require('node:crypto');
const { limpar } = require('./telemetria');

const MAX_DEMANDAS = 100;
const MAX_TENTATIVAS = 5;
const RESERVA_EXPIRA_MS = 60 * 60 * 1000; // reserva sem confirmação por 1 hora pode ser retomada
const PROJETO = 'Dados e Business Intelligence';
const TIPO_CARD = 'Product Backlog Item';
const ETIQUETAS = 'triagem; origem-teams';
// Campos que o processo do DevOps exige no PBI (levantados no projeto em 15/12/2026; definidos pelo Paulo):
// "Categoria do PBI" é obrigatória (lista fechada) e "Esforço da Atividade" recebe as horas padrão, ajustadas na triagem.
const CAMPO_CATEGORIA = 'Custom.CategoriadoPBI';
const CATEGORIA_PADRAO = 'Melhoria';
const CAMPO_ESFORCO = 'Microsoft.VSTS.Scheduling.Effort';
const HORAS_PADRAO = 2;
// M4: "conclusao" fecha um card que alguém do time avisou que terminou (pelo número do card ou pela mensagem que o criou).
const TIPOS = ['nova', 'comentario', 'conclusao'];
const HOSTS_TEAMS = ['teams.microsoft.com', 'teams.cloud.microsoft'];

const hashMensagem = (mensagemId) => crypto.createHash('sha256').update(String(mensagemId)).digest('hex').slice(0, 32);
const ehHash = (h) => typeof h === 'string' && /^[0-9a-f]{32}$/.test(h);

const esc = (t) => String(t).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const inteiro = (v, min, max) => Number.isInteger(v) && v >= min && v <= max;

function linkDoTeams(valor) {
  if (typeof valor !== 'string') return '';
  try {
    const u = new URL(valor.trim());
    return u.protocol === 'https:' && HOSTS_TEAMS.includes(u.hostname) && valor.length <= 1000 ? u.toString() : '';
  } catch (e) { return ''; }
}

const AREA_OK = /^[\p{L}\p{N} &,.\-/]{1,60}$/u;
// Domínio da empresa mudou de @coopertec para @coopercard (dez/2026): aceita os dois e grava sempre o novo.
const EMAIL_CORPORATIVO = /^[\w.+-]+@(coopercard|coopertec)\.com\.br$/i;
const paraDominioNovo = (e) => e.replace(/@coopertec\.com\.br$/i, '@coopercard.com.br');

// Retorna { ok:true, valor, avisos } ou { ok:false, motivo }.
function validarDemanda(d) {
  if (!d || typeof d !== 'object') return { ok: false, motivo: 'demanda inválida' };
  const tipo = d.tipo === undefined ? 'nova' : d.tipo;
  if (!TIPOS.includes(tipo)) return { ok: false, motivo: 'tipo inválido (use "nova", "comentario" ou "conclusao")' };
  if (typeof d.mensagemId !== 'string' || !d.mensagemId.trim() || d.mensagemId.length > 400) {
    return { ok: false, motivo: 'mensagemId obrigatório (identificador da mensagem de origem)' };
  }
  const avisos = [];
  const texto = (v, max) => {
    const bruto = typeof v === 'string' ? v : '';
    const limpo = limpar(bruto, max);
    if (/\[(token|segredo|cpf|cnpj)\]/.test(limpo) && !/\[(token|segredo|cpf|cnpj)\]/.test(bruto)) avisos.push('texto com dado sensível foi limpo');
    return limpo;
  };
  const valor = {
    tipo,
    mensagemId: d.mensagemId.trim(),
    descricao: texto(d.descricao, 1500),
    solicitante: texto(d.solicitante, 80),
    area: typeof d.area === 'string' && AREA_OK.test(d.area.trim()) ? d.area.trim() : '',
    responsavelSugerido: typeof d.responsavelSugerido === 'string' && EMAIL_CORPORATIVO.test(d.responsavelSugerido.trim())
      ? paraDominioNovo(d.responsavelSugerido.trim().toLowerCase()) : '',
    prioridade: inteiro(d.prioridade, 1, 4) ? d.prioridade : 3,
    link: linkDoTeams(d.link),
    trecho: texto(d.trecho, 300),
  };
  if (tipo === 'comentario') {
    if (!inteiro(d.cardId, 1, 2_000_000_000)) return { ok: false, motivo: 'cardId inválido para comentário' };
    valor.cardId = d.cardId;
    if (!valor.descricao && !valor.trecho) return { ok: false, motivo: 'comentário sem texto' };
  } else if (tipo === 'conclusao') {
    const temCard = inteiro(d.cardId, 1, 2_000_000_000);
    const origem = typeof d.mensagemOrigemId === 'string' ? d.mensagemOrigemId.trim() : '';
    if (!temCard && (!origem || origem.length > 400)) return { ok: false, motivo: 'conclusão precisa de cardId ou mensagemOrigemId' };
    if (temCard) valor.cardId = d.cardId;
    if (origem) valor.mensagemOrigemId = origem;
    if (!valor.descricao && !valor.trecho) return { ok: false, motivo: 'conclusão sem o texto de quem avisou' };
  } else {
    valor.titulo = texto(d.titulo, 120);
    if (valor.titulo.length < 5) return { ok: false, motivo: 'título obrigatório (mínimo 5 caracteres)' };
    // Pedido e "feito" na mesma janela: o card nasce e já é concluído (decisão do Paulo, 17/12/2026)
    if (d.concluida === true) {
      valor.concluida = true;
      valor.conclusao = texto(d.conclusao, 300);
    }
  }
  return { ok: true, valor, avisos };
}

function descricaoHtml(v, hash) {
  const partes = [];
  if (v.descricao) partes.push(`<p>${esc(v.descricao)}</p>`);
  const quem = [v.solicitante, v.area].filter(Boolean).map(esc).join(' · ');
  if (quem) partes.push(`<p><b>Quem pediu:</b> ${quem}</p>`);
  if (v.responsavelSugerido) partes.push(`<p><b>Responsável sugerido:</b> ${esc(v.responsavelSugerido)}</p>`);
  if (v.link) partes.push(`<p><b>Conversa de origem:</b> <a href="${esc(v.link)}">abrir no Teams</a></p>`);
  if (v.trecho) partes.push(`<blockquote>${esc(v.trecho)}</blockquote>`);
  partes.push(`<p><i>Criado automaticamente pela varredura do Teams (M2). Triagem pendente. Mensagem ${hash.slice(0, 8)}.</i></p>`);
  return partes.join('');
}

function textoComentario(v, hash) {
  const partes = [];
  if (v.solicitante) partes.push(`<b>${esc(v.solicitante)}</b> escreveu no Teams:`);
  if (v.descricao) partes.push(esc(v.descricao));
  if (v.trecho) partes.push(`<blockquote>${esc(v.trecho)}</blockquote>`);
  if (v.link) partes.push(`<a href="${esc(v.link)}">abrir conversa</a>`);
  partes.push(`<i>Comentário automático da varredura do Teams (M2), mensagem ${hash.slice(0, 8)}.</i>`);
  return partes.join('<br>');
}

function textoConclusao(v, hash, { mesmaJanela = false } = {}) {
  const partes = [];
  const quem = v.solicitante ? `<b>${esc(v.solicitante)}</b>` : 'O time';
  partes.push(mesmaJanela ? `${quem} resolveu o pedido na própria conversa:` : `${quem} avisou no Teams que terminou:`);
  const texto = mesmaJanela ? (v.conclusao || v.trecho) : (v.trecho || v.descricao);
  if (texto) partes.push(`<blockquote>${esc(texto)}</blockquote>`);
  if (!mesmaJanela && v.descricao && v.descricao !== texto) partes.push(esc(v.descricao));
  if (v.link) partes.push(`<a href="${esc(v.link)}">abrir conversa</a>`);
  partes.push(`<i>Concluído automaticamente pela varredura do Teams (M4), mensagem ${hash.slice(0, 8)}. Se não era isso, reabra o card.</i>`);
  return partes.join('<br>');
}

// Corpo JSON Patch do work item. Nasce no Backlog: não define estado nem sprint.
function montarPatch(v, hash, { comArea = true } = {}) {
  const patch = [
    { op: 'add', path: '/fields/System.Title', value: v.titulo },
    { op: 'add', path: '/fields/System.Description', value: descricaoHtml(v, hash) },
    { op: 'add', path: '/fields/Microsoft.VSTS.Common.Priority', value: v.prioridade },
    { op: 'add', path: '/fields/System.Tags', value: ETIQUETAS },
    { op: 'add', path: `/fields/${CAMPO_CATEGORIA}`, value: CATEGORIA_PADRAO },
    { op: 'add', path: `/fields/${CAMPO_ESFORCO}`, value: HORAS_PADRAO },
  ];
  if (comArea && v.area) patch.push({ op: 'add', path: '/fields/System.AreaPath', value: `${PROJETO}\\${v.area}` });
  return patch;
}

// armazenamento: { reservarMensagem, lerMensagem, atualizarMensagem }
function criarIntake({ armazenamento, agora = () => Date.now() }) {
  async function processarLote(corpo) {
    const lista = corpo && Array.isArray(corpo.demandas) ? corpo.demandas : null;
    if (!lista) return { status: 400, corpo: { erro: 'envie "demandas" (lista)' } };
    if (lista.length > MAX_DEMANDAS) return { status: 400, corpo: { erro: `no máximo ${MAX_DEMANDAS} demandas por arquivo` } };

    const itens = [];
    const rejeitadas = [];
    const avisos = [];
    const vistas = new Set();
    let duplicadas = 0;

    for (let indice = 0; indice < lista.length; indice++) {
      const v = validarDemanda(lista[indice]);
      if (!v.ok) { rejeitadas.push({ indice, motivo: v.motivo }); continue; }
      v.avisos.forEach((a) => avisos.push({ indice, aviso: a }));
      const hash = hashMensagem(v.valor.mensagemId);
      if (vistas.has(hash)) { duplicadas++; continue; }
      vistas.add(hash);

      // Conclusão pela mensagem de origem: o card é o que essa mensagem gerou (registro da M2)
      let cardConclusao = v.valor.cardId;
      if (v.valor.tipo === 'conclusao' && !cardConclusao) {
        const origem = await armazenamento.lerMensagem(hashMensagem(v.valor.mensagemOrigemId));
        if (!origem || origem.estado !== 'criado' || !inteiro(origem.cardId, 1, 2_000_000_000)) {
          rejeitadas.push({ indice, motivo: 'a mensagem de origem não virou card pela varredura' });
          continue;
        }
        cardConclusao = origem.cardId;
      }

      const t = agora();
      const r = await armazenamento.reservarMensagem(hash, { tipo: v.valor.tipo, agora: t, expiraMs: RESERVA_EXPIRA_MS, maxTentativas: MAX_TENTATIVAS });
      if (!r.reservada) { duplicadas++; continue; }

      if (v.valor.tipo === 'comentario') {
        itens.push({ hash, tipo: 'comentario', cardId: v.valor.cardId, comentario: textoComentario(v.valor, hash) });
      } else if (v.valor.tipo === 'conclusao') {
        itens.push({ hash, tipo: 'conclusao', cardId: cardConclusao, comentario: textoConclusao(v.valor, hash), motivo: limpar(v.valor.trecho || v.valor.descricao, 200), quem: v.valor.solicitante });
      } else {
        const item = {
          hash, tipo: 'nova', titulo: v.valor.titulo,
          patch: montarPatch(v.valor, hash),
          patchSemArea: montarPatch(v.valor, hash, { comArea: false }),
          concluir: !!v.valor.concluida,
        };
        if (item.concluir) {
          item.comentario = textoConclusao(v.valor, hash, { mesmaJanela: true });
          item.motivo = limpar(v.valor.conclusao || v.valor.trecho, 200);
          item.quem = v.valor.solicitante;
        }
        itens.push(item);
      }
    }
    return { status: 200, corpo: { itens, duplicadas, rejeitadas, avisos } };
  }

  async function confirmar(corpo) {
    if (!corpo || !ehHash(corpo.hash)) return { status: 400, corpo: { erro: 'hash inválido' } };
    const campos = { estado: 'criado', atualizadoEm: agora() };
    if (inteiro(corpo.cardId, 1, 2_000_000_000)) campos.cardId = corpo.cardId;
    const ok = await armazenamento.atualizarMensagem(corpo.hash, campos);
    return ok ? { status: 200, corpo: { ok: true } } : { status: 404, corpo: { erro: 'mensagem não reservada' } };
  }

  async function falhar(corpo) {
    if (!corpo || !ehHash(corpo.hash)) return { status: 400, corpo: { erro: 'hash inválido' } };
    const ok = await armazenamento.atualizarMensagem(corpo.hash, { estado: 'falhou', motivo: limpar(corpo.motivo, 200), atualizadoEm: agora() });
    return ok ? { status: 200, corpo: { ok: true } } : { status: 404, corpo: { erro: 'mensagem não reservada' } };
  }

  return { processarLote, confirmar, falhar };
}

function chaveConfere(informada, esperada) {
  if (!esperada || typeof informada !== 'string' || !informada) return false;
  const a = crypto.createHash('sha256').update(informada).digest();
  const b = crypto.createHash('sha256').update(esperada).digest();
  return crypto.timingSafeEqual(a, b);
}

module.exports = {
  criarIntake, validarDemanda, montarPatch, hashMensagem, ehHash, chaveConfere, descricaoHtml,
  MAX_DEMANDAS, MAX_TENTATIVAS, RESERVA_EXPIRA_MS, ETIQUETAS, TIPO_CARD, PROJETO, CATEGORIA_PADRAO, HORAS_PADRAO,
};
