'use strict';
// Armazenamento em memória com a mesma interface do Table Storage.
// Usado nos testes (da API e de ponta a ponta) e nunca em produção.

function criarArmazenamentoMemoria() {
  const movimentos = new Map(); // `${partitionKey}\u0000${rowKey}` -> entidade
  const docs = new Map(); // nome -> { dados, versao }
  const mensagens = new Map(); // hash -> registro do intake (M2)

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

    // Intake (M2): reserva atômica de uma mensagem do Teams. Só acrescenta e atualiza; nunca apaga.
    async reservarMensagem(hash, { tipo, agora, expiraMs, maxTentativas }) {
      const atual = mensagens.get(hash);
      if (!atual) {
        mensagens.set(hash, { estado: 'reservado', tipo, tentativas: 1, criadoEm: agora, atualizadoEm: agora });
        return { reservada: true };
      }
      const retomavel = (atual.estado === 'falhou' || (atual.estado === 'reservado' && agora - atual.atualizadoEm > expiraMs))
        && atual.tentativas < maxTentativas;
      if (!retomavel) return { reservada: false, atual: { ...atual } };
      mensagens.set(hash, { ...atual, estado: 'reservado', tentativas: atual.tentativas + 1, atualizadoEm: agora });
      return { reservada: true };
    },

    async lerMensagem(hash) {
      const m = mensagens.get(hash);
      return m ? { ...m } : null;
    },

    async atualizarMensagem(hash, campos) {
      const atual = mensagens.get(hash);
      if (!atual) return false;
      mensagens.set(hash, { ...atual, ...campos });
      return true;
    },

    // Só para os testes: inspeção do que foi gravado.
    _movimentos: movimentos,
    _mensagens: mensagens,
  };
}

module.exports = { criarArmazenamentoMemoria };
