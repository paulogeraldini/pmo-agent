// Categoria do PBI: campo obrigatório de lista fechada no processo do projeto (levantado em 15/12/2026).
const CATEGORIAS_PBI = ['Apoio','APP Cooper Benefícios','Atendimentos','Atualização','Atualizações','Auditoria','Automatização','Cartão','Compensação','Comunicação','Conta','Controle T.I','Crédito','Creliq','Débito','DevOps','Embossing','Fatura','Geral','Gestão','GMUD','Implantação','Limites','Login','Melhoria','Mensagerias','Onboarding','Outro Projeto','Pagamento','Perfil','Permissões','PHPCS','PHPStan','PHPUnit','Pix/Open Finance','PJ','POP','Portal Card / Portal Bank','Private Label','Regulatório','Reunião','Revisão','Ritos','Rotina','Segurança','Seguro','Site','SonarQube','Sustentação','Sydle','Tokenização','Treinamentos'];
const CATEGORIA_PBI_PADRAO = 'Melhoria';

// Monta o JSON Patch do card. PBI usa "Esforço da Atividade" para horas e exige a Categoria; Task usa Horas Originais.
function montarPatchCard({ titulo, descricao, prioridade, area, responsavel, horas, tags, iteracao, tipo, categoria }) {
  const body = [
    { op:'add', path:'/fields/System.Title', value: titulo },
    { op:'add', path:'/fields/System.Description', value: descricao },
    { op:'add', path:'/fields/Microsoft.VSTS.Common.Priority', value: parseInt(prioridade) || 3 },
  ];
  if (area) body.push({ op:'add', path:'/fields/System.AreaPath', value: area });
  if (responsavel) body.push({ op:'add', path:'/fields/System.AssignedTo', value: responsavel });
  if (tipo === 'Product Backlog Item') {
    body.push({ op:'add', path:'/fields/Microsoft.VSTS.Scheduling.Effort', value: horas });
    body.push({ op:'add', path:'/fields/Custom.CategoriadoPBI', value: categoria || CATEGORIA_PBI_PADRAO });
  } else {
    body.push({ op:'add', path:'/fields/Custom.HorasOriginais', value: horas });
  }
  if (tags) body.push({ op:'add', path:'/fields/System.Tags', value: tags });
  if (iteracao) body.push({ op:'add', path:'/fields/System.IterationPath', value: iteracao });
  return body;
}

