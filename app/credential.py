"""Credencial compartida para hablar con Azure.

DefaultAzureCredential prueba varias formas de autenticarse, en orden, y usa
la primera que funcione. Las que nos interesan:
  - En Azure (App Service o VM): la Managed Identity del recurso.
  - En tu máquina: la sesión de `az login`.

Así el mismo código funciona en los dos sitios sin guardar ninguna clave.
Si usas una Managed Identity "user-assigned", define AZURE_CLIENT_ID y
DefaultAzureCredential la usará automáticamente.
"""

from functools import lru_cache

from azure.identity import DefaultAzureCredential


@lru_cache(maxsize=1)
def get_credential() -> DefaultAzureCredential:
    # lru_cache hace que se cree una sola vez y se reutilice:
    # la credencial guarda los tokens en caché y los renueva sola.
    return DefaultAzureCredential()
