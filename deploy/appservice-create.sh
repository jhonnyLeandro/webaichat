#!/usr/bin/env bash
# Crea (o actualiza) WebAIChat en Azure App Service, con login de Microsoft.
# Explicación paso a paso: docs/app-service.md
#
# Uso, desde la raíz del proyecto (Git Bash, macOS o Linux):
#     az login
#     bash deploy/appservice-create.sh
#
# Se puede volver a ejecutar sin problema: lo que ya existe se reutiliza.
# Para cambiar un valor sin editar el archivo:  APP=webaichat-otro bash deploy/appservice-create.sh
set -euo pipefail

# Git Bash convierte "/subscriptions/..." en una ruta de Windows y rompe los
# comandos de az que reciben IDs de recursos. Esto lo desactiva.
export MSYS_NO_PATHCONV=1

# Nombres de Foundry guardados por deploy/foundry-create.sh (si se ejecutó).
FOUNDRY_ENV="$(dirname "$0")/foundry.env"
[ -f "$FOUNDRY_ENV" ] && . "$FOUNDRY_ENV"

# ---------------- Configuración ----------------
RG="${RG:-AI-103-RG}"                       # grupo de recursos de la app
LOCATION="${LOCATION:-westus2}"             # región con cuota para B1
PLAN="${PLAN:-plan-webaichat}"
SKU="${SKU:-B1}"
APP="${APP:-webaichat-84c276}"              # nombre único global -> <APP>.azurewebsites.net

FOUNDRY_RESOURCE="${FOUNDRY_RESOURCE:-ai-103-test-project}"
FOUNDRY_RG="${FOUNDRY_RG:-AI-103-RG}"
FOUNDRY_PROJECT="${FOUNDRY_PROJECT:-ai-103-test-project-project}"
MODEL_DEPLOYMENT="${MODEL_DEPLOYMENT:-gpt-5.2}"
AGENT_NAME="${AGENT_NAME:-test-webai-agent}"

ENABLE_AUTH="${ENABLE_AUTH:-true}"          # login con Microsoft Entra ID
ENABLE_TRACING="${ENABLE_TRACING:-true}"    # Application Insights + vista de rastreo
# ------------------------------------------------

AUTH_APP_NAME="WebAIChat ($APP)"
step() { echo; echo "==> $*"; }

step "0. Comprobando la sesión de Azure"
az account show --query "{suscripcion:name, tenant:tenantId}" -o table
TENANT=$(az account show --query tenantId -o tsv)
FOUNDRY_ID=$(az cognitiveservices account show -g "$FOUNDRY_RG" -n "$FOUNDRY_RESOURCE" --query id -o tsv)
PROJECT_ENDPOINT="https://$FOUNDRY_RESOURCE.services.ai.azure.com/api/projects/$FOUNDRY_PROJECT"

step "1. Plan de App Service: $PLAN ($SKU, Linux, $LOCATION)"
if az appservice plan show -g "$RG" -n "$PLAN" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az appservice plan create -g "$RG" -n "$PLAN" --is-linux --sku "$SKU" -l "$LOCATION" -o none
fi

step "2. Web App: $APP (Python 3.12, identidad administrada)"
if az webapp show -g "$RG" -n "$APP" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az webapp create -g "$RG" -p "$PLAN" -n "$APP" --runtime "PYTHON:3.12" --assign-identity "[system]" -o none
fi
PRINCIPAL_ID=$(az webapp identity show -g "$RG" -n "$APP" --query principalId -o tsv)

step "3. Rol 'Foundry User' para la identidad de la app sobre $FOUNDRY_RESOURCE"
EXISTING=$(az role assignment list --assignee "$PRINCIPAL_ID" --scope "$FOUNDRY_ID" --role "Foundry User" --query "length(@)" -o tsv)
if [ "$EXISTING" != "0" ]; then
  echo "Ya está asignado."
else
  az role assignment create --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
    --role "Foundry User" --scope "$FOUNDRY_ID" -o none
