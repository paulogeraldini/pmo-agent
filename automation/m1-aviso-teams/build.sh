#!/usr/bin/env bash
# Gera, a partir de src/: src/main.json (modelo ARM compilado do Bicep), deploy-m1.sh (Cloud Shell) e deploy-m1.ps1 (Windows).
set -euo pipefail
cd "$(dirname "$0")"
BICEP_BIN="${BICEP:-$(command -v bicep || true)}"
[ -z "$BICEP_BIN" ] && [ -x /tmp/bicep ] && BICEP_BIN=/tmp/bicep
if [ -n "$BICEP_BIN" ]; then "$BICEP_BIN" build src/main.bicep --outfile src/main.json 2>/dev/null; echo "src/main.json recompilado do Bicep"
else echo "aviso: Bicep CLI não encontrado; mantendo o src/main.json atual" >&2; fi
python3 - <<'PY'
from pathlib import Path
src = Path("src")
wf = (src / "workflow.json").read_text(encoding="utf-8").rstrip("\n")
sh = (src / "deploy.template.sh").read_text(encoding="utf-8").replace("@@WORKFLOW_JSON@@", wf).replace("@@MAIN_BICEP@@", (src / "main.bicep").read_text(encoding="utf-8").rstrip("\n"))
Path("deploy-m1.sh").write_text(sh, encoding="utf-8")
ps = (src / "deploy.template.ps1").read_text(encoding="utf-8").replace("@@WORKFLOW_JSON@@", wf).replace("@@MAIN_JSON@@", (src / "main.json").read_text(encoding="utf-8").rstrip("\n"))
Path("deploy-m1.ps1").write_bytes(b"\xef\xbb\xbf" + ps.replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8"))
PY
chmod +x deploy-m1.sh
echo "gerados: deploy-m1.sh, deploy-m1.ps1"
