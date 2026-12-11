'use strict';
// Validação do login Entra ID da Coopertec (S2).
// O board manda o token de acesso da própria API (escopo access_as_user). Aqui conferimos
// assinatura, emissor (v1.0 e v2.0), audiência, tenant e escopo antes de qualquer leitura ou gravação.

const { createRemoteJWKSet, jwtVerify } = require('jose');

const ESCOPO = 'access_as_user';

function criarVerificador({ tenantId, clientId, keySet }) {
  if (!tenantId || !clientId) throw new Error('tenantId e clientId são obrigatórios');
  const chaves = keySet || createRemoteJWKSet(new URL(`https://login.microsoftonline.com/${tenantId}/discovery/v2.0/keys`));
  const emissores = [`https://login.microsoftonline.com/${tenantId}/v2.0`, `https://sts.windows.net/${tenantId}/`];
  const audiencias = [`api://${clientId}`, clientId];

  return async function verificar(token) {
    const { payload } = await jwtVerify(token, chaves, {
      issuer: emissores,
      audience: audiencias,
      algorithms: ['RS256'],
      clockTolerance: 60,
    });
    if (payload.tid !== tenantId) throw new Error('tenant inválido');
    const escopos = String(payload.scp || '').split(' ');
    if (!escopos.includes(ESCOPO)) throw new Error('escopo ausente');
    const email = String(payload.preferred_username || payload.upn || payload.email || '');
    return {
      id: String(payload.oid || payload.sub || ''),
      nome: String(payload.name || email || 'desconhecido').slice(0, 120),
      email: email.slice(0, 120),
    };
  };
}

// O token vem no cabeçalho X-Pmo-Token (o Static Web Apps pode reescrever o Authorization);
// o Authorization: Bearer continua aceito para chamadas diretas.
function extrairToken(headers) {
  const proprio = headers['x-pmo-token'];
  if (proprio) return String(proprio).trim();
  const auth = String(headers['authorization'] || '');
  return /^Bearer\s+/i.test(auth) ? auth.replace(/^Bearer\s+/i, '').trim() : '';
}

module.exports = { criarVerificador, extrairToken };
