// ── AÇÃO PELA URL (M3) ───────────────────────────────────
// Os botões dos cards no Teams abrem o board já numa ação:
//   ?concluir=<id>  pede confirmação e conclui o card com o login de quem clicou
//   ?card=<id>      abre o card (usado pelo "Reabrir" da conclusão automática, M4)
function acaoDaUrl() {
  try {
    const p = new URLSearchParams(location.search);
    for (const tipo of ['concluir', 'card']) {
      const v = p.get(tipo);
      if (v && /^\d{1,9}$/.test(v)) return { tipo, id: parseInt(v, 10) };
    }
  } catch (e) {}
  return null;
}

let acaoDaUrlFeita = false;

function limparAcaoDaUrl() {
  try {
    const u = new URL(location.href);
    u.searchParams.delete('concluir');
    u.searchParams.delete('card');
    history.replaceState(null, '', u.pathname + u.search + u.hash);
  } catch (e) {}
}

function abrirAvisoDaAcao(titulo, html) {
  document.getElementById('m-title').textContent = titulo;
  document.getElementById('m-body').innerHTML = html;
  document.getElementById('modal').classList.add('open');
}

// Chamada depois que o board carrega os cards (uma vez por abertura da página).
function executarAcaoDaUrl() {
  if (acaoDaUrlFeita) return;
  const acao = acaoDaUrl();
  if (!acao) return;
  acaoDaUrlFeita = true;
  limparAcaoDaUrl();
  const linkDevops = `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_workitems/edit/${acao.id}`;
  const item = items.find(i => i.id === acao.id);
  if (!item) {
    abrirAvisoDaAcao(`Card #${acao.id}`, `
      <div class="modal-field">Este card não está entre os cards abertos do board: ele já pode ter sido concluído ou está fora do período exibido.</div>
      <a class="modal-link" href="${esc(linkDevops)}" target="_blank" rel="noopener">↗ Abrir no Azure DevOps</a>`);
    return;
  }
  if (acao.tipo === 'card') { openItem(item.id); return; }
  if (item.col === COLS.length - 1) {
    abrirAvisoDaAcao(`Card #${item.id}`, `<div class="modal-field">Este card já está em <strong>Concluído</strong>. Nada a fazer.</div>`);
    return;
  }
  abrirAvisoDaAcao(`Concluir o card #${item.id}?`, `
    <div class="modal-field"><strong>${esc(item.title)}</strong></div>
    <div class="modal-field"><strong>Estado</strong> ${esc(item.state)}</div>
    ${item.assignedTo ? `<div class="modal-field"><strong>Responsável</strong> ${esc(item.assignedTo)}</div>` : ''}
    <div class="modal-section">
      <div class="modal-moves">
        <button class="btn-move" id="btn-confirmar-conclusao" onclick="moveItem(${item.id}, ${COLS.length - 1})">Concluir</button>
        <button class="btn-move" onclick="openItem(${item.id})">Ver o card</button>
      </div>
    </div>`);
}
