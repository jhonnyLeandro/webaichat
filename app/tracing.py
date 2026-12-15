"""Observabilidad: envía trazas de cada chat a Application Insights.

Qué es una traza: el "recorrido" de una petición. Se compone de "spans"
(tramos con inicio, duración y atributos) que forman un árbol:

  POST /api/chat                     <- la petición HTTP (FastAPI)
  └─ webaichat.chat                  <- nuestro span: modelo o agente
     ├─ chat gpt-5.2                 <- llamada al modelo (Foundry)
     └─ invoke_agent mi-agente       <- llamada al agente (Foundry)

Usamos las herramientas de tracing de Foundry, que siguen las convenciones
"GenAI" de OpenTelemetry (atributos gen_ai.*: modelo, tokens, mensajes...):
  - AIInferenceInstrumentor (azure-ai-inference): llamadas a modelos.
  - AIProjectInstrumentor  (azure-ai-projects):  llamadas a agentes.

configure_azure_monitor() envía todo a Application Insights. Si ese mismo
App Insights está conectado al proyecto de Foundry, las trazas también se
ven en el portal de Foundry (Observability > Tracing).

El destino se busca así:
  1. APPLICATIONINSIGHTS_CONNECTION_STRING, si está definida.
  2. Si no, la conexión de App Insights del proyecto de Foundry.
"""

import logging
import os
from functools import lru_cache

from fastapi import FastAPI
from opentelemetry import trace

from app.config import settings
from app.credential import get_credential

log = logging.getLogger("webaichat")

# Nombre de nuestro span. La vista de rastreo lo usa para encontrar los chats.
CHAT_SPAN_NAME = "webaichat.chat"

# Solo trazamos /api/chat. El resto (página, /health, /api/traces...) sería ruido
# y costaría dinero. Es una expresión regular: "todo lo que NO contenga /api/chat".
_EXCLUDED_URLS = r"^(?!.*/api/chat).*$"

# El tracer crea nuestros propios spans. Si el tracing está apagado,
# OpenTelemetry devuelve un tracer que no hace nada, así que es seguro usarlo siempre.
tracer = trace.get_tracer("webaichat")

_active = False


def is_active() -> bool:
    """True si las trazas se están enviando a Application Insights."""
    return _active


@lru_cache(maxsize=1)
def _foundry_appinsights_connection():
    """La conexión de App Insights del proyecto de Foundry, o None si no tiene."""
    if not settings.project_endpoint:
        return None
    from azure.ai.projects import AIProjectClient
    from azure.ai.projects.models import ConnectionType

    project = AIProjectClient(endpoint=settings.project_endpoint, credential=get_credential())
    for connection in project.connections.list(connection_type=ConnectionType.APPLICATION_INSIGHTS):
        return connection  # un proyecto solo puede tener una
    return None


def _connection_string() -> str | None:
    if settings.appinsights_connection_string:
        return settings.appinsights_connection_string
    if not settings.project_endpoint:
        return None
    from azure.ai.projects import AIProjectClient

    project = AIProjectClient(endpoint=settings.project_endpoint, credential=get_credential())
    # Lanza ResourceNotFoundError si el proyecto no tiene App Insights conectado.
    return project.telemetry.get_application_insights_connection_string()


def appinsights_resource_id() -> str | None:
    """El ID de recurso de App Insights, para LEER las trazas (vista de rastreo)."""
    if settings.appinsights_resource_id:
        return settings.appinsights_resource_id
    try:
        connection = _foundry_appinsights_connection()
    except Exception:  # sin permisos, sin red...: simplemente no hay lector
        log.warning("No se pudo leer la conexión de App Insights de Foundry", exc_info=True)
        return None
    if connection is None:
        return None
    for candidate in (connection.metadata.get("ResourceId"), connection.target):
        if candidate and candidate.lower().startswith("/subscriptions/"):
            return candidate
    return None


def setup_tracing(app: FastAPI) -> None:
    """Activa el envío de trazas. Si algo falla, la app sigue funcionando sin trazas."""
    global _active
    if not settings.tracing_enabled:
        log.info("Tracing desactivado (TRACING_ENABLED=false).")
        return

    try:
        connection_string = _connection_string()
    except Exception as e:
        log.warning(
            "Tracing desactivado: no hay Application Insights (%s). Define "
            "APPLICATIONINSIGHTS_CONNECTION_STRING o conecta uno al proyecto en el portal de Foundry.",
            type(e).__name__,
        )
        return
    if not connection_string:
        log.info("Tracing desactivado: no hay Application Insights configurado.")
        return

    # Variables que leen los instrumentadores de Foundry. setdefault respeta
    # lo que ya venga del entorno.
    content = "true" if settings.tracing_capture_content else "false"
    os.environ.setdefault("AZURE_EXPERIMENTAL_ENABLE_GENAI_TRACING", "true")  # requisito de AIProjectInstrumentor
    os.environ.setdefault("AZURE_TRACING_GEN_AI_CONTENT_RECORDING_ENABLED", content)  # modelos
    os.environ.setdefault("OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT", content)  # agentes
    os.environ.setdefault("OTEL_SERVICE_NAME", "webaichat")  # "cloud_RoleName" en App Insights

    from azure.ai.inference.tracing import AIInferenceInstrumentor
    from azure.ai.projects.telemetry import AIProjectInstrumentor
    from azure.monitor.opentelemetry import configure_azure_monitor
    from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor

    configure_azure_monitor(
        connection_string=connection_string,
        logger_name="webaichat",  # solo nuestros logs, no los de todas las librerías
        enable_live_metrics=False,
        # FastAPI lo instrumentamos abajo, a mano, para poder excluir rutas.
        instrumentation_options={"fastapi": {"enabled": False}},
    )
    FastAPIInstrumentor.instrument_app(app, excluded_urls=_EXCLUDED_URLS)

    AIInferenceInstrumentor().instrument(enable_content_recording=settings.tracing_capture_content)
    AIProjectInstrumentor().instrument(enable_content_recording=settings.tracing_capture_content)

    _active = True
    log.info(
        "Tracing activo -> Application Insights (contenido de mensajes: %s).",
        "sí" if settings.tracing_capture_content else "no",
    )