// ── GENERATE CARD ────────────────────────────────────────
async function generateCard() {
  const input = document.getElementById('ai-input').value.trim();
  if (!input) return;
  const preview = document.getElementById('ai-preview');
  preview.innerHTML = `<div class="preview"><span style="font-size:13px;color:#666">Analisando<span class="dot">...</span></span></div>`;

  const aliasHint = Object.keys(aliases).length
    ? `\nAliases cadastrados: ${Object.keys(aliases).map(a => `"${a}"`).join(', ')}. Se o texto mencionar algum, use em assignedToAlias.`
    : '';
  const areaHint = areaPaths.length
    ? `\nArea paths disponíveis (use valor exato): ${areaPaths.map(p => `"${p}"`).join(', ')}.`
    : '';

  try {
    const sys = `Você converte descrições em linguagem natural em work items do Azure DevOps.
Retorne APENAS JSON válido sem markdown com os campos:
- title: string (título conciso, máx 80 chars)
- description: string (2-3 frases explicando o que precisa ser feito)
- priority: string ("1"=crítica,"2"=alta,"3"=média,"4"=baixa)
- areaPath: string ou null (escolha da lista disponível, ou null se não identificado)
- assignedToAlias: string ou null (alias/nome do responsável mencionado, ou null)
- workItemType: string ("Task" para tarefas técnicas/operacionais, "Product Backlog Item" para funcionalidades, melhorias de produto ou requisitos de negócio)
- iteration: string ou null (nome ou parte do nome da iteração mencionada no texto, ou null)
- pbiId: number ou null (ID do PBI mencionado no texto ex: "PBI 42" ou "vincular ao 42", ou null)
- tags: array de strings (tipo de demanda: bug/melhoria/novo-recurso/análise/suporte se identificado, e outras tags relevantes; pode ser array vazio)${aliasHint}${areaHint}`;

    const body = {
      model: AI_MODEL,
      max_tokens: 600,
      system: sys,
      messages: [{ role:'user', content: input }]
    };

    const d = await callClaude(body);
    const text = d.content.map(i => i.text || '').join('');
    pending = JSON.parse(text.replace(/```json|```/g, '').trim());
    pending._resolvedEmail = pending.assignedToAlias ? resolveAlias(pending.assignedToAlias) : null;
    pendingTags = [...(pending.tags || [])];

    const areaShort = pending.areaPath ? pending.areaPath.split('\\').pop() : '';
    preview.innerHTML = `
      <div class="preview">
        <div class="preview-title">${esc(pending.title)}</div>
        <div class="preview-desc">${esc(pending.description)}</div>
        <div class="preview-grid">
          <div>
            <div class="pf-label">Tipo</div>
            <select class="pf-input" id="pf-type">
              <option value="Task" ${pending.workItemType === 'Task' ? 'selected' : ''}>Task</option>
              <option value="Product Backlog Item" ${pending.workItemType === 'Product Backlog Item' ? 'selected' : ''}>Product Backlog Item</option>
            </select>
          </div>
          <div>
            <div class="pf-label">Prioridade</div>
            <div class="pf-value">${priorityLabel(pending.priority)}</div>
          </div>
          <div>
            <div class="pf-label">Área</div>
            <select class="pf-input" id="pf-area">
              <option value="">— Selecione —</option>
              ${areaPaths.map(p => {
                const short = p.split('\\').pop();
                const selected = pending.areaPath === p ? 'selected' : '';
                return `<option value="${esc(p)}" ${selected}>${esc(short)}</option>`;
              }).join('')}
            </select>
          </div>
          <div>
            <div class="pf-label">Responsável</div>
            ${pending._resolvedEmail
              ? `<div class="pf-value" style="font-size:11px">${esc(pending._resolvedEmail)}</div>`
              : `<input class="pf-input" id="pf-assignee" placeholder="e-mail do responsável" value="${esc(pending.assignedToAlias || '')}"/>`
            }
          </div>
          <div>
            <div class="pf-label">Horas Originais <span style="color:#f87171">*</span></div>
            <input class="pf-input" id="pf-hours" type="number" min="0.5" step="0.5" placeholder="ex: 4" required/>
          </div>
          <div>
            <div class="pf-label">Categoria do PBI <span style="font-weight:400;color:#444;text-transform:none;letter-spacing:0">(só para PBI)</span></div>
            <select class="pf-input" id="pf-categoria">
              ${CATEGORIAS_PBI.map(c => `<option value="${esc(c)}" ${c === CATEGORIA_PBI_PADRAO ? 'selected' : ''}>${esc(c)}</option>`).join('')}
            </select>
          </div>
          <div style="grid-column:1/-1">
            <div class="pf-label">Iteração</div>
            <select class="pf-input" id="pf-iteration">
              <option value="">— Sem iteração —</option>
              ${iterations.map(i => `<option value="${esc(i.path)}" ${pending.iteration && i.name.toLowerCase().includes((pending.iteration||'').toLowerCase()) ? 'selected' : ''}>${esc(i.name)}</option>`).join('')}
            </select>
          </div>
          <div style="grid-column:1/-1">
            <div class="pf-label">Vincular a PBI</div>
            <div style="display:flex;gap:6px;margin-bottom:6px">
              <input class="pf-input" id="pbi-search" placeholder="Buscar PBI por título..." style="flex:1" oninput="searchPBIs(this.value)"/>
            </div>
            <select class="pf-input" id="pf-pbi" size="4" style="height:auto">
              <option value="">— Nenhum —</option>
              ${pbis.map(p => `<option value="${esc(p.id)}" ${pending.pbiId == p.id ? 'selected' : ''}>#${esc(p.id)} · ${esc(p.title)}</option>`).join('')}
            </select>
          </div>
        </div>
        <div class="tags-section">
          <div class="pf-label">Tags <span style="font-weight:400;color:#444;text-transform:none;letter-spacing:0">(opcional — edite antes de criar)</span></div>
          <div class="tags-list" id="tags-list"></div>
          <div class="tag-add-row">
            <input id="tag-new-input" placeholder="Adicionar tag..." onkeydown="if(event.key==='Enter'){addTag();event.preventDefault()}"/>
            <button class="tag-add-btn" onclick="addTag()">+ Adicionar</button>
          </div>
        </div>
        <div class="preview-actions">
          <button class="btn-confirm" onclick="createItem()">Criar no Azure DevOps</button>
          <button class="btn-cancel" onclick="cancelPreview()">Cancelar</button>
        </div>
      </div>`;
    renderTagsEditor();
  } catch(e) {
    preview.innerHTML = `<div class="preview"><span style="font-size:13px;color:#f87171">Erro ao gerar: ${esc(e.message)}.</span></div>`;
  }
}

async function togglePBIPanel() {
  const panel = document.getElementById('pbi-panel');
  if (panel.style.display === 'none') {
    await loadPBIs();
    renderPBIPanel();
    panel.style.display = 'block';
  } else {
    panel.style.display = 'none';
  }
}

function renderPBIPanel() {
  const list = document.getElementById('pbi-quick-list');
  if (!list) return;
  if (!pbis.length) { list.innerHTML = '<span style="font-size:12px;color:#555">Nenhum PBI encontrado</span>'; return; }
  list.innerHTML = pbis.map(p => `
    <div style="background:#1a1a1a;border:1px solid #2a2a2a;border-radius:6px;padding:4px 10px;font-size:11px;cursor:pointer;white-space:nowrap;max-width:280px;overflow:hidden;text-overflow:ellipsis"
      onclick="selectPBI(${jsArg(p.id)})" title="#${esc(p.id)} · ${esc(p.title)}">
      <span style="color:#555">#${esc(p.id)}</span> <span style="color:#ccc">${esc(p.title.substring(0,40))}${p.title.length>40?'...':''}</span>
    </div>`).join('');
}

function selectPBI(id) {
  const sel = document.getElementById('pf-pbi');
  if (sel) { sel.value = id; }
  document.getElementById('pbi-panel').style.display = 'none';
}

async function quickSearchPBIs(term) {
  await loadPBIs(term);
  renderPBIPanel();
}

async function searchPBIs(term) {
  await loadPBIs(term);
  const sel = document.getElementById('pf-pbi');
  if (!sel) return;
  sel.innerHTML = '<option value="">— Nenhum —</option>' +
    pbis.map(p => `<option value="${esc(p.id)}">#${esc(p.id)} · ${esc(p.title)}</option>`).join('');
}

function cancelPreview() {
  document.getElementById('ai-preview').innerHTML = '';
  document.getElementById('ai-input').value = '';
  pending = null; pendingTags = [];
}

// ── TAGS EDITOR ──────────────────────────────────────────
function renderTagsEditor() {
  const list = document.getElementById('tags-list');
  if (!list) return;
  list.innerHTML = pendingTags.map((t, i) => `
    <div class="tag-chip">
      <span class="tag-label badge ${tagBadgeClass(t)}" style="border-radius:999px">${esc(t)}</span>
      <span class="tag-remove" onclick="removeTag(${i})">×</span>
    </div>`).join('');
}
function removeTag(i) { pendingTags.splice(i, 1); renderTagsEditor(); }
function addTag() {
  const inp = document.getElementById('tag-new-input');
  const val = inp.value.trim().toLowerCase().replace(/\s+/g, '-');
  if (val && !pendingTags.includes(val)) pendingTags.push(val);
  inp.value = '';
  renderTagsEditor();
}

// ── CREATE ITEM ──────────────────────────────────────────
async function createItem() {
  if (!pending) return;
  const preview = document.getElementById('ai-preview');
  const hoursEl = document.getElementById('pf-hours');
  const assigneeEl = document.getElementById('pf-assignee');
  // hours parsed below after validation
  const assignee = pending._resolvedEmail || (assigneeEl ? assigneeEl.value.trim() : null) || null;
  const tagsStr = pendingTags.join('; ');
  const areaEl = document.getElementById('pf-area');
  const selectedArea = areaEl ? areaEl.value : pending.areaPath;

  const hoursVal = hoursEl ? parseFloat(hoursEl.value) || null : null;
  if (!hoursVal) {
    preview.innerHTML = `<div class="preview"><span style="color:#f87171;font-size:13px">Preencha o campo de horas — é obrigatório neste projeto.</span></div>`;
    return;
  }
  // Lê o formulário ANTES de trocar a prévia por "Criando...": depois disso os campos não existem mais.
  const iterEl = document.getElementById('pf-iteration');
  const iterVal = iterEl ? iterEl.value : '';
  const typeEl = document.getElementById('pf-type');
  const workItemType = typeEl ? typeEl.value : (pending.workItemType || 'Task');
  const catEl = document.getElementById('pf-categoria');
  const categoria = catEl ? catEl.value : null;
  const pbiSel = document.getElementById('pf-pbi');
  const pbiId = pbiSel ? pbiSel.value : '';
  preview.innerHTML = `<div class="preview"><span style="font-size:13px;color:#666">Criando no Azure DevOps<span class="dot">...</span></span></div>`;
  try {
    const dados = { titulo: pending.title, descricao: pending.description, prioridade: pending.priority, area: selectedArea,
      responsavel: assignee, horas: hoursVal, tags: tagsStr, iteracao: iterVal, tipo: workItemType, categoria };
    const url = `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems/${encodeURIComponent('$' + workItemType)}?api-version=7.0`;
    const enviar = async (d) => fetch(url, { method:'POST', headers: await phdrs(), body: JSON.stringify(montarPatchCard(d)) });

    let r = await enviar(dados);
    let err = r.ok ? null : await r.json().catch(() => ({}));
    // Responsável desconhecido no DevOps: tenta o outro domínio de e-mail (@coopercard ↔ @coopertec).
    const alternativo = emailOutroDominio(assignee);
    if (err && alternativo && /assigned to/i.test(err.message || '') && /unknown identity/i.test(err.message || '')) {
      r = await enviar({ ...dados, responsavel: alternativo });
      err = r.ok ? null : await r.json().catch(() => ({}));
    }
    if (err) throw new Error(err.message || r.status);
    const created = await r.json();

    // Vincula ao PBI pai, se escolhido
    if (pbiId) {
      try {
        await fetch(
          `https://dev.azure.com/${cfg.org}/${encodeURIComponent(cfg.proj)}/_apis/wit/workitems/${created.id}?api-version=7.0`,
          { method:'PATCH', headers: await phdrs(), body:JSON.stringify([{
            op:'add', path:'/relations/-',
            value:{ rel:'System.LinkTypes.Hierarchy-Reverse',
              url:`https://dev.azure.com/${cfg.org}/_apis/wit/workitems/${pbiId}`,
              attributes:{ comment:'' }
            }
          }])}
        );
      } catch(e) { console.warn('link PBI failed:', e); }
    }

    preview.innerHTML = `<div class="preview"><span style="color:#4ade80;font-size:13px;font-weight:500">✓ ${esc(workItemType)} #${esc(created.id)} criado com sucesso no Azure DevOps!${pbiId ? ' Vinculado ao PBI #'+esc(pbiId) : ''}</span></div>`;
    document.getElementById('ai-input').value = '';
    pending = null; pendingTags = [];
    setTimeout(() => { document.getElementById('ai-preview').innerHTML = ''; loadBoard(); }, 2000);
  } catch(e) {
    preview.innerHTML = `<div class="preview"><span style="color:#f87171;font-size:13px">Erro ao criar: ${esc(e.message)}</span></div>`;
  }
}

