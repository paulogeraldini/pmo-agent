#!/usr/bin/env bash
# Gera deploy-m2.sh (script único para o Azure Cloud Shell) a partir de src/.
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'PY'
from pathlib import Path
src = Path("src")
out = (src / "deploy.template.sh").read_text(encoding="utf-8")
out = out.replace("@@WORKFLOW_JSON@@", (src / "workflow.json").read_text(encoding="utf-8").rstrip("\n"))
out = out.replace("@@MAIN_BICEP@@", (src / "main.bicep").read_text(encoding="utf-8").rstrip("\n"))
Path("deploy-m2.sh").write_text(out, encoding="utf-8")
PY
chmod +x deploy-m2.sh
python3 - <<'PY2'
from pathlib import Path
src = Path("src")
prompt = (src / "prompt.template.md").read_text(encoding="utf-8").replace("@@FONTES@@", (src / "fontes.md").read_text(encoding="utf-8").strip())
Path("prompt-tarefa-agendada.md").write_text(prompt, encoding="utf-8")
PY2
python3 - <<'PY3'
from pathlib import Path
src = Path("src")
ps = (src / "deploy.template.ps1").read_text(encoding="utf-8")
ps = ps.replace("@@WORKFLOW_JSON@@", (src / "workflow.json").read_text(encoding="utf-8").rstrip("\n"))
ps = ps.replace("@@MAIN_BICEP@@", (src / "main.bicep").read_text(encoding="utf-8").rstrip("\n"))
# BOM: o Windows PowerShell 5.1 só lê acentos corretamente em UTF-8 com BOM; CRLF é o padrão do Windows
Path("deploy-m2.ps1").write_bytes(b"\xef\xbb\xbf" + ps.replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8"))
PY3
echo "deploy-m2.sh, deploy-m2.ps1 e prompt-tarefa-agendada.md gerados"
