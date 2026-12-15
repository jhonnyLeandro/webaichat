"""Crea (o reutiliza) un agente de Foundry. Lo usa deploy/foundry-create.sh.

La CLI de Azure no tiene comandos para los agentes del portal nuevo, así que
se crean con el mismo SDK que usa la app (azure-ai-projects).

Uso:
    python deploy/create_agent.py <project_endpoint> <agent_name> <model_deployment>
"""

import logging
import sys
import time

from azure.ai.projects import AIProjectClient
from azure.ai.projects.models import PromptAgentDefinition
from azure.core.exceptions import ClientAuthenticationError, HttpResponseError, ResourceNotFoundError
from azure.identity import DefaultAzureCredential

INSTRUCTIONS = "Eres un asistente útil. Responde de forma clara y concisa, en el idioma del usuario."

# Un rol recién asignado puede tardar unos minutos en funcionar.
RETRY_SECONDS = 20
MAX_WAIT_SECONDS = 600

logging.disable(logging.WARNING)  # sin el ruido de los logs del SDK


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__)
        return 2
    endpoint, agent_name, model = sys.argv[1:]
    project = AIProjectClient(endpoint=endpoint, credential=DefaultAzureCredential())

    waited = 0
    while True:
        try:
            try:
                agent = project.agents.get(agent_name=agent_name)
                print(f"Ya existe, se reutiliza (versión {agent.versions.latest.version}).")
                return 0
            except ResourceNotFoundError:
                pass
            version = project.agents.create_version(
                agent_name=agent_name,
                definition=PromptAgentDefinition(model=model, instructions=INSTRUCTIONS),
                description="Agente de WebAIChat creado por deploy/foundry-create.sh",
            )
            print(f"Agente creado: {agent_name} (versión {version.version}, modelo {model}).")
            return 0
        except (ClientAuthenticationError, HttpResponseError) as e:
            status = getattr(e, "status_code", None)
            if status not in (401, 403) or waited >= MAX_WAIT_SECONDS:
                print(f"Error al crear el agente: {e.message if hasattr(e, 'message') else e}", file=sys.stderr)
                return 1
            print(f"Sin permiso todavía ({status}); el rol se está propagando. Reintento en {RETRY_SECONDS} s…")
            time.sleep(RETRY_SECONDS)
            waited += RETRY_SECONDS


if __name__ == "__main__":
    sys.exit(main())
