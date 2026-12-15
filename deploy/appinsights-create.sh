#!/usr/bin/env bash
# Crea Application Insights para la vista de rastreo y lo conecta a Foundry.
# Explicación: docs/app-service.md (sección "Observabilidad y rastreo")
#
# Uso, desde la raíz del proyecto (Git Bash, macOS o Linux):
#     az login
#     bash deploy/appinsights-create.sh
#
# Qué hace:
#   1. Un área de trabajo de Log Analytics (donde se guardan los datos).
#   2. Un Application Insights que usa esa área de trabajo.
#   3. Lo conecta al proyecto de Foundry -> las trazas también se ven en el
#      portal de Foundry (Observability > Tracing), y la app lo encuentra sola.
#   4. Si existe la Web App: le da permiso de lectura y le pasa la configuración.
#
# Coste: se paga por GB ingerido (los primeros 5 GB/mes son gratis por cuenta
# de facturación). Para esta app de pruebas debería ser ~0. Se puede volver a
# ejecutar sin problema: lo que ya existe se reutiliza.
set -euo pipefail
export MSYS_NO_PATHCONV=1   # ver appservice-create.sh

# Nombres de Foundry guardados por deploy/foundry-create.sh (si se ejecutó).
FOUNDRY_ENV="$(dirname "$0")/foundry.env"
[ -f "$FOUNDRY_ENV" ] && . "$FOUNDRY_ENV"

# ---------------- Configuración ----------------
RG="${RG:-AI-103-RG}"
LOCATION="${LOCATION:-eastus}"              # misma región que el recurso de Foundry
WORKSPACE="${WORKSPACE:-log-webaichat}"
APPINSIGHTS="${APPINSIGHTS:-appi-webaichat}"

FOUNDRY_RESOURCE="${FOUNDRY_RESOURCE:-ai-103-test-project}"
FOUNDRY_RG="${FOUNDRY_RG:-AI-103-RG}"
FOUNDRY_PROJECT="${FOUNDRY_PROJECT:-ai-103-test-project-project}"

APP="${APP:-webaichat-84c276}"              # Web App (si no existe, se omite el paso 4)
APP_RG="${APP_RG:-AI-103-RG}"
# ------------------------------------------------

step() { echo; echo "==> $*"; }
az extension add --name application-insights --only-show-errors -o none 2>/dev/null || true

step "1. Log Analytics: $WORKSPACE ($LOCATION)"
if az monitor log-analytics workspace show -g "$RG" -n "$WORKSPACE" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az monitor log-analytics workspace create -g "$RG" -n "$WORKSPACE" -l "$LOCATION" --retention-time 30 -o none
fi
WORKSPACE_ID=$(az monitor log-analytics workspace show -g "$RG" -n "$WORKSPACE" --query id -o tsv)

step "2. Application Insights: $APPINSIGHTS"
if az monitor app-insights component show -g "$RG" -a "$APPINSIGHTS" -o none 2>/dev/null; then
  echo "Ya existe, se reutiliza."
else
  az monitor app-insights component create -g "$RG" -a "$APPINSIGHTS" -l "$LOCATION" \
    --kind web --application-type web --workspace "$WORKSPACE_ID" -o none
fi
AI_ID=$(az monitor app-insights component show -g "$RG" -a "$APPINSIGHTS" --query id -o tsv)
AI_CONN=$(az monitor app-insights component show -g "$RG" -a "$APPINSIGHTS" --query connectionString -o tsv)

step "3. Conexión con el proyecto de Foundry: $FOUNDRY_PROJECT"
# Es lo mismo que pulsar "Connect" en el portal de Foundry > Observability > Tracing.
FOUNDRY_ID=$(az cognitiveservices account show -g "$FOUNDRY_RG" -n "$FOUNDRY_RESOURCE" --query id -o tsv)
# El JSON va en una variable (no en un archivo): en Git Bash, az no entiende rutas /tmp.
BODY=$(cat <<JSON
{
  "properties": {
    "category": "AppInsights",
    "target": "$AI_ID",
    "authType": "ApiKey",
    "isSharedToAll": false,
    "credentials": { "key": "$AI_CONN" },
    "metadata": { "ApiType": "Azure", "ResourceId": "$AI_ID" }
  }
}
JSON
)
az rest --method put -o none --headers "Content-Type=application/json" \
  --url "https://management.azure.com$FOUNDRY_ID/projects/$FOUNDRY_PROJECT/connections/$APPINSIGHTS?api-version=2025-06-01" \
  --body "$BODY"
unset BODY
echo "Conectado."

step "4. Web App: $APP"
if az webapp show -g "$APP_RG" -n "$APP" -o none 2>/dev/null; then
  PRINCIPAL_ID=$(az webapp identity show -g "$APP_RG" -n "$APP" --query principalId -o tsv)
  # Leer trazas (vista de rastreo) necesita permiso de lectura sobre App Insights.
  EXISTING=$(az role assignment list --assignee "$PRINCIPAL_ID" --scope "$AI_ID" --role "Monitoring Reader" --query "length(@)" -o tsv)
  if [ "$EXISTING" = "0" ]; then
    az role assignment create --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
      --role "Monitoring Reader" --scope "$AI_ID" -o none
    echo "Rol 'Monitoring Reader' asignado a la identidad de la app."
  else
    echo "La identidad de la app ya tiene 'Monitoring Reader'."
  fi
  # Se pasan explícitas para no depender de que la app pueda leer las conexiones de Foundry.
  az webapp config appsettings set -g "$APP_RG" -n "$APP" -o none --settings \
    APPLICATIONINSIGHTS_CONNECTION_STRING="$AI_CONN" \
    APPLICATIONINSIGHTS_RESOURCE_ID="$AI_ID" \
    TRACING_CAPTURE_CONTENT="true"
  echo "Configuración actualizada (la app se reinicia sola)."
else
  echo "No existe: se omite. Vuelve a ejecutar este script después de crear la Web App."
fi

step "Listo"
echo "Application Insights: $AI_ID"
echo "En local no hace falta tocar .env: la app lo encuentra en la conexión de Foundry."
echo "Las trazas tardan 1-3 minutos en aparecer."
