"""Crea dist/webaichat.zip con solo lo que necesita App Service.

Incluye app/ y requirements.txt. Deja fuera .venv, .env (¡secretos!),
__pycache__ y todo lo demás. App Service instala las dependencias al
desplegar porque SCM_DO_BUILD_DURING_DEPLOYMENT=true.

Uso (desde la raíz del proyecto):
    python deploy/package.py
    az webapp deploy -g <grupo> -n <app> --src-path dist/webaichat.zip --type zip
"""

import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "dist" / "webaichat.zip"

OUT.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.write(ROOT / "requirements.txt", "requirements.txt")
    for path in sorted((ROOT / "app").rglob("*")):
        if path.is_file() and "__pycache__" not in path.parts:
            zf.write(path, path.relative_to(ROOT).as_posix())

names = zipfile.ZipFile(OUT).namelist()
print(f"{OUT.relative_to(ROOT)}: {len(names)} archivos")
for name in names:
    print("  ", name)
