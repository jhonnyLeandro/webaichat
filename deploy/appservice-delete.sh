#!/usr/bin/env bash
# Borra todo lo que crean deploy/appservice-create.sh y deploy/appinsights-create.sh,
# para dejar de pagar. NO toca el recurso de Foundry, su proyecto, modelos ni agentes
# (solo quita del proyecto la conexión con Application Insights).
#
# Uso, desde la raíz del proyecto:
#     bash deploy/appservice-delete.sh          # pide confirmación
#     bash deploy/appservice-delete.sh --yes    # sin preguntar
#     KEEP_TRACING=true bash deploy/appservice-delete.sh   # conserva App Insights y sus trazas
set -euo pipefail
export MSYS_NO_PATHCONV=1   # ver explicación en appservice-create.sh

# Nombres de Foundry guardados por deploy/foundry-create.sh (si se ejecutó).
FOUNDRY_ENV="$(dirname "$0")/foundry.env"
[ -f "$FOUNDRY_ENV" ] && . "$FOUNDRY_ENV"

# Los mismos valores que en appservice-create.sh
RG="${RG:-AI-103-RG}"
PLAN="${PLAN:-plan-webaichat}"
APP="${APP:-webaichat-84c276}"
FOUNDRY_RESOURCE="${FOUNDRY_RESOURCE:-ai-103-test-project}"
FOUNDRY_RG="${FOUNDRY_RG:-AI-103-RG}"
FOUNDRY_PROJECT="${FOUNDRY_PROJECT:-ai-103-test-project-project}"
# Los mismos valores que en appinsights-create.sh
WORKSPACE="${WORKSPACE:-log-webaichat}"
APPINSIGHTS="${APPINSIGHTS:-appi-webaichat}"
KEEP_TRACING="${KEEP_TRACING:-false}"
AUTH_APP_NAME="WebAIChat ($APP)"

echo "Se borrará:"
echo "  - Web App:            $APP"
echo "  - Plan:               $PLAN"
echo "  - Rol 'Foundry User' de la app sobre $FOUNDRY_RESOURCE"
echo "  - Registro en Entra:  $AUTH_APP_NAME"
if [ "$KEEP_TRACING" != "true" ]; then
  echo "  - Conexión de Foundry: $APPINSIGHTS (en $FOUNDRY_PROJECT)"
  echo "  - App Insights:       $APPINSIGHTS (con todas sus trazas)"
  echo "  - Log Analytics:      $WORKSPACE (borrado definitivo)"
fi
if [ "${1:-}" != "--yes" ]; then
  read -r -p "¿Continuar? (escribe 'si'): " ANSWER
  [ "$ANSWER" = "si" ] || { echo "Cancelado."; exit 1; }
fi

# 1. Primero la asignación de rol: si se borra antes la app, queda "huérfana"
#    (aparece como "Identity not found" en el portal).
FOUNDRY_ID=$(az cognitiveservices account show -g "$FOUNDRY_RG" -n "$FOUNDRY_RESOURCE" --query id -o tsv)
PRINCIPAL_ID=$(az webapp identity show -g "$RG" -n "$APP" --query principalId -o tsv 2>/dev/null || true)
AI_ID=$(az resource show -g "$RG" -n "$APPINSIGHTS" --resource-type microsoft.insights/components --query id -o tsv 2>/dev/null || true)
if [ -n "$PRINCIPAL_ID" ]; then
  az role assignment delete --assignee "$PRINCIPAL_ID" --scope "$FOUNDRY_ID" --role "Foundry User" -o none \
    && echo "Rol 'Foundry User' eliminado."
  # El rol de lectura de trazas (si se conserva App Insights, también hay que quitarlo).
  if [ -n "$AI_ID" ]; then
    az role assignment delete --assignee "$PRINCIPAL_ID" --scope "$AI_ID" --role "Monitoring Reader" -o none \
      && echo "Rol 'Monitoring Reader' eliminado."
  fi
else
  # La app ya no existe (p. ej. se borró desde el portal). Su asignación de rol
  # queda huérfana: sin nombre de principal. Se borran solo las de "Foundry User"
  # sobre este recurso que estén en ese estado.
  ORPHANS=$(az role assignment list --scope "$FOUNDRY_ID" --role "Foundry User" \
    --query "[?principalType=='ServicePrincipal' && (principalName==null || principalName=='')].id" -o tsv)
  for ID in $ORPHANS; do
    az role assignment delete --ids "$ID" -o none && echo "Rol huérfano eliminado: $ID"
  done
fi

# 2. La Web App y después el plan (el plan es lo que se cobra).
if az webapp show -g "$RG" -n "$APP" -o none 2>/dev/null; then
  az webapp delete -g "$RG" -n "$APP" && echo "Web App eliminada."
fi
if az appservice plan show -g "$RG" -n "$PLAN" -o none 2>/dev/null; then
  az appservice plan delete -g "$RG" -n "$PLAN" --yes && echo "Plan eliminado."
fi

# 3. El registro de la app en Entra ID (con su secreto).
APPID=$(az ad app list --display-name "$AUTH_APP_NAME" --query "[0].appId" -o tsv)
if [ -n "$APPID" ]; then
  az ad app delete --id "$APPID" && echo "Registro de app en Entra eliminado."
fi

# 4. Observabilidad: conexión en Foundry, App Insights y Log Analytics.
if [ "$KEEP_TRACING" != "true" ]; then
  # Primero la conexión, para que Foundry no apunte a un recurso que ya no existe.
  CONN_URL="https://management.azure.com$FOUNDRY_ID/projects/$FOUNDRY_PROJECT/connections/$APPINSIGHTS?api-version=2025-06-01"
  if az rest --method get --url "$CONN_URL" -o none 2>/dev/null; then
    az rest --method delete --url "$CONN_URL" -o none && echo "Conexión de Foundry eliminada."
  fi
  if [ -n "$AI_ID" ]; then
    az resource delete --ids "$AI_ID" -o none && echo "Application Insights eliminado."
  fi
  if az monitor log-analytics workspace show -g "$RG" -n "$WORKSPACE" -o none 2>/dev/null; then
    # --force: borrado definitivo (sin él queda 14 días en papelera y conserva el nombre ocupado).
    az monitor log-analytics workspace delete -g "$RG" -n "$WORKSPACE" --force --yes -o none \
      && echo "Log Analytics eliminado."
  fi
fi

echo "Listo. Para volver a crearlo: bash deploy/appservice-create.sh"
