"""Chat con un agente de Azure AI Foundry (agentes del portal nuevo).

Los agentes del portal nuevo de Foundry se identifican por su NOMBRE y se
llaman con la "Responses API" del proyecto. A diferencia de un modelo, la
conversación se guarda en Azure:

  1. Crear una "conversation" (solo en el primer mensaje).
  2. Enviar el mensaje con responses.create, indicando la conversación y el
     agente. El agente lee la conversación completa, usa sus herramientas si
     las tiene, y su respuesta queda guardada en la misma conversación.

El navegador guarda el conversation_id y lo manda en los siguientes mensajes
para continuar la misma conversación.

Nota: get_openai_client() devuelve un cliente de la librería `openai`, pero
apuntando a TU proyecto de Foundry y autenticado con tu credencial de Azure.
Es solo la librería cliente: no se usa ningún servicio de OpenAI.
"""

from functools import lru_cache

from azure.ai.projects import AIProjectClient
from openai import OpenAI

from app.config import settings
from app.credential import get_credential


@lru_cache(maxsize=1)
def _client() -> OpenAI:
    project = AIProjectClient(endpoint=settings.project_endpoint, credential=get_credential())
    return project.get_openai_client()


def chat(message: str, conversation_id: str | None = None) -> tuple[str, str]:
    """Envía un mensaje al agente. Devuelve (respuesta, conversation_id)."""
    client = _client()

    # 1. Primer mensaje: crear una conversación nueva.
    if conversation_id is None:
        conversation_id = client.conversations.create().id

    # 2. Enviar el mensaje al agente dentro de la conversación.
    #    "agent_reference" le dice a Foundry qué agente debe responder.
    response = client.responses.create(
        conversation=conversation_id,
        input=message,
        extra_body={"agent_reference": {"name": settings.agent_name, "type": "agent_reference"}},
    )
    return response.output_text or "", conversation_id
