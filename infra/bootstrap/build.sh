#!/usr/bin/env bash
# Gera bootstrap-onda0.sh (script único para o Azure Cloud Shell) a partir do template e de infra/main.bicep.
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'PY'
from pathlib import Path
out = Path("bootstrap.template.sh").read_text(encoding="utf-8")
out = out.replace("@@MAIN_BICEP@@", Path("../main.bicep").read_text(encoding="utf-8").rstrip("\n"))
Path("bootstrap-onda0.sh").write_text(out, encoding="utf-8")
PY
chmod +x bootstrap-onda0.sh
echo "bootstrap-onda0.sh gerado"
