// Lógica del chat en el navegador.
// El navegador solo habla con NUESTRO backend (/api/...), nunca con Azure.
// traces.js (la vista de rastreo) reutiliza state, $target y errorMessage:
// las constantes de nivel superior de un <script> normal se comparten entre scripts.

// Cuántos mensajes anteriores mandamos al modelo (el backend acepta hasta 40).
const MAX_HISTORY = 20;

// Estado de la conversación actual.
const state = {
  target: null,     // "model" o "agent"
  history: [],      // solo para modelos: [{role, content}, ...]
  conversationId: null, // solo para agentes: la conversación en Azure
  busy: false,      // true mientras esperamos una respuesta
  tracing: null,    // {sending, readable, content}: lo que dice /api/targets
};

// Avisa a la vista de rastreo de que el destino cambió.
function notifyTargetChange() {
  document.dispatchEvent(new CustomEvent("targetchange"));
}

// Elementos de la página.
const $messages = document.getElementById("messages");
const $form = document.getElementById("composer");
const $input = document.getElementById("input");
const $send = document.getElementById("send");
const $target = document.getElementById("target");
const $newChat = document.getElementById("new-chat");

// ---------- Utilidades de pantalla ----------

// Añade una burbuja de mensaje y la devuelve.
// Usamos textContent (no innerHTML) para que el texto nunca se interprete
// como HTML: así una respuesta con <script> no puede ejecutar nada.
function addMessage(role, text) {
  const empty = $messages.querySelector(".empty");
  if (empty) empty.remove();

  const div = document.createElement("div");
  div.className = `msg ${role}`;
  div.textContent = text;
  $messages.appendChild(div);
  $messages.scrollTop = $messages.scrollHeight;
  return div;
}

function setBusy(busy) {
  state.busy = busy;
  $send.disabled = busy || !state.target;
  $target.disabled = busy;
  $newChat.disabled = busy;
}

// Empieza una conversación nueva (el agente tendrá una conversación nueva).
function resetConversation() {
  state.history = [];
  state.conversationId = null;
  $messages.innerHTML = '<p class="empty">Escribe un mensaje para empezar.</p>';
  $input.focus();
}

// ---------- Llamadas al backend ----------

// Saca un mensaje de error legible de una respuesta de FastAPI.
async function errorMessage(response) {
  // En Azure, el login de App Service devuelve 401 si la sesión expiró.
  if (response.status === 401) {
    return "Tu sesión expiró. Recarga la página para volver a iniciar sesión.";
  }
  try {
    const data = await response.json();
    // Errores propios: {detail: "texto"}. Errores de validación: {detail: [...]}
    if (typeof data.detail === "string") return data.detail;
    return "El mensaje no es válido (¿está vacío o es demasiado largo?).";
  } catch {
    return `Error del servidor (${response.status}).`;
  }
}

// Pide al backend qué destinos están configurados y rellena el selector.
async function loadTargets() {
  try {
    const response = await fetch("/api/targets");
    const data = await response.json();
    state.tracing = data.tracing || null;

    $target.innerHTML = "";
    for (const t of data.targets) {
      const option = document.createElement("option");
      option.value = t.id;
      option.textContent = t.available ? t.label : `${t.label} (no configurado)`;
      option.disabled = !t.available;
      $target.appendChild(option);
    }

    const firstAvailable = data.targets.find((t) => t.available);
    if (firstAvailable) {
      $target.value = firstAvailable.id;
      state.target = firstAvailable.id;
    } else {
      addMessage("error", "No hay ningún modelo ni agente configurado. Revisa el archivo .env del servidor.");
    }
  } catch {
    addMessage("error", "No se pudo contactar con el servidor.");
  }
  setBusy(false);
  notifyTargetChange();
}

async function sendMessage(text) {
  addMessage("user", text);
  const pending = addMessage("assistant pending", "Pensando…");
  setBusy(true);

  try {
    const response = await fetch("/api/chat", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        target: state.target,
        message: text,
        history: state.target === "model" ? state.history.slice(-MAX_HISTORY) : [],
        conversation_id: state.target === "agent" ? state.conversationId : null,
      }),
    });

    if (!response.ok) {
      pending.className = "msg error";
      pending.textContent = await errorMessage(response);
      return;
    }

    const data = await response.json();
    pending.className = "msg assistant";
    pending.textContent = data.reply || "(respuesta vacía)";

    // Guardamos el contexto solo si todo fue bien.
    state.history.push({ role: "user", content: text });
    if (data.reply) state.history.push({ role: "assistant", content: data.reply });
    if (data.conversation_id) state.conversationId = data.conversation_id;
  } catch {
    pending.className = "msg error";
    pending.textContent = "No se pudo contactar con el servidor.";
  } finally {
    setBusy(false);
    $input.focus();
  }
}

// ---------- Eventos ----------

$form.addEventListener("submit", (event) => {
  event.preventDefault(); // evita que el formulario recargue la página
  const text = $input.value.trim();
  if (!text || state.busy || !state.target) return;
  $input.value = "";
  sendMessage(text);
});

// Enter envía; Shift+Enter hace salto de línea.
$input.addEventListener("keydown", (event) => {
  if (event.key === "Enter" && !event.shiftKey) {
    event.preventDefault();
    $form.requestSubmit();
  }
});

// Al cambiar de destino empezamos de cero: el historial de un modelo
// no sirve para un agente y viceversa.
$target.addEventListener("change", () => {
  state.target = $target.value;
  resetConversation();
  notifyTargetChange();
});

$newChat.addEventListener("click", resetConversation);

loadTargets();
