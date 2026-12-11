#!/usr/bin/env bash
# Gera, a partir de src/: src/main.json (modelo ARM compilado do Bicep), deploy-m2.sh (Cloud Shell),
# deploy-m2.ps1 (Windows) e prompt-tarefa-agendada.md. Rode depois de editar qualquer arquivo de src/.
# Para recompilar o Bicep é preciso o CLI: defina BICEP=/caminho/bicep, ou deixe `bicep` no PATH.
set -euo pipefail
cd "$(dirname "$0")"
BICEP_BIN="${BICEP:-$(command -v bicep || true)}"
[ -z "$BICEP_BIN" ] && [ -x /tmp/bicep ] && BICEP_BIN=/tmp/bicep
if [ -n "$BICEP_BIN" ]; then
  "$BICEP_BIN" build src/main.bicep --outfile src/main.json 2>/dev/null
  echo "src/main.json recompilado do Bicep"
else
  echo "aviso: Bicep CLI não encontrado; mantendo o src/main.json atual (rode de novo com BICEP=... se mudou o main.bicep)" >&2
fi
python3 - <<'PY'
from pathlib import Path
src = Path("src")
wf = (src / "workflow.json").read_text(encoding="utf-8").rstrip("\n")
modelo = (src / "main.json").read_text(encoding="utf-8").rstrip("\n")

sh = (src / "deploy.template.sh").read_text(encoding="utf-8").replace("@@WORKFLOW_JSON@@", wf).replace("@@MAIN_JSON@@", modelo)
Path("deploy-m2.sh").write_text(sh, encoding="utf-8")

ps = (src / "deploy.template.ps1").read_text(encoding="utf-8").replace("@@WORKFLOW_JSON@@", wf).replace("@@MAIN_JSON@@", modelo)
# BOM: o Windows PowerShell 5.1 só lê acentos corretamente em UTF-8 com BOM; CRLF é o padrão do Windows
Path("deploy-m2.ps1").write_bytes(b"\xef\xbb\xbf" + ps.replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8"))

prompt = (src / "prompt.template.md").read_text(encoding="utf-8").replace("@@FONTES@@", (src / "fontes.md").read_text(encoding="utf-8").strip())
Path("prompt-tarefa-agendada.md").write_text(prompt, encoding="utf-8")
PY
chmod +x deploy-m2.sh
echo "gerados: deploy-m2.sh, deploy-m2.ps1, prompt-tarefa-agendada.md"
