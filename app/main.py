"""Punto de entrada de WebAIChat.

Rutas:
  GET  /health       -> comprobación de que la app está viva (útil en Azure)
  GET  /api/targets  -> qué destinos (modelo / agente) están configurados
  POST /api/chat     -> envía un mensaje y devuelve la respuesta
  GET  /             -> la página del chat (archivos de app/static)

Ejecutar en local:
  uvicorn app.main:app --reload --port 8000
"""

import logging
from pathlib import Path
from typing import Annotated, Literal

import openai
from azure.core.exceptions import AzureError, ClientAuthenticationError, HttpResponseError
from fastapi import FastAPI, HTTPException
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field, StringConstraints

from app.config import settings
from app.providers import foundry_agent, foundry_model

logging.basicConfig(
    level=settings.log_level,
    format="%(asctime)s %(levelname)s %(name)s: %(message)s",
)
log = logging.getLogger("webaichat")

# Límites para no mandar mensajes enormes a Azure (cada token cuesta dinero).
MAX_MESSAGE_CHARS = 4000
MAX_HISTORY_TURNS = 40

STATIC_DIR = Path(__file__).parent / "static"

app = FastAPI(title="WebAIChat")


# ---------- Modelos de datos (validan automáticamente lo que llega) ----------

# Texto sin espacios al inicio/fin, no vacío y con longitud máxima.
MessageText = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=MAX_MESSAGE_CHARS)
]


class Turn(BaseModel):
    """Un mensaje anterior de la conversación (solo se usa con modelos)."""

    role: Literal["user", "assistant"]
    content: MessageText


class ChatRequest(BaseModel):
    target: Literal["model", "agent"]
    message: MessageText
    history: list[Turn] = Field(default_factory=list, max_length=MAX_HISTORY_TURNS)
    # Solo para agentes. El formato evita que se mande cualquier texto como ID.
    conversation_id: str | None = Field(default=None, pattern=r"^conv_[A-Za-z0-9]+$")


class ChatResponse(BaseModel):
    reply: str
    conversation_id: str | None = None


# ---------- Rutas ----------


@app.get("/health")
def health() -> dict:
    return {"status": "ok"}


@app.get("/api/targets")
def targets() -> dict:
    """Lista los destinos para que el navegador sepa qué opciones mostrar."""
    return {
        "targets": [
            {
                "id": "model",
                "label": f"Modelo: {settings.model_deployment}" if settings.model_enabled else "Modelo",
                "available": settings.model_enabled,
            },
            {
                "id": "agent",
                "label": f"Agente: {settings.agent_name}" if settings.agent_enabled else "Agente",
                "available": settings.agent_enabled,
            },
        ]
    }


# Las rutas son "def" (no "async def") a propósito: los SDKs de Azure que usamos
# son síncronos, y FastAPI ejecuta las rutas "def" en un hilo aparte para que
# una respuesta lenta no bloquee al resto de usuarios.
@app.post("/api/chat", response_model=ChatResponse)
def chat(req: ChatRequest) -> ChatResponse:
    if req.target == "model" and not settings.model_enabled:
        raise HTTPException(503, "El chat con modelos no está configurado en el servidor.")
    if req.target == "agent" and not settings.agent_enabled:
        raise HTTPException(503, "El chat con agentes no está configurado en el servidor.")

    try:
        if req.target == "model":
            history = [turn.model_dump() for turn in req.history]
            reply = foundry_model.chat(history, req.message)
            return ChatResponse(reply=reply)

        reply, conversation_id = foundry_agent.chat(req.message, req.conversation_id)
        return ChatResponse(reply=reply, conversation_id=conversation_id)

    # Traducimos los errores de Azure a mensajes útiles. El detalle técnico
    # va al log del servidor, no al navegador.
    except ClientAuthenticationError:
        log.exception("Error de autenticación con Azure")
        raise HTTPException(
            502,
            "No se pudo autenticar con Azure. En local, ejecuta 'az login'. "
            "En Azure, revisa la Managed Identity y el rol 'Foundry User'.",
        )
    except HttpResponseError as e:
        log.exception("Azure devolvió un error")
        raise HTTPException(502, f"Azure devolvió un error ({e.status_code}). Revisa el log del servidor.")
    # Los agentes usan la librería cliente `openai`, que tiene sus propios errores.
    except openai.APIStatusError as e:
        log.exception("El agente devolvió un error")
        if e.status_code == 404 and req.conversation_id:
            raise HTTPException(502, "La conversación ya no existe. Pulsa 'Nueva conversación'.")
        raise HTTPException(502, f"El agente devolvió un error ({e.status_code}). Revisa el log del servidor.")
    except openai.APIConnectionError:
        log.exception("Error al conectar con el agente")
        raise HTTPException(502, "No se pudo conectar con el agente. Revisa el log del servidor.")
    except AzureError:
        log.exception("Error al conectar con Azure")
        raise HTTPException(502, "No se pudo conectar con Azure. Revisa el log del servidor.")


# La página del chat. Se monta al final para que no tape las rutas /api.
# html=True hace que "/" sirva index.html.
app.mount("/", StaticFiles(directory=STATIC_DIR, html=True), name="static")
