'use strict';
// Apoio dos testes: chaves de assinatura locais e tokens com o mesmo formato do Entra ID.

const { generateKeyPair, exportJWK, createLocalJWKSet, SignJWT } = require('jose');

const TENANT = 'ea055b04-db0c-43bc-bd91-cc2af6d4384b';
const CLIENT = '2f87f40e-81dd-48b9-8a2b-a3a6e30d8779';

async function criarEmissor() {
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  const jwk = { ...(await exportJWK(publicKey)), kid: 'chave-de-teste', alg: 'RS256', use: 'sig' };
  const keySet = createLocalJWKSet({ keys: [jwk] });

  async function emitir(sobrescrever = {}, { chave = privateKey, expira = '10m' } = {}) {
    const p = {
      tid: TENANT,
      scp: 'access_as_user',
      oid: 'oid-ana',
      name: 'Ana Exemplo',
      preferred_username: 'ana@exemplo.com',
      ...sobrescrever,
    };
    const { iss = `https://login.microsoftonline.com/${TENANT}/v2.0`, aud = `api://${CLIENT}`, ...claims } = p;
    return new SignJWT(claims)
      .setProtectedHeader({ alg: 'RS256', kid: 'chave-de-teste' })
      .setIssuer(iss)
      .setAudience(aud)
      .setIssuedAt()
      .setExpirationTime(expira)
      .sign(chave);
  }

  return { keySet, emitir };
}

// Data fixa para os testes: 11/12/2026 14:00 em Brasília.
const AGORA = Date.parse('2026-12-11T17:00:00Z');

module.exports = { TENANT, CLIENT, AGORA, criarEmissor };
