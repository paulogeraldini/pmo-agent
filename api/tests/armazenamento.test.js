'use strict';
// Contrato do armazenamento: o mesmo conjunto de testes roda na versão em memória (sempre)
// e no Table Storage real, via emulador Azurite (quando AZURITE_TABLES=1, como no CI).

const test = require('node:test');
const assert = require('node:assert/strict');
const { criarArmazenamentoMemoria } = require('../lib/armazenamento-memoria');
const { criarArmazenamento } = require('../lib/armazenamento');

const sufixo = Math.random().toString(36).slice(2, 8);
const linha = (particao, n, extra = {}) => ({
  partitionKey: particao, rowKey: `dia|${n}|0|1|manual`, ts: 1_780_000_000_000 + n, id: n,
  title: `Item ${n}`, fromCol: 0, toCol: 1, source: 'manual', ...extra,
});

function contrato(nome, criar, opcoes = {}) {
  test(`${nome}: gravar o mesmo movimento duas vezes não duplica e mantém o último valor`, opcoes, async () => {
    const a = await criar();
    const p = `m-t1${sufixo}`;
    await a.upsertMovimentos([linha(p, 1, { title: 'antes' })]);
    await a.upsertMovimentos([linha(p, 1, { title: 'depois' })]);
    const r = await a.listarMovimentos({ particaoDe: p, particaoAte: p });
    assert.equal(r.length, 1);
    assert.equal(r[0].title, 'depois');
  });

  test(`${nome}: lista só as partições pedidas (intervalo fechado)`, opcoes, async () => {
    const a = await criar();
    const [p1, p2, p3] = [`m-t2${sufixo}a`, `m-t2${sufixo}b`, `m-t2${sufixo}c`];
    await a.upsertMovimentos([linha(p1, 1), linha(p2, 2), linha(p3, 3)]);
    const r = await a.listarMovimentos({ particaoDe: p1, particaoAte: p2 });
    assert.deepEqual(r.map((x) => x.id).sort(), [1, 2]);
  });

  test(`${nome}: grava lotes grandes em mais de uma partição`, opcoes, async () => {
    const a = await criar();
    const [pa, pb] = [`m-t3${sufixo}a`, `m-t3${sufixo}b`];
    const linhas = [
      ...Array.from({ length: 250 }, (_, i) => linha(pa, i + 1)),
      ...Array.from({ length: 30 }, (_, i) => linha(pb, i + 1)),
    ];
    await a.upsertMovimentos(linhas);
    const r = await a.listarMovimentos({ particaoDe: pa, particaoAte: pb });
    assert.equal(r.length, 280);
  });

  test(`${nome}: documentos de configuração: leitura vazia, criação e atualização`, opcoes, async () => {
    const a = await criar();
    const doc = `doc-${sufixo}`;
    assert.equal(await a.lerDoc(doc), null);
    await a.atualizarDoc(doc, (atual) => ({ ...(atual || {}), x: 1 }));
    await a.atualizarDoc(doc, (atual) => ({ ...atual, y: 2 }));
    assert.deepEqual(await a.lerDoc(doc), { x: 1, y: 2 });
  });

  test(`${nome}: 20 atualizações simultâneas do mesmo documento não perdem nenhuma`, opcoes, async () => {
    const a = await criar();
    const doc = `conc-${sufixo}`;
    await Promise.all(
      Array.from({ length: 20 }, (_, i) => a.atualizarDoc(doc, (atual) => ({ ...(atual || {}), [`k${i}`]: i })))
    );
    assert.equal(Object.keys(await a.lerDoc(doc)).length, 20);
  });

  test(`${nome}: ping`, opcoes, async () => {
    assert.equal(await (await criar()).ping(), true);
  });
}

contrato('memória', async () => criarArmazenamentoMemoria());

const azurite = process.env.AZURITE_TABLES === '1';
contrato('Table Storage (Azurite)', async () => criarArmazenamento('UseDevelopmentStorage=true'), {
  skip: azurite ? false : 'defina AZURITE_TABLES=1 com o Azurite rodando',
});
