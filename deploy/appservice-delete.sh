#!/usr/bin/env bash
# Borra todo lo que crea deploy/appservice-create.sh, para dejar de pagar.
# NO toca el recurso de Foundry, su proyecto, modelos ni agentes.
#
# Uso, desde la raíz del proyecto:
#     bash deploy/appservice-delete.sh          # pide confirmación
#     bash deploy/appservice-delete.sh --yes    # sin preguntar
set -euo pipefail
export MSYS_NO_PATHCONV=1   # ver explicación en appservice-create.sh

# Los mismos valores que en appservice-create.sh
RG="${RG:-AI-103-RG}"
PLAN="${PLAN:-plan-webaichat}"
APP="${APP:-webaichat-84c276}"
FOUNDRY_RESOURCE="${FOUNDRY_RESOURCE:-ai-103-test-project}"
FOUNDRY_RG="${FOUNDRY_RG:-AI-103-RG}"
AUTH_APP_NAME="WebAIChat ($APP)"

echo "Se borrará:"
echo "  - Web App:            $APP"
echo "  - Plan:               $PLAN"
echo "  - Rol 'Foundry User' de la app sobre $FOUNDRY_RESOURCE"
echo "  - Registro en Entra:  $AUTH_APP_NAME"
if [ "${1:-}" != "--yes" ]; then
  read -r -p "¿Continuar? (escribe 'si'): " ANSWER
  [ "$ANSWER" = "si" ] || { echo "Cancelado."; exit 1; }
fi

# 1. Primero la asignación de rol: si se borra antes la app, queda "huérfana"
#    (aparece como "Identity not found" en el portal).
FOUNDRY_ID=$(az cognitiveservices account show -g "$FOUNDRY_RG" -n "$FOUNDRY_RESOURCE" --query id -o tsv)
PRINCIPAL_ID=$(az webapp identity show -g "$RG" -n "$APP" --query principalId -o tsv 2>/dev/null || true)
if [ -n "$PRINCIPAL_ID" ]; then
  az role assignment delete --assignee "$PRINCIPAL_ID" --scope "$FOUNDRY_ID" --role "Foundry User" -o none \
    && echo "Rol eliminado."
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

echo "Listo. Para volver a crearlo: bash deploy/appservice-create.sh"
