# WebAIChat

A basic web chat app for talking to AI models and agents hosted on **Azure AI Foundry**. It can run on an **Azure Virtual Machine** or on **Azure App Service**.

---

## Table of contents

- [Introduction](#introduction)
- [Features](#features)
- [Architecture](#architecture)
- [Tech stack](#tech-stack)
- [Project structure](#project-structure)
- [Prerequisites](#prerequisites)
- [Configuration](#configuration)
- [Running locally](#running-locally)
- [Deploying to Azure](#deploying-to-azure)
  - [Option A: Azure App Service](#option-a-azure-app-service)
  - [Option B: Azure Virtual Machine](#option-b-azure-virtual-machine)
- [Observability and tracing](#observability-and-tracing)
- [Authentication and permissions](#authentication-and-permissions)
- [Security notes](#security-notes)
- [Troubleshooting](#troubleshooting)
- [Roadmap](#roadmap)
- [License](#license)

---

## Introduction

WebAIChat is a simple chat interface in the browser. The browser sends messages to a backend, and the backend passes them to one of these targets:

- **Foundry models:** models deployed in your Azure AI Foundry resource (from the Foundry model catalog), called through the Foundry model inference API.
- **Foundry agents:** agents built in the Foundry portal (with instructions, tools and knowledge), referenced by name and called through the project's Responses API.

The browser never talks to Azure directly. All credentials and endpoints stay on the server.

> **Scope:** for now the app only uses Azure AI Foundry. It does not use a separate Azure OpenAI resource or the OpenAI API.

## Features

- Chat UI with a running conversation history
- Choose a target: a Foundry model deployment or a Foundry agent
- Multi-turn conversations (models get the chat history; agents keep a conversation stored in Foundry)
- **Tracing view:** a second tab that shows each chat's trace (spans, duration, tokens, messages) from Application Insights, for the model or agent picked in the same selector
- Streaming responses *(planned)*
- Configured with environment variables, so the same build runs locally, on a VM or on App Service
- Uses Managed Identity in Azure, so no API keys are needed in production

## Architecture

```
┌──────────────┐   HTTPS    ┌──────────────────────┐        ┌──────────────────────────┐
│   Browser    │ ─────────▶ │  WebAIChat backend   │ ─────▶ │ Azure AI Foundry         │
│  (chat UI)   │ ◀───────── │  (API + static UI)   │        │  ├─ Model deployment(s)  │
└──────────────┘            │                      │        │  └─ Project              │
                            │  DefaultAzure-       │        │      └─ Agent(s)         │
                            │  Credential          │        │                          │
                            └──────────────────────┘        └──────────────────────────┘
                                     │
                     Managed Identity (Azure) / az login (local)
```

- **Frontend:** static HTML, CSS and JS served by the backend.
- **Backend:** a small REST API (`/api/chat`, `/api/targets`, `/health`) that forwards each request to the selected model or agent.
- **Auth to Azure:** `DefaultAzureCredential`. It uses your `az login` session on your machine and the resource's Managed Identity in Azure.

## Tech stack

> This is the planned stack. Update this section if it changes.

| Layer    | Technology |
|----------|------------|
| Backend  | Python 3.12, FastAPI, Uvicorn/Gunicorn |
| Azure SDKs | `azure-ai-inference` (Foundry models), `azure-ai-projects` (Foundry agents; it uses the `openai` client library pointed at your Foundry project), `azure-identity` |
| Frontend | HTML, CSS, vanilla JavaScript |
| Hosting  | Azure App Service (Linux) or an Azure VM (Ubuntu + Nginx + systemd) |

## Project structure

```
webaichat/
├── app/
│   ├── main.py              # FastAPI entry point, routes, static files
│   ├── config.py            # Reads environment variables
│   ├── credential.py        # Shared DefaultAzureCredential
│   ├── tracing.py           # Sends traces to Application Insights (Foundry instrumentors)
│   ├── traces.py            # Reads traces back from Application Insights (KQL)
│   ├── providers/
│   │   ├── foundry_model.py # Foundry model chat client
│   │   └── foundry_agent.py # Foundry agent client (conversations, Responses API)
│   └── static/
│       ├── index.html
│       ├── styles.css
│       ├── chat.js
│       └── traces.js        # Tracing view
├── deploy/
│   ├── appservice-create.sh # Creates/updates everything on App Service
│   ├── appservice-delete.sh # Deletes everything on App Service
│   ├── appinsights-create.sh # Creates Application Insights and connects it to Foundry
│   ├── foundry-create.sh    # Creates the Foundry resource, project, model deployment and agent
│   ├── create_agent.py      # Helper for foundry-create.sh (creates the agent with the SDK)
│   ├── package.py           # Builds dist/webaichat.zip for App Service
│   ├── webaichat.service    # systemd unit (VM)
│   └── nginx.conf           # Nginx reverse proxy (VM)
├── docs/
│   └── app-service.md       # App Service walkthrough (Spanish)
├── requirements.txt
├── .env.example
├── .gitignore
├── LICENSE
└── readme.md
```

## Prerequisites

- An Azure subscription
- An **Azure AI Foundry** resource and project, with:
  - at least one model deployment (for chatting with models), and/or
  - at least one agent (for chatting with agents)
- [Python 3.12](https://www.python.org/downloads/) (tested with 3.12.9)
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`az`)
- Git

## Configuration

All settings come from environment variables. For local development, copy `.env.example` to `.env` and fill in the values.

| Variable | Required | Description | Example |
|----------|----------|-------------|---------|
| `AZURE_AI_PROJECT_ENDPOINT` | Yes | Foundry project endpoint (project Overview page) | `https://my-foundry.services.ai.azure.com/api/projects/my-project` |
| `AZURE_AI_MODEL_DEPLOYMENT` | For models | Deployment name in Foundry (not the model name) | `my-chat-model` |
| `AZURE_AI_INFERENCE_ENDPOINT` | Optional | Model inference endpoint. If not set, it is built from the project endpoint's host | `https://my-foundry.services.ai.azure.com/models` |
| `AZURE_AI_AGENT_NAME` | For agents | Agent **name** in the Foundry portal (not its ID) | `my-agent` |
| `AZURE_CLIENT_ID` | Optional | Client ID of a **user-assigned** managed identity | `00000000-0000-...` |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` | Optional | Where traces are sent. If not set, the app uses the Application Insights connected to the Foundry project | `InstrumentationKey=...;IngestionEndpoint=...` |
| `APPLICATIONINSIGHTS_RESOURCE_ID` | Optional | Application Insights resource read by the tracing view. Same fallback as above | `/subscriptions/.../components/appi-webaichat` |
| `TRACING_CAPTURE_CONTENT` | Optional | Store message text in traces (default `false`) | `true` |
| `TRACING_ENABLED` | Optional | Set to `false` to stop sending traces (default `true`) | `false` |
| `APP_PORT` | Optional | Port the app listens on (default `8000`) | `8000` |
| `LOG_LEVEL` | Optional | `debug`, `info`, `warning` | `info` |

> Never commit `.env`. It is listed in `.gitignore`.

## Running locally

```bash
# 1. Clone and enter the project
git clone <repo-url> webaichat
cd webaichat

# 2. Create a virtual environment with Python 3.12
# Windows (PowerShell)
py -3.12 -m venv .venv
.venv\Scripts\Activate.ps1
# macOS / Linux
python3.12 -m venv .venv
source .venv/bin/activate

# 3. Install dependencies
pip install -r requirements.txt

# 4. Configure
cp .env.example .env    # then edit .env (configure models, agents, or both)

# 5. Sign in to Azure (DefaultAzureCredential uses this session)
az login

# 6. Run
uvicorn app.main:app --reload --port 8000
```

Open <http://localhost:8000>. The target list shows only what you configured in `.env`; the rest appears as "no configurado".

The API routes are:

| Route | Description |
|-------|-------------|
| `GET /health` | Health check, returns `{"status": "ok"}` |
| `GET /api/targets` | Which targets (model, agent) are configured |
| `POST /api/chat` | Sends a message. Body: `{"target": "model" \| "agent", "message": "...", "history": [...], "conversation_id": "..."}` |

FastAPI also serves interactive API docs at <http://localhost:8000/docs>.

Your own Azure account needs the roles listed under [Authentication and permissions](#authentication-and-permissions).

## Deploying to Azure

Both options use a **Managed Identity** to reach Azure AI Foundry, so no secrets are stored on the server.

### Option A: Azure App Service

This is the simplest option. Azure handles TLS, scaling and OS patching.

> **Shortcut:** [deploy/appservice-create.sh](deploy/appservice-create.sh) runs all the steps below, and [deploy/appservice-delete.sh](deploy/appservice-delete.sh) removes everything again. See [docs/app-service.md](docs/app-service.md) (in Spanish) for a full walkthrough, costs and known problems.

These are the manual steps:

**1. Create the plan and the web app** (Linux, Python 3.12, system-assigned managed identity):

```bash
RG=<resource-group>            # e.g. the same group as your Foundry resource
APP=webaichat-<unique-suffix>  # must be globally unique
PLAN=plan-webaichat
LOCATION=westus2

az appservice plan create -g $RG -n $PLAN --is-linux --sku B1 -l $LOCATION
az webapp create -g $RG -p $PLAN -n $APP --runtime "PYTHON:3.12" --assign-identity "[system]"
```

> **Quota:** new subscriptions often have a quota of 0 for B1 in some regions (error *"Operation cannot be completed without additional quota"*). Try another region, or request more quota in the portal. The web app does not need to be in the same region as Foundry.

**2. Give the web app's identity access to Foundry** (see [Authentication and permissions](#authentication-and-permissions)):

```bash
PRINCIPAL_ID=$(az webapp identity show -g $RG -n $APP --query principalId -o tsv)
FOUNDRY_ID=$(az cognitiveservices account show -g $RG -n <foundry-resource> --query id -o tsv)

az role assignment create --assignee-object-id $PRINCIPAL_ID --assignee-principal-type ServicePrincipal \
  --role "Foundry User" --scope $FOUNDRY_ID
```

> In **Git Bash** on Windows, prefix commands that take an Azure resource ID with `MSYS_NO_PATHCONV=1`. Otherwise Git Bash turns `/subscriptions/...` into a Windows path and Azure answers *MissingSubscription*.

**3. Configure the app:**

```bash
az webapp config appsettings set -g $RG -n $APP --settings \
  AZURE_AI_PROJECT_ENDPOINT="https://<foundry-resource>.services.ai.azure.com/api/projects/<project>" \
  AZURE_AI_MODEL_DEPLOYMENT="<deployment-name>" \
  AZURE_AI_AGENT_NAME="<agent-name>" \
  LOG_LEVEL="info" \
  SCM_DO_BUILD_DURING_DEPLOYMENT="true" \
  WEBSITES_PORT="8000"

az webapp config set -g $RG -n $APP --min-tls-version 1.2 --ftps-state Disabled \
  --startup-file "gunicorn -w 2 -k uvicorn.workers.UvicornWorker --timeout 120 -b 0.0.0.0:8000 app.main:app"

az webapp update -g $RG -n $APP --https-only true
```

**4. Deploy the code.** [deploy/package.py](deploy/package.py) builds `dist/webaichat.zip` with only `app/` and `requirements.txt` (never `.env` or `.venv`). App Service installs the dependencies during deployment.

```bash
python deploy/package.py
az webapp deploy -g $RG -n $APP --src-path dist/webaichat.zip --type zip --track-status true
```

Run the same two commands every time you change the code.

**5. Require sign-in with Microsoft Entra ID (Easy Auth).** Without this, anyone with the URL can use your model and agent at your cost. No code changes are needed: App Service checks the login before the request reaches the app.

```bash
TENANT=$(az account show --query tenantId -o tsv)

# Register the app in Entra ID (single tenant: only accounts in your directory)
APPID=$(az ad app create --display-name "WebAIChat ($APP)" --sign-in-audience AzureADMyOrg \
  --web-redirect-uris "https://$APP.azurewebsites.net/.auth/login/aad/callback" \
  --enable-id-token-issuance true --query appId -o tsv)
az ad sp create --id $APPID

# The auth commands need the authV2 extension, and a new app must be upgraded to auth v2
az extension add --name authV2
az webapp auth config-version upgrade -g $RG -n $APP

# Create a client secret and hand it straight to App Service (stored as an app setting)
SECRET=$(az ad app credential reset --id $APPID --display-name easyauth --years 1 --query password -o tsv)
az webapp auth microsoft update -g $RG -n $APP --client-id $APPID --client-secret "$SECRET" \
  --issuer "https://login.microsoftonline.com/$TENANT/v2.0" --yes
unset SECRET

az webapp auth update -g $RG -n $APP --enabled true \
  --action RedirectToLoginPage --redirect-provider azureactivedirectory
az webapp restart -g $RG -n $APP
```

After this, browsers are sent to the Microsoft login page and direct API calls without a session get `401`. The client secret expires after one year: run the `credential reset` and `auth microsoft update` lines again to renew it.

**Logs:**

```bash
az webapp log tail -g $RG -n $APP
```

### Option B: Azure Virtual Machine

Choose this option if you need full control of the OS or network.

**1. Create the VM** (Ubuntu 24.04, which includes Python 3.12; size B2s or larger) with a system-assigned managed identity:

```bash
az vm create -g $RG -n vm-webaichat --image Ubuntu2404 --size Standard_B2s \
  --admin-username azureuser --generate-ssh-keys --assign-identity
az vm open-port -g $RG -n vm-webaichat --port 80  --priority 1010
az vm open-port -g $RG -n vm-webaichat --port 443 --priority 1020
```

> Limit SSH (port 22) to your own IP in the Network Security Group, or use Azure Bastion.

**2. Install the app on the VM:**

```bash
sudo apt update && sudo apt install -y python3.12 python3.12-venv nginx git
sudo mkdir -p /opt/webaichat && sudo chown $USER /opt/webaichat
git clone <repo-url> /opt/webaichat
cd /opt/webaichat
python3.12 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
sudo cp .env.example /etc/webaichat.env    # then edit it: sudo nano /etc/webaichat.env
sudo chmod 600 /etc/webaichat.env
```

**3. Run it as a systemd service.** The unit file is in [deploy/webaichat.service](deploy/webaichat.service). It runs Gunicorn on `127.0.0.1:8000` with a 120-second timeout, because agent runs can be slow.

```bash
sudo cp deploy/webaichat.service /etc/systemd/system/webaichat.service
sudo systemctl daemon-reload
sudo systemctl enable --now webaichat
sudo systemctl status webaichat
```

**4. Put Nginx in front as a reverse proxy.** The config is in [deploy/nginx.conf](deploy/nginx.conf). Copy it, then change `server_name` to your domain:

```bash
sudo cp deploy/nginx.conf /etc/nginx/sites-available/webaichat
sudo nano /etc/nginx/sites-available/webaichat    # set server_name
sudo ln -s /etc/nginx/sites-available/webaichat /etc/nginx/sites-enabled/
sudo rm /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

**5. Add HTTPS** with Let's Encrypt (this needs a DNS name that points to the VM):

```bash
sudo apt install -y certbot python3-certbot-nginx
sudo certbot --nginx -d your-domain.com
```

**6.** [Assign the roles](#authentication-and-permissions) to the VM's managed identity.

To update the app later:

```bash
cd /opt/webaichat && git pull && source .venv/bin/activate && pip install -r requirements.txt
sudo systemctl restart webaichat
```

## Observability and tracing

Every `/api/chat` call produces a trace that goes to **Application Insights**, using Foundry's own tracing tools and the OpenTelemetry GenAI conventions (`gen_ai.*` attributes: model, agent, tokens, messages):

| What is traced | Instrumentor |
|----------------|--------------|
| HTTP request `POST /api/chat` | OpenTelemetry FastAPI instrumentation |
| `webaichat.chat` span (target, conversation) | The app itself (`app/main.py`) |
| Model calls | `AIInferenceInstrumentor` (`azure-ai-inference`) |
| Agent calls (Responses API, conversations) | `AIProjectInstrumentor` (`azure-ai-projects`) |

The **Rastreo** tab reads those traces back with KQL (`azure-monitor-query`) and shows them as a tree with a timeline. The same selector picks whether you see model or agent traces. Because the Application Insights resource is connected to the Foundry project, the same traces also show in the Foundry portal (**Observability > Tracing**).

Set it up once:

```bash
bash deploy/appinsights-create.sh
```

It creates a Log Analytics workspace and an Application Insights resource, connects them to the Foundry project, and, if the web app exists, gives it read access and the app settings. Locally nothing else is needed: the app finds Application Insights through the Foundry project connection.

> New traces take **1-3 minutes** to show up. With `TRACING_CAPTURE_CONTENT=true` the user's and model's messages are stored in Application Insights: do not turn it on if chats may hold sensitive data.

## Authentication and permissions

The app uses `DefaultAzureCredential`, which picks a credential automatically:

| Environment | Credential used |
|-------------|-----------------|
| Local machine | Your `az login` session |
| App Service | The web app's managed identity |
| Azure VM | The VM's managed identity |

Give that identity (or your user account, for local development) this role:

| Resource | Role | Needed for |
|----------|------|------------|
| Azure AI Foundry resource | **Foundry User** (previously called *Azure AI User*) | Chat with Foundry model deployments and run Foundry agents |
| Application Insights resource | **Monitoring Reader** | Read traces in the tracing view (`deploy/appinsights-create.sh` assigns it to the web app) |

Assign it on the Foundry **resource** so it also applies to the projects inside it.

Example:

```bash
PRINCIPAL_ID=$(az webapp identity show -g $RG -n $APP --query principalId -o tsv)
# For a VM: az vm identity show -g $RG -n vm-webaichat --query principalId -o tsv

az role assignment create --assignee-object-id $PRINCIPAL_ID --assignee-principal-type ServicePrincipal \
  --role "Foundry User" \
  --scope <foundry-resource-id>
```

> A new role assignment can take a few minutes to start working.

## Security notes

- **Keep credentials on the server.** The browser only calls the backend.
- **Prefer managed identity over API keys.** If you must use keys, keep them in **Azure Key Vault** and reference them from App Service settings, or load them from the VM's identity. Do not put keys in the repo.
- **Protect the app.** A public chat endpoint can run up Azure costs. Use Easy Auth or Entra ID sign-in, an IP allow-list, or a private endpoint.
- **Rate-limit `/api/chat`** and cap the message length.
- **Turn on content filtering** in Azure AI Foundry, and review it.
- **Do not log full prompts or responses** in production unless you have a clear reason and a retention policy.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `401` / `403` from Azure | Role missing or not active yet | Check the role assignments and wait a few minutes |
| `DefaultAzureCredential failed to retrieve a token` | Not signed in locally, or managed identity turned off | Run `az login`, or turn on the identity on the App Service or VM |
| `DeploymentNotFound` / unknown model | Wrong `AZURE_AI_MODEL_DEPLOYMENT` or inference endpoint | Use the **deployment** name from Foundry, not the model name |
| Agent not found | Wrong `AZURE_AI_AGENT_NAME` or project endpoint | Copy the agent name and project endpoint from the Foundry portal |
| `Invalid 'assistant_id'` or `asst_` expected | Using an agent ID instead of its name | Set `AZURE_AI_AGENT_NAME` to the agent's **name** |
| App Service shows the default page | Wrong startup command or port | Check the startup command and `WEBSITES_PORT` |
| `502 Bad Gateway` on the VM | Service not running | `sudo journalctl -u webaichat -f` |
| Tracing tab says it is not configured | No Application Insights connected to the Foundry project | Run `bash deploy/appinsights-create.sh`, or set `APPLICATIONINSIGHTS_RESOURCE_ID` |
| Tracing tab: no permission | Identity cannot read Application Insights | Assign **Monitoring Reader** on the Application Insights resource |
| Tracing tab is empty after a chat | Ingestion delay | Wait 1-3 minutes and press *Actualizar* |
| Long agent replies time out | Proxy timeout too short | Raise `proxy_read_timeout` (Nginx) or the Gunicorn `--timeout` |

## Roadmap

- [ ] Streaming responses (SSE)
- [ ] Choose among several agents and models in the UI
- [ ] Sign-in with Microsoft Entra ID
- [ ] Saved conversation history (Cosmos DB or Azure SQL)
- [ ] File upload for agents with file search
- [ ] CI/CD with GitHub Actions to App Service
- [ ] Infrastructure as code (Bicep)
- [x] Application Insights telemetry and tracing view

## License

This project is released under the [MIT License](LICENSE). You can use, copy, modify and distribute it for free, including for commercial use, as long as you keep the copyright and license notice. The software comes with no warranty.
