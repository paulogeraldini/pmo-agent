#!/usr/bin/env bash
# Gera deploy-m1.sh (script único para o Azure Cloud Shell) a partir de src/.
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'PY'
from pathlib import Path
src = Path("src")
out = (src / "deploy.template.sh").read_text(encoding="utf-8")
out = out.replace("@@WORKFLOW_JSON@@", (src / "workflow.json").read_text(encoding="utf-8").rstrip("\n"))
out = out.replace("@@MAIN_BICEP@@", (src / "main.bicep").read_text(encoding="utf-8").rstrip("\n"))
Path("deploy-m1.sh").write_text(out, encoding="utf-8")
PY
chmod +x deploy-m1.sh
echo "deploy-m1.sh gerado"
