#!/usr/bin/env bash
# Crea (o reutiliza) todo lo de Azure AI Foundry que usa WebAIChat:
#   1. el recurso de Foundry (tipo AIServices, con gestión de proyectos)
#   2. el proyecto de Foundry
#   3. un despliegue de modelo
#   4. el rol "Foundry User" para tu usuario (para usar la app en local)
#   5. un agente que usa ese modelo
# y guarda los nombres en deploy/foundry.env, que leen los demás scripts.
#
# Uso, desde la raíz del proyecto (Git Bash, macOS o Linux):
#     az login
#     bash deploy/foundry-create.sh
#
# Pregunta el nombre del recurso y del proyecto. Para no preguntar:
#     FOUNDRY_RESOURCE=mi-foundry FOUNDRY_PROJECT=mi-proyecto bash deploy/foundry-create.sh
#
# Flujo completo:
#     bash deploy/foundry-create.sh      # Foundry: recurso, proyecto, modelo, agente
#     bash deploy/appservice-create.sh   # Web App + login + App Insights
#
# Se puede volver a ejecutar sin problema: lo que ya existe se reutiliza.
set -euo pipefail
export MSYS_NO_PATHCONV=1   # ver appservice-create.sh

# pwd -W (solo Git Bash) da la ruta como C:/..., que entienden los programas de Windows.
DEPLOY_DIR="$(cd "$(dirname "$0")" && { pwd -W 2>/dev/null || pwd; })"
ROOT_DIR="$(dirname "$DEPLOY_DIR")"
SAVED="$DEPLOY_DIR/foundry.env"
# ¿Vienen los dos nombres en el comando? Entonces no se pregunta nada.
FROM_COMMAND=false
[ -n "${FOUNDRY_RESOURCE:-}" ] && [ -n "${FOUNDRY_PROJECT:-}" ] && FROM_COMMAND=true
# Si ya se ejecutó antes, sus valores son los que se proponen por defecto.
[ -f "$SAVED" ] && . "$SAVED"

# ---------------- Configuración ----------------
RG="${FOUNDRY_RG:-AI-103-RG}"
LOCATION="${FOUNDRY_LOCATION:-eastus}"
MODEL_NAME="${MODEL_NAME:-gpt-5.2}"                 # modelo del catálogo
MODEL_VERSION="${MODEL_VERSION:-2025-12-11}"
MODEL_SKU="${MODEL_SKU:-GlobalStandard}"
MODEL_CAPACITY="${MODEL_CAPACITY:-50}"              # miles de tokens por minuto
MODEL_DEPLOYMENT="${MODEL_DEPLOYMENT:-$MODEL_NAME}" # nombre del despliegue
AGENT_NAME="${AGENT_NAME:-webaichat-agent}"
# ------------------------------------------------

step() { echo; echo "==> $*"; }

step "0. Nombres"
echo "El nombre del recurso se usa en la URL (https://<recurso>.services.ai.azure.com):"
echo "debe ser único en todo Azure, de 2 a 64 caracteres: letras, números y guiones."
if [ "$FROM_COMMAND" = "false" ] && [ -t 0 ]; then
  PREVIOUS_RESOURCE="${FOUNDRY_RESOURCE:-}"
  read -r -p "Nombre del recurso de Foundry [${PREVIOUS_RESOURCE}]: " ANSWER
  FOUNDRY_RESOURCE="${ANSWER:-$PREVIOUS_RESOURCE}"
  # Si cambiaste de recurso, el proyecto guardado ya no aplica.
  [ "$FOUNDRY_RESOURCE" != "$PREVIOUS_RESOURCE" ] && FOUNDRY_PROJECT=""
  DEFAULT_PROJECT="${FOUNDRY_PROJECT:-${FOUNDRY_RESOURCE}-project}"
  read -r -p "Nombre del proyecto de Foundry [$DEFAULT_PROJECT]: " ANSWER
  FOUNDRY_PROJECT="${ANSWER:-$DEFAULT_PROJECT}"
fi
FOUNDRY_PROJECT="${FOUNDRY_PROJECT:-${FOUNDRY_RESOURCE:-}-project}"

if [[ ! "${FOUNDRY_RESOURCE:-}" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}[a-zA-Z0-9]$ ]]; then
  echo "Nombre de recurso no válido: '${FOUNDRY_RESOURCE:-}'" >&2; exit 1
fi
if [[ ! "$FOUNDRY_PROJECT" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{1,62}[a-zA-Z0-9]$ ]]; then
  echo "Nombre de proyecto no válido: '$FOUNDRY_PROJECT'" >&2; exit 1
fi

echo
echo "  Grupo de recursos: $RG ($LOCATION)"
echo "  Recurso:           $FOUNDRY_RESOURCE"
echo "  Proyecto:          $FOUNDRY_PROJECT"
echo "  Modelo:            $MODEL_NAME $MODEL_VERSION -> despliegue '$MODEL_DEPLOYMENT' ($MODEL_SKU, $MODEL_CAPACITY K TPM)"
echo "  Agente:            $AGENT_NAME"
if [ "$FROM_COMMAND" = "false" ] && [ -t 0 ]; then
  read -r -p "¿Continuar? (escribe 'si'): " ANSWER
  [ "$ANSWER" = "si" ] || { echo "Cancelado."; exit 1; }
fi

step "1. Sesión de Azure y grupo de recursos"
az account show --query "{suscripcion:name}" -o table
if [ "$(az group exists -n "$RG")" = "true" ]; then
  echo "El grupo $RG ya existe."
else
  az group create -n "$RG" -l "$LOCATION" -o none && echo "Grupo $RG creado."
fi

