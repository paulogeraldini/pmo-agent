const COLS = ['Backlog','Em Andamento','Impedido','Impedido QA','Concluído'];
const COL_CLASSES = ['col-todo','col-doing','col-blocked','col-blocked','col-done'];
const COL_MAP = {
  // Proposed/Backlog
  'to do':0,'backlog':0,'new':0,'open':0,'approved':0,'planejado':0,'prioridades':0,'apontar horas':0,
  // In Progress
  'in progress':1,'em desenvolvimento':1,'active':1,'committed':1,'em teste qa':1,
  'subir para produção':1,'reanalise':1,'em validação produção':1,'subir qa':1,
  'validação área de negócios':1,'pronto para teste qa':1,'pronto para produção':1,
  'validação pré-prod':1,'cross-sprint':1,'reanalise qa':1,
  // Blocked
  'impedido':2,'blocked':2,'bloqueado':2,
  // Blocked QA
  'impedido qa':3,
  // Done
  'done':4,'concluído':4,'closed':4,'resolved':4,'completed':4,'removed':4
};
// Map col index to state per work item type
function colToState(colIdx, type) {
  const isTask = (type||'Task').toLowerCase().includes('task');
  const map = isTask
    ? ['To Do','In Progress','Impedido','Impedido QA','Done']
    : ['Backlog','Em Desenvolvimento','Impedido','Impedido QA','Concluído'];
  return map[colIdx] || map[0];
}

let cfg = {};
let items = [];
let areaPaths = [];
let iterations = [];
let pbis = [];
let aliases = {};
let pending = null;
let pendingTags = [];

