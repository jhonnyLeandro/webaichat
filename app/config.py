"""Configuración de la app, leída desde variables de entorno.

En tu máquina, las variables vienen del archivo .env (lo carga python-dotenv).
En Azure vienen de:
  - App Service: "Configuration > App settings"
  - VM: el archivo /etc/webaichat.env que lee systemd
"""

import os
from dataclasses import dataclass
from urllib.parse import urlparse

from dotenv import load_dotenv

# Si no existe .env, no pasa nada: simplemente no carga nada.
# Las variables que ya existan en el entorno tienen prioridad sobre .env.
load_dotenv()


def _get(name: str) -> str | None:
    """Devuelve la variable sin espacios, o None si está vacía o no existe."""
    value = os.getenv(name, "").strip()
    return value or None


def _get_bool(name: str, default: bool = False) -> bool:
    """Lee una variable "true"/"false". Si no existe, devuelve default."""
    value = _get(name)
    return default if value is None else value.lower() in ("1", "true", "yes")


def _inference_endpoint_from_project(project_endpoint: str | None) -> str | None:
    """Arma el endpoint de modelos a partir del endpoint del proyecto.

    Los dos viven en el mismo recurso de Foundry, así que comparten el host:
      proyecto: https://<recurso>.services.ai.azure.com/api/projects/<proyecto>
      modelos:  https://<recurso>.services.ai.azure.com/models
    """
    if not project_endpoint:
        return None
    url = urlparse(project_endpoint)
    if not url.hostname or not url.hostname.endswith(".services.ai.azure.com"):
        return None  # formato desconocido: mejor no adivinar
    return f"https://{url.hostname}/models"


@dataclass(frozen=True)
class Settings:
    inference_endpoint: str | None
    model_deployment: str | None
    project_endpoint: str | None
    agent_name: str | None
    log_level: str
    # Observabilidad (Application Insights). Los dos primeros son opcionales:
    # si faltan, se buscan en la conexión de App Insights del proyecto de Foundry.
    appinsights_connection_string: str | None
    appinsights_resource_id: str | None
    tracing_enabled: bool
    # Guardar el texto de los mensajes en las trazas (no solo tiempos y tokens).
    tracing_capture_content: bool

    @property
    def model_enabled(self) -> bool:
        """El chat con modelos solo está disponible si hay endpoint y despliegue."""
        return bool(self.inference_endpoint and self.model_deployment)

    @property
    def agent_enabled(self) -> bool:
        """El chat con agentes solo está disponible si hay endpoint de proyecto y agente."""
        return bool(self.project_endpoint and self.agent_name)


settings = Settings(
    # Si no se define, se deduce del endpoint del proyecto.
    inference_endpoint=_get("AZURE_AI_INFERENCE_ENDPOINT")
    or _inference_endpoint_from_project(_get("AZURE_AI_PROJECT_ENDPOINT")),
    model_deployment=_get("AZURE_AI_MODEL_DEPLOYMENT"),
    project_endpoint=_get("AZURE_AI_PROJECT_ENDPOINT"),
    agent_name=_get("AZURE_AI_AGENT_NAME"),
    log_level=(_get("LOG_LEVEL") or "info").upper(),
    appinsights_connection_string=_get("APPLICATIONINSIGHTS_CONNECTION_STRING"),
    appinsights_resource_id=_get("APPLICATIONINSIGHTS_RESOURCE_ID"),
    tracing_enabled=_get_bool("TRACING_ENABLED", default=True),
    tracing_capture_content=_get_bool("TRACING_CAPTURE_CONTENT", default=False),
)
