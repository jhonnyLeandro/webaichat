"""Chat con un modelo desplegado en Azure AI Foundry.

Un modelo no guarda memoria entre llamadas: en cada petición le enviamos
la conversación completa (historial + mensaje nuevo). El historial lo guarda
el navegador y lo manda en cada petición.
"""

from functools import lru_cache

from azure.ai.inference import ChatCompletionsClient
from azure.ai.inference.models import AssistantMessage, SystemMessage, UserMessage

from app.config import settings
from app.credential import get_credential

# Instrucciones fijas que el modelo recibe al inicio de cada conversación.
SYSTEM_PROMPT = "Eres un asistente útil. Responde de forma clara y concisa, en el idioma del usuario."

# "Scope" del token de Entra ID que pide el endpoint de modelos de Foundry.
_TOKEN_SCOPE = "https://cognitiveservices.azure.com/.default"


@lru_cache(maxsize=1)
def _client() -> ChatCompletionsClient:
    # Se crea la primera vez que se usa y luego se reutiliza.
    return ChatCompletionsClient(
        endpoint=settings.inference_endpoint,
        credential=get_credential(),
        credential_scopes=[_TOKEN_SCOPE],
    )


def chat(history: list[dict], message: str) -> str:
    """Envía la conversación al modelo y devuelve el texto de la respuesta.

    history: lista de {"role": "user" | "assistant", "content": "..."}
    message: el mensaje nuevo del usuario
    """
    messages = [SystemMessage(content=SYSTEM_PROMPT)]
    for turn in history:
        if turn["role"] == "user":
            messages.append(UserMessage(content=turn["content"]))
        else:
            messages.append(AssistantMessage(content=turn["content"]))
    messages.append(UserMessage(content=message))

    # "model" es el nombre del DESPLIEGUE en Foundry.
    response = _client().complete(messages=messages, model=settings.model_deployment)
    return response.choices[0].message.content or ""