fi

step "4. Configuración de la app (variables, arranque, HTTPS, TLS)"
az webapp config appsettings set -g "$RG" -n "$APP" -o none --settings \
  AZURE_AI_PROJECT_ENDPOINT="$PROJECT_ENDPOINT" \
  AZURE_AI_MODEL_DEPLOYMENT="$MODEL_DEPLOYMENT" \
  AZURE_AI_AGENT_NAME="$AGENT_NAME" \
  LOG_LEVEL="info" \
  SCM_DO_BUILD_DURING_DEPLOYMENT="true" \
  WEBSITES_PORT="8000"
az webapp config set -g "$RG" -n "$APP" -o none --min-tls-version 1.2 --ftps-state Disabled \
  --startup-file "gunicorn -w 2 -k uvicorn.workers.UvicornWorker --timeout 120 -b 0.0.0.0:8000 app.main:app"
az webapp update -g "$RG" -n "$APP" --https-only true -o none

step "5. Empaquetando y desplegando el código"
python deploy/package.py
az webapp deploy -g "$RG" -n "$APP" --src-path dist/webaichat.zip --type zip --track-status true -o none

if [ "$ENABLE_AUTH" = "true" ]; then
  step "6. Login con Microsoft Entra ID (Easy Auth)"
  APPID=$(az ad app list --display-name "$AUTH_APP_NAME" --query "[0].appId" -o tsv)
  if [ -z "$APPID" ]; then
    APPID=$(az ad app create --display-name "$AUTH_APP_NAME" --sign-in-audience AzureADMyOrg \
      --web-redirect-uris "https://$APP.azurewebsites.net/.auth/login/aad/callback" \
      --enable-id-token-issuance true --query appId -o tsv)
    echo "Registro de app creado: $APPID"
  else
    echo "Registro de app existente: $APPID"
  fi
  az ad sp show --id "$APPID" -o none 2>/dev/null || az ad sp create --id "$APPID" -o none

  az extension add --name authV2 --only-show-errors
  # Una app nueva usa auth "v1"; los comandos de abajo necesitan "v2".
  # Si ya está en v2 este comando falla, y eso está bien: se ignora.
  az webapp auth config-version upgrade -g "$RG" -n "$APP" -o none 2>/dev/null || true

  # El secreto va directo de Entra a App Service; nunca se muestra ni se guarda en disco.
  SECRET=$(az ad app credential reset --id "$APPID" --display-name easyauth --years 1 --query password -o tsv --only-show-errors)
  az webapp auth microsoft update -g "$RG" -n "$APP" --client-id "$APPID" --client-secret "$SECRET" \
    --issuer "https://login.microsoftonline.com/$TENANT/v2.0" --yes --only-show-errors -o none
  unset SECRET

  az webapp auth update -g "$RG" -n "$APP" --enabled true \
    --action RedirectToLoginPage --redirect-provider azureactivedirectory --only-show-errors -o none
  az webapp restart -g "$RG" -n "$APP"
  echo "Secreto del login válido por 1 año (hasta $(date -d '+1 year' +%Y-%m-%d 2>/dev/null || echo 'dentro de 1 año'))."
fi

if [ "$ENABLE_TRACING" = "true" ]; then
  step "7. Observabilidad (Application Insights) -> deploy/appinsights-create.sh"
  # Crea/reutiliza App Insights, lo conecta a Foundry y da permisos a la identidad
  # de esta app (una Web App recreada tiene identidad nueva y necesita el rol otra vez).
  APP="$APP" APP_RG="$RG" FOUNDRY_RESOURCE="$FOUNDRY_RESOURCE" FOUNDRY_RG="$FOUNDRY_RG" \
    FOUNDRY_PROJECT="$FOUNDRY_PROJECT" bash "$(dirname "$0")/appinsights-create.sh"
fi

step "Listo"
echo "URL: https://$APP.azurewebsites.net"
echo "Logs: az webapp log tail -g $RG -n $APP"
