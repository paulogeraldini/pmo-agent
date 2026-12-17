'use strict';
// M2: o que o Claude grava (contrato do prompt) precisa ser aceito pela API, e a Logic App e o script
// de instalação precisam estar coerentes com as rotas. Evita que um dos lados mude sozinho.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { criarIntake } = require('../lib/intake');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { AGORA } = require('./ajuda');

const RAIZ = path.join(__dirname, '..', '..', 'automation', 'm2-intake');
const ler = (...p) => fs.readFileSync(path.join(RAIZ, ...p), 'utf8');

function exemploDoPrompt() {
  const md = ler('prompt-tarefa-agendada.md');
  const m = md.match(/```json\n([\s\S]*?)\n```/);
  assert.ok(m, 'o prompt precisa trazer o exemplo do contrato em JSON');
  return JSON.parse(m[1]);
}

test('o exemplo do prompt é aceito pela API (nada rejeitado)', async () => {
  const arquivo = exemploDoPrompt();
  assert.equal(arquivo.versao, 1);
  const intake = criarIntake({ armazenamento: criarArmazenamentoMemoria(), agora: () => AGORA });
  const { status, corpo: r } = await intake.processarLote({ demandas: arquivo.demandas });
  assert.equal(status, 200);
  assert.equal(r.rejeitadas.length, 0, JSON.stringify(r.rejeitadas));
  assert.equal(r.itens.length, 1);
  assert.equal(r.itens[0].patch.some((o) => o.path === '/fields/System.Tags' && /triagem/.test(o.value) && /origem-teams/.test(o.value)), true);
});

test('o prompt e o fontes.md estão em sincronia (build.sh rodado)', () => {
  const fontes = ler('src', 'fontes.md').trim();
  assert.ok(ler('prompt-tarefa-agendada.md').includes(fontes), 'rode automation/m2-intake/build.sh');
  assert.ok(ler('prompt-tarefa-agendada.md').includes('nunca responda, reaja'), 'regra de somente leitura presente');
});