step "2. Recurso de Foundry: $FOUNDRY_RESOURCE"
if az cognitiveservices account show -g "$RG" -n "$FOUNDRY_RESOURCE" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  # AIServices + --allow-project-management = recurso de Foundry del portal nuevo.
  # --custom-domain da el subdominio <recurso>.services.ai.azure.com (lo necesitan los proyectos).
  az cognitiveservices account create -g "$RG" -n "$FOUNDRY_RESOURCE" -l "$LOCATION" \
    --kind AIServices --sku S0 --custom-domain "$FOUNDRY_RESOURCE" \
    --allow-project-management --assign-identity --yes -o none
  echo "Creado."
fi
FOUNDRY_ID=$(az cognitiveservices account show -g "$RG" -n "$FOUNDRY_RESOURCE" --query id -o tsv)

step "3. Proyecto de Foundry: $FOUNDRY_PROJECT"
if az cognitiveservices account project show -g "$RG" -n "$FOUNDRY_RESOURCE" --project-name "$FOUNDRY_PROJECT" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az cognitiveservices account project create -g "$RG" -n "$FOUNDRY_RESOURCE" -l "$LOCATION" \
    --project-name "$FOUNDRY_PROJECT" --assign-identity -o none
  echo "Creado."
fi
PROJECT_ENDPOINT="https://$FOUNDRY_RESOURCE.services.ai.azure.com/api/projects/$FOUNDRY_PROJECT"

step "4. Despliegue del modelo: $MODEL_DEPLOYMENT"
if az cognitiveservices account deployment show -g "$RG" -n "$FOUNDRY_RESOURCE" --deployment-name "$MODEL_DEPLOYMENT" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az cognitiveservices account deployment create -g "$RG" -n "$FOUNDRY_RESOURCE" \
    --deployment-name "$MODEL_DEPLOYMENT" --model-name "$MODEL_NAME" --model-version "$MODEL_VERSION" \
    --model-format OpenAI --sku-name "$MODEL_SKU" --sku-capacity "$MODEL_CAPACITY" -o none
  echo "Creado."
fi

step "5. Rol 'Foundry User' para tu usuario (uso en local)"
USER_ID=$(az ad signed-in-user show --query id -o tsv)
# --include-inherited: cuenta también si ya lo tienes en el grupo o la suscripción.
EXISTING=$(az role assignment list --assignee "$USER_ID" --scope "$FOUNDRY_ID" --include-inherited \
  --role "Foundry User" --query "length(@)" -o tsv)
if [ "$EXISTING" != "0" ]; then
  echo "Ya lo tienes."
else
  az role assignment create --assignee-object-id "$USER_ID" --assignee-principal-type User \
    --role "Foundry User" --scope "$FOUNDRY_ID" -o none
  echo "Asignado (puede tardar unos minutos en funcionar)."
fi

step "6. Agente: $AGENT_NAME"
# La CLI no crea agentes: se usa el SDK, con el Python del entorno virtual si existe.
PYTHON=python
for candidate in "$ROOT_DIR/.venv/Scripts/python.exe" "$ROOT_DIR/.venv/bin/python"; do
  [ -x "$candidate" ] && PYTHON="$candidate" && break
done
PYTHONIOENCODING=utf-8 "$PYTHON" "$DEPLOY_DIR/create_agent.py" "$PROJECT_ENDPOINT" "$AGENT_NAME" "$MODEL_DEPLOYMENT"

step "7. Guardando la configuración"
# Los demás scripts (appservice-*, appinsights-create) leen este archivo.
# Formato ': "${VAR:=valor}"' -> una variable pasada al ejecutar un script sigue mandando.
cat > "$SAVED" <<EOF
# Generado por deploy/foundry-create.sh. No contiene secretos.
: "\${FOUNDRY_RESOURCE:=$FOUNDRY_RESOURCE}"
: "\${FOUNDRY_PROJECT:=$FOUNDRY_PROJECT}"
: "\${FOUNDRY_RG:=$RG}"
: "\${FOUNDRY_LOCATION:=$LOCATION}"
: "\${MODEL_DEPLOYMENT:=$MODEL_DEPLOYMENT}"
: "\${AGENT_NAME:=$AGENT_NAME}"
EOF
echo "Guardado en deploy/foundry.env"

# El .env local: se actualiza solo si dices que sí.
ENV_FILE="$ROOT_DIR/.env"
if [ -t 0 ]; then
  read -r -p "¿Actualizar también el .env local con estos valores? (s/N): " ANSWER
  if [ "$ANSWER" = "s" ] || [ "$ANSWER" = "S" ]; then
    [ -f "$ENV_FILE" ] || cp "$ROOT_DIR/.env.example" "$ENV_FILE"
    set_env() {  # cambia KEY=... (aunque esté comentada) o la añade al final
      local key="$1" value="$2"
      if grep -qE "^#? ?$key=" "$ENV_FILE"; then
        sed -i.bak -E "s|^#? ?$key=.*|$key=$value|" "$ENV_FILE" && rm -f "$ENV_FILE.bak"
      else
        echo "$key=$value" >> "$ENV_FILE"
      fi
    }
    set_env AZURE_AI_PROJECT_ENDPOINT "$PROJECT_ENDPOINT"
    set_env AZURE_AI_MODEL_DEPLOYMENT "$MODEL_DEPLOYMENT"
    set_env AZURE_AI_AGENT_NAME "$AGENT_NAME"
    echo ".env actualizado."
  fi
fi

step "Listo"
echo "Endpoint del proyecto: $PROJECT_ENDPOINT"
echo "Siguiente paso:        bash deploy/appservice-create.sh"
