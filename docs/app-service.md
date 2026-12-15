# Desplegar WebAIChat en Azure App Service

Guía para volver a crear la app en Azure cuando la necesites, y para borrarla después y dejar de pagar.

## Resumen rápido

```bash
az login
bash deploy/appservice-create.sh    # crea todo y despliega (≈ 5–10 min)
bash deploy/appservice-delete.sh    # borra todo lo anterior
```

Los dos scripts están en [deploy/](../deploy/). Ejecútalos desde la **raíz del proyecto** con **Git Bash** (en Windows), o con bash en macOS o Linux. Puedes ejecutar el de creación varias veces: lo que ya existe se reutiliza, y sirve también para volver a desplegar el código.

## Crear Foundry desde cero (opcional)

Si todavía no tienes recurso ni proyecto de Foundry, créalos antes que la Web App:

```bash
bash deploy/foundry-create.sh      # pregunta el nombre del recurso y del proyecto
bash deploy/appservice-create.sh   # Web App + login + Application Insights
```

`foundry-create.sh` crea (o reutiliza) el recurso de Foundry (AIServices con gestión de proyectos), el proyecto, un despliegue del modelo `gpt-5.2`, el rol **Foundry User** para tu usuario y un agente (`webaichat-agent`). Guarda los nombres en `deploy/foundry.env`, y los demás scripts los usan sin que tengas que repetirlos. Al final pregunta si quieres actualizar tu `.env` local.

Opciones (variables al ejecutar): `FOUNDRY_RG`, `FOUNDRY_LOCATION` (por defecto `eastus`), `MODEL_NAME`, `MODEL_VERSION`, `MODEL_CAPACITY` (miles de tokens por minuto, por defecto 50), `MODEL_DEPLOYMENT`, `AGENT_NAME`.

El nombre del recurso debe ser único en todo Azure (es el subdominio `<recurso>.services.ai.azure.com`). Si borraste antes un recurso con ese nombre, Azure lo guarda 48 h en la papelera y no deja reutilizarlo: púrgalo con `az cognitiveservices account purge -g <RG> -n <recurso> -l <región>`.

## Qué se crea

| Recurso | Nombre por defecto | Para qué | ¿Cuesta? |
|---|---|---|---|
| Plan de App Service | `plan-webaichat` (B1, Linux, westus2) | La "máquina" donde corre la app | **Sí, unos 13 USD/mes**, aunque nadie use la app |
| Web App | `webaichat-84c276` | La app en `https://webaichat-84c276.azurewebsites.net` | Incluida en el plan |
| Identidad administrada | (de la Web App) | Para que la app se autentique en Foundry sin claves | No |
| Asignación de rol | **Foundry User** sobre `ai-103-test-project` | Permiso para usar modelos y agentes de Foundry | No |
| Registro de app en Entra ID | `WebAIChat (webaichat-84c276)` | El login con Microsoft | No |

El recurso de Foundry (`ai-103-test-project`), su proyecto, el modelo `gpt-5.2` y el agente `test-webai-agent` **no** los crean ni los borran estos scripts.

## Antes de empezar

1. [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) instalada, y sesión iniciada con `az login`.
2. Python 3.12 (lo usa `deploy/package.py` para armar el zip).
3. Tu cuenta debe tener permisos para:
   - crear recursos en el grupo `AI-103-RG` (rol *Contributor* u *Owner*);
   - asignar roles (rol *Owner* o *User Access Administrator*);
   - crear registros de app en Entra ID.

## Cambiar nombres o valores

Los valores están al inicio de [deploy/appservice-create.sh](../deploy/appservice-create.sh). Puedes editarlos ahí o pasarlos al ejecutar el script:

```bash
APP=webaichat-prueba2 LOCATION=westus3 bash deploy/appservice-create.sh
```

