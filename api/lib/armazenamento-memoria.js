'use strict';
// Armazenamento em memória com a mesma interface do Table Storage.
// Usado nos testes (da API e de ponta a ponta) e nunca em produção.

function criarArmazenamentoMemoria() {
  const movimentos = new Map(); // `${partitionKey}\u0000${rowKey}` -> entidade
  const docs = new Map(); // nome -> { dados, versao }

  return {
    async ping() { return true; },

    async upsertMovimentos(entidades) {
      for (const e of entidades) movimentos.set(`${e.partitionKey}\u0000${e.rowKey}`, { ...e });
    },

    async listarMovimentos({ particaoDe, particaoAte }) {
      return [...movimentos.values()]
        .filter((e) => e.partitionKey >= particaoDe && e.partitionKey <= particaoAte)
        .map((e) => ({ ...e }));
    },

    async lerDoc(nome) {
      const d = docs.get(nome);
      return d ? JSON.parse(JSON.stringify(d.dados)) : null;
    },

    // Lê, aplica a mudança e grava; a função recebe o valor atual (ou null) e devolve o novo.
    async atualizarDoc(nome, mudar) {
      const atual = docs.get(nome);
      const novo = mudar(atual ? JSON.parse(JSON.stringify(atual.dados)) : null);
      docs.set(nome, { dados: JSON.parse(JSON.stringify(novo)), versao: (atual ? atual.versao : 0) + 1 });
      return novo;
    },

    // Só para os testes: inspeção do que foi gravado.
    _movimentos: movimentos,
  };
}

module.exports = { criarArmazenamentoMemoria };
