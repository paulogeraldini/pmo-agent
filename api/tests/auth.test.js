'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { generateKeyPair } = require('jose');
const { criarVerificador, extrairToken } = require('../lib/auth');
const { TENANT, CLIENT, criarEmissor } = require('./ajuda');

async function preparar() {
  const e = await criarEmissor();
  return { ...e, verificar: criarVerificador({ tenantId: TENANT, clientId: CLIENT, keySet: e.keySet }) };
}

test('aceita token v2.0 do tenant da Coopertec com o escopo da API', async () => {
  const { emitir, verificar } = await preparar();
  const u = await verificar(await emitir());
  assert.equal(u.nome, 'Ana Exemplo');
  assert.equal(u.email, 'ana@exemplo.com');
  assert.equal(u.id, 'oid-ana');
});

test('aceita token com emissor v1.0 (sts.windows.net)', async () => {
  const { emitir, verificar } = await preparar();
  const u = await verificar(await emitir({ iss: `https://sts.windows.net/${TENANT}/` }));
  assert.equal(u.id, 'oid-ana');
});

test('aceita a audiência pelo client id puro', async () => {
  const { emitir, verificar } = await preparar();
  await verificar(await emitir({ aud: CLIENT }));
});

test('recusa audiência de outra API', async () => {
  const { emitir, verificar } = await preparar();
  await assert.rejects(verificar(await emitir({ aud: 'api://outra-aplicacao' })));
});

test('recusa emissor de outro tenant', async () => {
  const { emitir, verificar } = await preparar();
  await assert.rejects(verificar(await emitir({ iss: 'https://login.microsoftonline.com/outro-tenant/v2.0' })));
});

test('recusa token com tid de outro tenant, mesmo com emissor correto', async () => {
  const { emitir, verificar } = await preparar();
  await assert.rejects(verificar(await emitir({ tid: 'outro-tenant' })), /tenant/);
});

test('recusa token sem o escopo access_as_user', async () => {
  const { emitir, verificar } = await preparar();
  await assert.rejects(verificar(await emitir({ scp: 'User.Read' })), /escopo/);
});

test('recusa token expirado', async () => {
  const { emitir, verificar } = await preparar();
  await assert.rejects(verificar(await emitir({}, { expira: Math.floor(Date.now() / 1000) - 3600 })));
});

test('recusa token assinado por outra chave', async () => {
  const { emitir, verificar } = await preparar();
  const { privateKey } = await generateKeyPair('RS256');
  await assert.rejects(verificar(await emitir({}, { chave: privateKey })));
});

test('recusa lixo e token sem assinatura', async () => {
  const { verificar } = await preparar();
  await assert.rejects(verificar('isto-nao-e-um-token'));
  const semAssinatura = [
    Buffer.from('{"alg":"none"}').toString('base64url'),
    Buffer.from(JSON.stringify({ tid: TENANT, scp: 'access_as_user', aud: `api://${CLIENT}` })).toString('base64url'),
    '',
  ].join('.');
  await assert.rejects(verificar(semAssinatura));
});

test('extrai o token do cabeçalho próprio ou do Authorization', () => {
  assert.equal(extrairToken({ 'x-pmo-token': ' abc ' }), 'abc');
  assert.equal(extrairToken({ authorization: 'Bearer xyz' }), 'xyz');
  assert.equal(extrairToken({ 'x-pmo-token': 'a', authorization: 'Bearer b' }), 'a');
  assert.equal(extrairToken({ authorization: 'Basic abc' }), '');
  assert.equal(extrairToken({}), '');
});