| Variable | Por defecto | Notas |
|---|---|---|
| `RG` | `AI-103-RG` | Grupo de recursos de la app |
| `LOCATION` | `westus2` | Ver [cuota](#problemas-conocidos) |
| `PLAN` / `SKU` | `plan-webaichat` / `B1` | `F1` es gratis pero limitado (60 min de CPU al día) |
| `APP` | `webaichat-84c276` | Debe ser único en todo Azure. Tras borrar una app, su nombre puede tardar un rato en quedar libre |
| `FOUNDRY_RESOURCE`, `FOUNDRY_RG`, `FOUNDRY_PROJECT` | `ai-103-test-project`, `AI-103-RG`, `ai-103-test-project-project` | De aquí se arma el endpoint del proyecto |
| `MODEL_DEPLOYMENT` | `gpt-5.2` | Nombre del despliegue en Foundry |
| `AGENT_NAME` | `test-webai-agent` | Nombre del agente en Foundry |
| `ENABLE_AUTH` | `true` | `false` deja la app pública, sin login (no recomendado) |

Si cambias `APP`, usa el mismo valor al borrar: `APP=webaichat-prueba2 bash deploy/appservice-delete.sh`.

## Qué hace el script de creación, paso a paso

Por si prefieres hacerlo a mano o entender qué pasa. Los comandos completos están en el script.

1. **Plan de App Service** (`az appservice plan create --is-linux --sku B1`). Es el servidor que pagas.
2. **Web App** con Python 3.12 y una **identidad administrada** (`az webapp create --runtime "PYTHON:3.12" --assign-identity "[system]"`). La identidad es una "cuenta" que Azure le da a la app, así que no hace falta guardar claves.
3. **Rol "Foundry User"** para esa identidad, sobre el recurso de Foundry (`az role assignment create`). Sin esto, Foundry responde 401/403.
4. **Configuración de la app**:
   - variables de entorno (las mismas del `.env`, sin secretos): `AZURE_AI_PROJECT_ENDPOINT`, `AZURE_AI_MODEL_DEPLOYMENT`, `AZURE_AI_AGENT_NAME`, `LOG_LEVEL`;
   - `SCM_DO_BUILD_DURING_DEPLOYMENT=true`, para que Azure instale `requirements.txt` al desplegar;
   - comando de arranque: `gunicorn ... --timeout 120 app.main:app` (los agentes pueden tardar más de 30 s);
   - solo HTTPS, TLS 1.2 mínimo y FTP desactivado.
5. **Despliegue del código**: `python deploy/package.py` crea `dist/webaichat.zip` con solo `app/` y `requirements.txt` (nunca `.env` ni `.venv`), y `az webapp deploy --type zip` lo sube.
6. **Login con Microsoft (Easy Auth)**:
   1. crea un registro de app en Entra ID, de un solo inquilino (solo cuentas de tu directorio), con la URL de retorno `https://<APP>.azurewebsites.net/.auth/login/aad/callback`;
   2. instala la extensión `authV2` de la CLI y pasa la autenticación de la app de "v1" a "v2";
   3. crea un secreto, válido por 1 año, y lo entrega directo a App Service (queda en la variable `MICROSOFT_PROVIDER_AUTHENTICATION_SECRET`, sin mostrarse nunca);
   4. activa "redirigir al login si no hay sesión" y **reinicia** la app (sin reiniciar, el login no se aplica).

## Comprobar que funciona

1. Abre `https://<APP>.azurewebsites.net`: debe pedirte iniciar sesión con Microsoft y luego mostrar el chat.
2. En el selector deben aparecer "Modelo: gpt-5.2" y "Agente: test-webai-agent". Manda un mensaje a cada uno.
3. Si algo falla, mira los logs en vivo:
   ```bash
   az webapp log tail -g AI-103-RG -n webaichat-84c276
   ```

Justo después de crear la app, el primer arranque puede tardar 1–2 minutos, y el rol de Foundry puede tardar unos minutos en aplicarse.

## Volver a desplegar después de cambiar el código

Con la app ya creada, basta con:

```bash
python deploy/package.py
az webapp deploy -g AI-103-RG -n webaichat-84c276 --src-path dist/webaichat.zip --type zip
```

(Volver a ejecutar `appservice-create.sh` también funciona, pero además renueva el secreto del login).

## Observabilidad y rastreo

La pestaña **Rastreo** muestra las trazas de cada chat (tiempos, tokens, mensajes) que la app envía a Application Insights. Para activarla:

```bash
bash deploy/appinsights-create.sh
```

El script:

1. crea un área de trabajo de Log Analytics (`log-webaichat`) y un Application Insights (`appi-webaichat`) en `eastus`, junto al recurso de Foundry;
2. conecta Application Insights al proyecto de Foundry (lo mismo que *Observability > Tracing > Connect* en el portal), así las trazas también se ven allí;
3. si la Web App existe, le asigna el rol **Monitoring Reader** sobre Application Insights y le añade `APPLICATIONINSIGHTS_CONNECTION_STRING`, `APPLICATIONINSIGHTS_RESOURCE_ID` y `TRACING_CAPTURE_CONTENT=true`.

`deploy/appservice-create.sh` ya lo ejecuta al final (paso 7), así que al crear o recrear la Web App no hace falta lanzarlo aparte. Para omitirlo: `ENABLE_TRACING=false bash deploy/appservice-create.sh`. Las trazas tardan 1-3 minutos en aparecer.

Coste: Application Insights se paga por GB ingerido; los primeros 5 GB al mes son gratis. `deploy/appservice-delete.sh` lo borra junto con todo lo demás (ver abajo).

## Borrar todo

```bash
bash deploy/appservice-delete.sh
```

Pide que escribas `si` para confirmar. Borra, en este orden:

1. la asignación del rol "Foundry User" (si la app ya no existe, borra la que haya quedado **huérfana**);
2. la Web App;
3. el plan de App Service (**esto es lo que deja de cobrarse**);
4. el registro de la app en Entra ID, con su secreto;
5. la conexión de Application Insights en el proyecto de Foundry, Application Insights (con todas sus trazas) y el área de trabajo de Log Analytics (borrado definitivo).

Para conservar las trazas y borrar solo la app: `KEEP_TRACING=true bash deploy/appservice-delete.sh`.

Detener la app (`az webapp stop`) **no** deja de cobrar: el plan se paga mientras exista.

Si borras desde el portal, borrar la Web App y el plan detiene el gasto, pero quedan el registro en Entra ID y el rol huérfano. Para limpiarlos, ejecuta igualmente `bash deploy/appservice-delete.sh`.

## Problemas conocidos

| Problema | Causa | Solución |
|---|---|---|
| `Operation cannot be completed without additional quota` | Tu suscripción tiene cuota 0 para B1 en esa región (pasó en eastus, eastus2 y centralus) | Usa otra región (`LOCATION=westus2`) o pide más cuota en el portal (*Quotas* > *App Service*) |
| `MissingSubscription` al asignar un rol | Git Bash convierte `/subscriptions/...` en una ruta de Windows | Los scripts ya exportan `MSYS_NO_PATHCONV=1`. Si lo haces a mano, antepónlo al comando |
| `Role 'Azure AI User' doesn't exist` | Microsoft renombró el rol | Usa **Foundry User** |
| `Cannot use auth v2 commands when the app is using auth v1` | Las apps nuevas vienen con auth v1 | `az webapp auth config-version upgrade -g <RG> -n <APP>` |
| El login no aparece tras activarlo | La configuración no se aplica hasta reiniciar | `az webapp restart -g <RG> -n <APP>` |
| La API responde 401 en vez de redirigir | Es lo esperado para llamadas que no vienen de un navegador | Abre la URL en el navegador |
| "Tu sesión expiró" en el chat | La sesión del login caducó | Recarga la página |
| El login deja de funcionar al año | Venció el secreto del registro de app | Vuelve a ejecutar `bash deploy/appservice-create.sh` (crea un secreto nuevo) |
