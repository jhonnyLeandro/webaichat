"""Lectura de trazas desde Application Insights (para la vista de rastreo).

Las trazas se consultan con KQL (Kusto Query Language), el mismo lenguaje de
"Logs" en el portal de Azure. Las tablas que usamos:
  - requests:     peticiones HTTP que recibió la app (POST /api/chat)
  - dependencies: llamadas que hizo la app (nuestro span, modelo, agente, HTTP)
  - traces:       eventos y logs (aquí van los mensajes gen_ai.* si se guarda el contenido)

Todas comparten operation_Id: el ID de la traza, que las agrupa.

Permiso necesario: rol "Monitoring Reader" (o "Reader") sobre el recurso de
Application Insights, para tu usuario en local y para la identidad de la app en Azure.

Nota: App Insights tarda 1-3 minutos en mostrar una traza nueva.
"""

import json
from datetime import timedelta
from functools import lru_cache

from azure.monitor.query import LogsQueryClient, LogsQueryStatus

from app.credential import get_credential
from app.tracing import CHAT_SPAN_NAME, appinsights_resource_id

MAX_TRACES = 50

# Que estas consultas no generen trazas propias (serían ruido en App Insights).
_NO_TRACE = {"tracing_options": {"enabled": False}}


@lru_cache(maxsize=1)
def _client() -> LogsQueryClient:
    return LogsQueryClient(get_credential())


@lru_cache(maxsize=1)
def resource_id() -> str | None:
    return appinsights_resource_id()


def _run(query: str, timespan: timedelta) -> list[dict]:
    """Ejecuta una consulta KQL y devuelve las filas como diccionarios."""
    result = _client().query_resource(resource_id(), query, timespan=timespan, **_NO_TRACE)
    if result.status != LogsQueryStatus.SUCCESS:
        # Resultado parcial (p. ej. por límite de tiempo): usamos lo que haya.
        table = result.partial_data[0] if result.partial_data else None
    else:
        table = result.tables[0] if result.tables else None
    if table is None:
        return []
    return [dict(zip(table.columns, row)) for row in table.rows]


def _dims(value) -> dict:
    """customDimensions llega como texto JSON: lo convertimos a diccionario."""
    if isinstance(value, dict):
        return value
    try:
        return json.loads(value) if value else {}
    except (TypeError, ValueError):
        return {}


def _iso(value) -> str | None:
    return value.isoformat() if value is not None else None


def list_traces(target: str, hours: int) -> list[dict]:
    """Las últimas trazas de chat de un destino ("model" o "agent")."""
    # target viene validado como "model" | "agent", así que es seguro meterlo en la consulta.
    query = f"""
let chats = dependencies
    | where name == "{CHAT_SPAN_NAME}" and tostring(customDimensions["webaichat.target"]) == "{target}"
    | project operation_Id, timestamp, duration, success,
              conversation_id = tostring(customDimensions["webaichat.conversation_id"]),
              preview = tostring(customDimensions["webaichat.input_preview"]);
let genai = dependencies
    | where isnotempty(tostring(customDimensions["gen_ai.operation.name"]))
    // max y no sum: los spans anidados (invoke_agent > chat) repiten el mismo uso,
    // y el más externo ya trae el total.
    | summarize genai_spans = count(),
                input_tokens = max(toint(customDimensions["gen_ai.usage.input_tokens"])),
                output_tokens = max(toint(customDimensions["gen_ai.usage.output_tokens"])),
                model = take_any(tostring(customDimensions["gen_ai.response.model"])),
                agent = take_any(tostring(customDimensions["gen_ai.agent.name"]))
             by operation_Id;
chats
| join kind=leftouter genai on operation_Id
| project-away operation_Id1
| order by timestamp desc
| take {MAX_TRACES}
"""
    rows = _run(query, timedelta(hours=hours))
    return [
        {
            "operation_id": r["operation_Id"],
            "timestamp": _iso(r["timestamp"]),
            "duration_ms": r["duration"],
            "success": bool(r["success"]),
            "conversation_id": r["conversation_id"] or None,
            "preview": r["preview"] or None,
            "genai_spans": r["genai_spans"] or 0,
            "input_tokens": r["input_tokens"],
            "output_tokens": r["output_tokens"],
            "model": r["model"] or None,
            "agent": r["agent"] or None,
        }
        for r in rows
    ]


def get_trace(operation_id: str) -> list[dict]:
    """Todos los spans y eventos de una traza, en orden de tiempo.

    El navegador arma el árbol con id (del span) y parent_id (su padre).
    Los eventos (itemType "trace") cuelgan del span que los generó.
    """
    # operation_id viene validado (32 caracteres hexadecimales).
    query = f"""
union requests, dependencies, traces
| where operation_Id == "{operation_id}"
| project timestamp, itemType, id, parent_id = operation_ParentId, name, message,
          type, target, duration, success, resultCode, customDimensions
| order by timestamp asc
"""
    rows = _run(query, timedelta(days=30))
    return [
        {
            "kind": r["itemType"],  # request | dependency | trace
            "id": r["id"] or None,
            "parent_id": r["parent_id"] or None,
            "name": r["name"] or r["message"] or "",
            "type": r["type"] or None,
            "target": r["target"] or None,
            "timestamp": _iso(r["timestamp"]),
            "duration_ms": r["duration"],
            "success": None if r["success"] is None else bool(r["success"]),
            "result_code": r["resultCode"] or None,
            "attributes": _dims(r["customDimensions"]),
        }
        for r in rows
    ]
