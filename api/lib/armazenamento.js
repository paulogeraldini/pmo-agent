'use strict';
// Armazenamento real: Azure Table Storage (S2).
//   pmomoves  : uma linha por movimento de card (PartitionKey = mês, RowKey = dia|id|de|para|origem)
//   pmoconfig : documentos de configuração (apelidos, regras do board)
// A API só cria e atualiza. Não existe operação de apagar movimento: o histórico é só de acrescentar.

const { TableClient, odata } = require('@azure/data-tables');

const TENTATIVAS_CONCORRENCIA = 15;
const espera = (ms) => new Promise((r) => setTimeout(r, ms));
const TAMANHO_LOTE = 100; // limite de uma transação do Table Storage

function criarArmazenamento(connectionString) {
  const opcoes = /^UseDevelopmentStorage=true/i.test(connectionString) || /127\.0\.0\.1/.test(connectionString)
    ? { allowInsecureConnection: true }
    : {};
  const movimentos = TableClient.fromConnectionString(connectionString, 'pmomoves', opcoes);
  const config = TableClient.fromConnectionString(connectionString, 'pmoconfig', opcoes);

  let preparado = null;
  const preparar = () => {
    if (!preparado) {
      preparado = Promise.all([movimentos.createTable(), config.createTable()]).catch((e) => {
        preparado = null;
        throw e;
      });
    }
    return preparado;
  };

  async function lerEntidadeDoc(nome) {
    try {
      return await config.getEntity('cfg', nome);
    } catch (e) {
      if (e.statusCode === 404) return null;
      throw e;
    }
  }

  return {
    async ping() {
      await preparar();
      await lerEntidadeDoc('regras');
      return true;
    },

    async upsertMovimentos(entidades) {
      await preparar();
      const porParticao = new Map();
      for (const e of entidades) {
        if (!porParticao.has(e.partitionKey)) porParticao.set(e.partitionKey, []);
        porParticao.get(e.partitionKey).push(e);
      }
      for (const lista of porParticao.values()) {
        for (let i = 0; i < lista.length; i += TAMANHO_LOTE) {
          await movimentos.submitTransaction(lista.slice(i, i + TAMANHO_LOTE).map((e) => ['upsert', e, 'Merge']));
        }
      }
    },

    async listarMovimentos({ particaoDe, particaoAte }) {
      await preparar();
      const filtro = odata`PartitionKey ge ${particaoDe} and PartitionKey le ${particaoAte}`;
      const saida = [];
      for await (const e of movimentos.listEntities({ queryOptions: { filter: filtro } })) saida.push(e);
      return saida;
    },

    async lerDoc(nome) {
      await preparar();
      const e = await lerEntidadeDoc(nome);
      return e ? JSON.parse(e.json) : null;
    },

    async atualizarDoc(nome, mudar) {
      await preparar();
      for (let tentativa = 0; tentativa < TENTATIVAS_CONCORRENCIA; tentativa++) {
        const atual = await lerEntidadeDoc(nome);
        const novo = mudar(atual ? JSON.parse(atual.json) : null);
        const entidade = { partitionKey: 'cfg', rowKey: nome, json: JSON.stringify(novo) };
        try {
          if (atual) await config.updateEntity(entidade, 'Replace', { etag: atual.etag });
          else await config.createEntity(entidade);
          return novo;
        } catch (e) {
          // 412 = alguém gravou no meio; 409 = alguém criou primeiro. Lê de novo e aplica a mudança.
          if (e.statusCode !== 412 && e.statusCode !== 409) throw e;
          // Espera aleatória crescente: evita que todos tentem de novo no mesmo instante.
          await espera(Math.random() * Math.min(250, 8 * 2 ** tentativa));
        }
      }
      throw new Error('conflito de gravação persistente');
    },
  };
}

module.exports = { criarArmazenamento };