test('o fontes.md não carrega e-mail, e sim as conversas do Teams', () => {
  const fontes = ler('src', 'fontes.md');
  assert.match(fontes, /Gerência Dados e BI/);
  assert.doesNotMatch(fontes, /## E-mails/);
});

test('o script de instalação embute a Logic App e o Bicep atuais', () => {
  const sh = ler('deploy-m2.sh');
  assert.ok(sh.includes(ler('src', 'workflow.json').trim()), 'deploy-m2.sh desatualizado: rode build.sh');
  assert.ok(sh.includes(ler('src', 'main.json').trim()), 'deploy-m2.sh desatualizado: rode build.sh');
  assert.doesNotMatch(sh, /@@/);
});

test('a Logic App usa só rotas e cabeçalhos que a API tem, e nunca apaga', () => {
  const wf = ler('src', 'workflow.json');
  for (const rota of ['intake/lote', 'intake/confirmar', 'intake/falha']) assert.ok(wf.includes(rota), rota);
  assert.ok(wf.includes('X-Pmo-Intake-Key'));
  assert.doesNotMatch(wf, /"method":\s*"(DELETE|PUT)"/i);
  const def = JSON.parse(wf);
  const nomes = [];
  (function varrer(a) { for (const [n, v] of Object.entries(a || {})) { nomes.push(n); varrer(v.actions); varrer(v.else && v.else.actions); Object.values(v.cases || {}).forEach((c) => varrer(c.actions)); varrer(v.default && v.default.actions); } })(def.actions);
  for (const esperado of ['Criar_card', 'Criar_card_sem_area', 'Comentar_no_card', 'Confirmar', 'Registrar_falha', 'Conferir_falhas']) {
    assert.ok(nomes.includes(esperado), `falta a ação ${esperado}`);
  }
});

test('a chave da Logic App é parâmetro seguro (não vai em texto no arquivo)', () => {
  const def = JSON.parse(ler('src', 'workflow.json'));
  assert.equal(def.parameters.intakeKey.type, 'SecureString');
  assert.doesNotMatch(ler('src', 'workflow.json'), /[0-9a-f]{48,}/);
});

test('a Logic App lê o site SharePoint da equipe (não o OneDrive pessoal)', () => {
  const wf = ler('src', 'workflow.json');
  assert.ok(wf.includes("['sharepointonline']"));
  assert.doesNotMatch(wf, /onedrive/i);
  assert.match(ler('src', 'main.bicep'), /sites\/CooperTec-DadoseBI/);
  assert.match(ler('prompt-tarefa-agendada.md'), /CooperTec-DadoseBI/);
});

test('o script em PowerShell embute a Logic App e o Bicep atuais, com BOM para acentos', () => {
  const bruto = fs.readFileSync(path.join(RAIZ, 'deploy-m2.ps1'));
  assert.deepEqual([...bruto.subarray(0, 3)], [0xef, 0xbb, 0xbf], 'sem BOM o Windows PowerShell 5.1 estraga os acentos');
  const ps = bruto.toString('utf8').replace(/\r\n/g, '\n');
  assert.ok(ps.includes(ler('src', 'workflow.json').trim().replace(/\r\n/g, '\n')), 'deploy-m2.ps1 desatualizado: rode build.sh');
  assert.ok(ps.includes(ler('src', 'main.json').trim().replace(/\r\n/g, '\n')), 'deploy-m2.ps1 desatualizado: rode build.sh');
  assert.doesNotMatch(ps, /@@/);
  // here-strings fechadas e uma função nunca com o mesmo nome do executável (o PowerShell não diferencia maiúsculas)
  assert.equal((ps.match(/@'\n/g) || []).length, (ps.match(/\n'@/g) || []).length);
  assert.doesNotMatch(ps, /^function az\b/im);
});

test('os dois scripts de instalação usam os mesmos parâmetros e a mesma chave', () => {
  const sh = ler('deploy-m2.sh');
  const ps = fs.readFileSync(path.join(RAIZ, 'deploy-m2.ps1'), 'utf8');
  for (const t of ['INTAKE_KEY', 'sharepoint-pmo-intake', 'la-pmo-intake', 'CooperTec-DadoseBI', 'devops-pat', 'keyvault secret set', 'Recorrencia']) {
    assert.ok(sh.includes(t), `sh sem ${t}`);
    assert.ok(ps.includes(t), `ps1 sem ${t}`);
  }
  assert.ok(ps.includes("'%252fShared Documents%252fPMO%252fintake'") && sh.includes('%252fShared Documents%252fPMO%252fintake'));
});

test('o script em PowerShell nunca fecha a janela sem mostrar o motivo', () => {
  const ps = fs.readFileSync(path.join(RAIZ, 'deploy-m2.ps1'), 'utf8');
  assert.doesNotMatch(ps, /^\s*exit\b/m, 'exit fecha a janela do PowerShell; use throw');
  assert.match(ps, /catch \{[\s\S]*erro: [\s\S]*finally \{[\s\S]*Read-Host "Pressione Enter para fechar"/);
});

test('os scripts levam o modelo ARM compilado e não dependem de baixar o Bicep', () => {
  const modelo = JSON.parse(ler('src', 'main.json'));
  const recursos = modelo.resources.map((r) => r.type);
  assert.deepEqual(recursos.sort(), ['Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments', 'Microsoft.KeyVault/vaults', 'Microsoft.Logic/workflows', 'Microsoft.Web/connections']); // a do Teams é "existing" (da M1)
  // a Logic App do modelo é a mesma definição de src/workflow.json (main.json em dia com o Bicep)
  const la = modelo.resources.find((r) => r.type === 'Microsoft.Logic/workflows');
  // o Bicep guarda o arquivo carregado (loadJsonContent) numa variável do modelo
  let definicao = la.properties.definition;
  const ref = typeof definicao === 'string' && definicao.match(/^\[variables\('(.+)'\)\]$/);
  if (ref) definicao = modelo.variables[ref[1]];
  assert.deepEqual(definicao, JSON.parse(ler('src', 'workflow.json')), 'rode build.sh com o Bicep CLI');
  // os parâmetros do Bicep estão no modelo
  const bicep = ler('src', 'main.bicep');
  for (const m of bicep.matchAll(/^param (\w+)/gm)) assert.ok(modelo.parameters[m[1]], `parâmetro ${m[1]} fora do main.json: rode build.sh`);
  for (const arq of ['deploy-m2.sh', 'deploy-m2.ps1']) {
    const t = fs.readFileSync(path.join(RAIZ, arq), 'utf8');
    assert.doesNotMatch(t, /--template-file[^\n]*main\.bicep/, `${arq} não pode implantar o .bicep (o az baixa o Bicep da internet)`);
    assert.match(t, /--template-file[^\n]*main\.json/);
  }
});

test('Logic App: nomes de ação únicos no fluxo todo e só referências a ações que existem', () => {
  // o Azure recusa a implantação se dois ramos usam o mesmo nome de ação (erro real visto na primeira instalação)
  const txt = ler('src', 'workflow.json');
  const def = JSON.parse(txt);
  const nomes = [];
  (function varrer(a) { for (const [n, v] of Object.entries(a || {})) { nomes.push(n); varrer(v.actions); varrer(v.else && v.else.actions); Object.values(v.cases || {}).forEach((c) => varrer(c.actions)); varrer(v.default && v.default.actions); } })(def.actions);
  const repetidos = nomes.filter((n, i) => nomes.indexOf(n) !== i);
  assert.deepEqual(repetidos, [], `nomes de ação repetidos: ${repetidos.join(', ')}`);
  const refs = new Set([...txt.matchAll(/(?:body|actions|outputs|result)\('([^']+)'\)/g)].map((m) => m[1]));
  const inexistentes = [...refs].filter((n) => !nomes.includes(n));
  assert.deepEqual(inexistentes, [], `referências a ações que não existem: ${inexistentes.join(', ')}`);
  // toda dependência (runAfter) aponta para uma ação do mesmo nível
  (function conferir(a) { for (const v of Object.values(a || {})) { for (const r of Object.keys(v.runAfter || {})) assert.ok(a[r], `runAfter aponta para ${r}, que não está no mesmo nível`); conferir(v.actions); conferir(v.else && v.else.actions); Object.values(v.cases || {}).forEach((c) => conferir(c.actions)); conferir(v.default && v.default.actions); } })(def.actions);
});

test('PowerShell: nenhuma URL passada ao az leva % ou & (o az do Windows é um .cmd e estraga esses caracteres)', () => {
  const ps = fs.readFileSync(path.join(RAIZ, 'deploy-m2.ps1'), 'utf8');
  const ruins = ps.split(/\r?\n/).filter((l) => /--url\s/.test(l) && /--url\s+[^\s]*[%&]/.test(l));
  assert.deepEqual(ruins, []);
});

test('Logic App: a lista de arquivos do SharePoint é usada direto (vem como lista, sem campo value)', () => {
  // erro real na primeira execução: "property 'value' cannot be selected" no Arquivos_recentes
  const def = JSON.parse(ler('src', 'workflow.json'));
  assert.equal(def.actions.Arquivos_recentes.inputs.from, "@body('Arquivos')");
  assert.doesNotMatch(ler('src', 'workflow.json'), /body\('Arquivos'\)\?\['value'\]/);
});

test('Logic App cria card e comentário com o PAT lido do Key Vault, sem expor o PAT no histórico', () => {
  const def = JSON.parse(ler('src', 'workflow.json'));
  const ler_pat = def.actions.Ler_PAT;
  assert.equal(ler_pat.inputs.authentication.type, 'ManagedServiceIdentity');
  assert.equal(ler_pat.inputs.authentication.audience, 'https://vault.azure.net');
  assert.ok(ler_pat.runtimeConfiguration.secureData.properties.includes('outputs'), 'o PAT não pode aparecer na saída');
  const item = def.actions.Para_cada_arquivo.actions.Para_cada_item.actions.Processar;
  const acoes = [
    item.cases.Nova.actions.Tentar_com_area.actions.Criar_card,
    item.cases.Nova.actions.Tentar_sem_area.actions.Criar_card_sem_area,
    item.cases.Comentario.actions.Comentar_no_card,
  ];
  for (const a of acoes) {
    assert.equal(a.type, 'Http');
    assert.match(a.inputs.uri, /^https:\/\/dev\.azure\.com\//);
    assert.match(a.inputs.headers.Authorization, /body\('Ler_PAT'\)/);
    assert.ok(a.runtimeConfiguration.secureData.properties.includes('inputs'), 'o cabeçalho com o PAT não pode aparecer na entrada');
  }
  const txt = ler('src', 'workflow.json');
  assert.doesNotMatch(txt, /visualstudioteamservices|\/httprequest/);
  const bicep = ler('src', 'main.bicep');
  assert.match(bicep, /enableRbacAuthorization: true/);
  assert.match(bicep, /SystemAssigned/);
  assert.match(bicep, /4633458b-17de-408a-b874-0445c86b69e6/, 'a Logic App só lê segredos (Key Vault Secrets User)');
});

test('os instaladores pedem o PAT sem mostrar na tela e não o deixam em disco', () => {
  const ps = fs.readFileSync(path.join(RAIZ, 'deploy-m2.ps1'), 'utf8');
  const sh = ler('deploy-m2.sh');
  assert.match(ps, /Read-Host "    PAT" -AsSecureString/);
  assert.match(ps, /Remove-Item -Force \$arqPat/);
  assert.match(sh, /read -r -s -p "    PAT: " PAT/);
  assert.match(sh, /rm -f "\$WORKDIR\/pat.txt"/);
  for (const t of [ps, sh]) assert.doesNotMatch(t, /(Write-Host|echo)[^\n]*\$(pat|PAT)\b/, 'o PAT nunca é impresso');
});

test('M4: o exemplo de conclusão do prompt é aceito pela API (com o pedido já virado card)', async () => {
  const md = ler('prompt-tarefa-agendada.md');
  const blocos = [...md.matchAll(/```json\n([\s\S]*?)\n```/g)].map((m) => JSON.parse(m[1]));
  const exemplo = blocos.find((b) => b.tipo === 'conclusao');
  assert.ok(exemplo, 'o prompt precisa trazer o exemplo de conclusão');
  const armazenamento = criarArmazenamentoMemoria();
  const intake = criarIntake({ armazenamento, agora: () => AGORA });
  const pedido = await intake.processarLote({ demandas: [{ mensagemId: exemplo.mensagemOrigemId, tipo: 'nova', titulo: 'Pedido de origem do exemplo' }] });
  await intake.confirmar({ hash: pedido.corpo.itens[0].hash, cardId: 1234 });
  const { corpo } = await intake.processarLote({ demandas: [exemplo] });
  assert.equal(corpo.rejeitadas.length, 0, JSON.stringify(corpo.rejeitadas));
  assert.equal(corpo.itens[0].tipo, 'conclusao');
  assert.equal(corpo.itens[0].cardId, 1234);
});

test('M4: Logic App conclui com o estado certo por tipo, comenta, avisa no grupo com Reabrir e protege o PAT', () => {
  const def = JSON.parse(ler('src', 'workflow.json'));
  const sw = def.actions.Para_cada_arquivo.actions.Para_cada_item.actions.Processar;
  const c = sw.cases.Conclusao;
  assert.equal(c.case, 'conclusao');
  const mudar = c.actions.Ja_fechado.else.actions.Mudar_estado;
  assert.equal(mudar.inputs.method, 'PATCH');
  assert.match(JSON.stringify(mudar.inputs.body), /'Done', 'Concluído'/);
  assert.ok(mudar.runtimeConfiguration.secureData.properties.includes('inputs'));
  assert.ok(c.actions.Ler_card.runtimeConfiguration.secureData.properties.includes('inputs'));
  const aviso = JSON.stringify(c.actions.Ja_fechado.else.actions.Card_aviso_conclusao.inputs);
  assert.match(aviso, /"title":"Reabrir"/);
  assert.match(aviso, /'card=', items\('Para_cada_item'\)\?\['cardId'\]/);
  assert.equal(c.actions.Ja_fechado.else.actions.Avisar_conclusao.inputs.host.connection.name, "@parameters('$connections')['teams']['connectionId']");
  const nova = sw.cases.Nova.actions.Concluir_nova;
  assert.match(JSON.stringify(nova.expression), /\['concluir'\]/);
  assert.equal(nova.actions.Mudar_estado_nova.inputs.body[0].value, 'Concluído');
  assert.match(ler('src', 'main.bicep'), /resource teams 'Microsoft.Web\/connections@2016-06-01' existing/);
});
