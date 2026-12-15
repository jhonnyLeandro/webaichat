// Vista de rastreo: muestra las trazas de Application Insights del destino
// elegido en el mismo selector del chat (modelo o agente).
// Usa state, $target y errorMessage de chat.js (se carga antes).

const $traces = document.getElementById("traces");
const $range = document.getElementById("range");
const $refresh = document.getElementById("refresh");
const $tracesStatus = document.getElementById("traces-status");
const $targetLabel = document.getElementById("target-label");

let tracesLoading = false;
let reloadAfter = false; // si cambian el destino mientras carga, recargamos al terminar

// ---------- Cambio de vista (#chat / #rastreo) ----------

function currentView() {
  return location.hash === "#rastreo" ? "traces" : "chat";
}

function showView() {
  const view = currentView();
  document.body.dataset.view = view; // el CSS oculta lo que no toca
  document.getElementById("tab-chat").setAttribute("aria-current", view === "chat" ? "page" : "false");
  document.getElementById("tab-traces").setAttribute("aria-current", view === "traces" ? "page" : "false");
  $targetLabel.textContent = view === "chat" ? "Hablar con" : "Trazas de";
  if (view === "traces") loadTraces();
}

// ---------- Utilidades ----------

// Crea un elemento con clase y texto. Siempre textContent, nunca innerHTML:
// las trazas pueden contener texto de los usuarios y del modelo.
function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined && text !== null) node.textContent = text;
  return node;
}

function formatDuration(ms) {
  if (ms === null || ms === undefined) return "—";
  return ms < 1000 ? `${Math.round(ms)} ms` : `${(ms / 1000).toFixed(2)} s`;
}

function formatTime(iso) {
  return new Date(iso).toLocaleString(undefined, {
    month: "short", day: "numeric", hour: "2-digit", minute: "2-digit", second: "2-digit",
  });
}

function showTracesMessage(text, className = "empty") {
  $traces.innerHTML = "";
  $traces.appendChild(el("p", className, text));
}

// Si un valor es JSON (p. ej. los mensajes gen_ai.*), lo muestra con sangría.
function prettyValue(value) {
  if (typeof value !== "string") return JSON.stringify(value, null, 2);
  const trimmed = value.trim();
  if (trimmed.startsWith("{") || trimmed.startsWith("[")) {
    try { return JSON.stringify(JSON.parse(trimmed), null, 2); } catch { /* no era JSON */ }
  }
  return value;
}

// ---------- Lista de trazas ----------

async function loadTraces() {
  if (currentView() !== "traces") return;
  if (tracesLoading) { reloadAfter = true; return; }
  if (!state.target) {
    showTracesMessage("Elige un modelo o un agente en el selector.");
    return;
  }
  if (state.tracing && !state.tracing.readable) {
    showTracesMessage(
      "La vista de rastreo no está configurada: falta Application Insights. " +
      "Define APPLICATIONINSIGHTS_RESOURCE_ID en el servidor, o conecta un recurso " +
      "de Application Insights al proyecto en el portal de Foundry.", "msg error");
    return;
  }

  tracesLoading = true;
  $refresh.disabled = true;
  $tracesStatus.textContent = "Cargando…";
  try {
    const params = new URLSearchParams({ target: state.target, hours: $range.value });
    const response = await fetch(`/api/traces?${params}`);
    if (!response.ok) {
      showTracesMessage(await errorMessage(response), "msg error");
      $tracesStatus.textContent = "";
      return;
    }
    const data = await response.json();
    renderTraceList(data.traces);
    $tracesStatus.textContent = `${data.traces.length} trazas · ${new Date().toLocaleTimeString()}`;
  } catch {
    showTracesMessage("No se pudo contactar con el servidor.", "msg error");
    $tracesStatus.textContent = "";
  } finally {
    tracesLoading = false;
    $refresh.disabled = false;
    if (reloadAfter) { reloadAfter = false; loadTraces(); }
  }
}

function renderTraceList(traces) {
  $traces.innerHTML = "";

  if (state.tracing && !state.tracing.sending) {
    $traces.appendChild(el("p", "note warn",
      "Este servidor no está enviando trazas (revisa su log). Solo verás las que ya existían."));
  }
  if (traces.length === 0) {
    $traces.appendChild(el("p", "empty",
      "No hay trazas en este periodo. Envía un mensaje en el chat y vuelve en 1-3 minutos: " +
      "Application Insights tarda un poco en mostrarlas."));
    return;
  }

  for (const t of traces) $traces.appendChild(renderTraceCard(t));
}

// Cada traza es un <details>: al abrirlo se cargan sus spans.
function renderTraceCard(t) {
  const card = el("details", "trace");
  const summary = el("summary");

  summary.appendChild(el("span", `dot ${t.success ? "ok" : "fail"}`, t.success ? "✓" : "✕"));
  summary.lastChild.setAttribute("aria-label", t.success ? "Correcta" : "Con error");
  summary.appendChild(el("span", "time", formatTime(t.timestamp)));
  summary.appendChild(el("span", "dur", formatDuration(t.duration_ms)));

  const who = t.agent || t.model;
  if (who) summary.appendChild(el("span", "chip", who));
  if (t.input_tokens !== null || t.output_tokens !== null) {
    summary.appendChild(el("span", "chip", `${t.input_tokens ?? 0} → ${t.output_tokens ?? 0} tokens`));
  }
  if (t.genai_spans === 0) summary.appendChild(el("span", "chip warn", "sin spans GenAI"));

  const preview = el("span", "preview",
    t.preview || (state.tracing && !state.tracing.content ? "(contenido no guardado)" : ""));
  summary.appendChild(preview);
  card.appendChild(summary);

  const body = el("div", "trace-body");
  const meta = el("p", "muted small", `Traza ${t.operation_id}`);
  if (t.conversation_id) meta.textContent += ` · conversación ${t.conversation_id}`;
  body.appendChild(meta);
  card.appendChild(body);

  let loaded = false;
  card.addEventListener("toggle", () => {
    if (card.open && !loaded) {
      loaded = true;
      loadTraceDetail(t.operation_id, body);
    }
  });
  return card;
}

// ---------- Detalle de una traza (árbol de spans) ----------

async function loadTraceDetail(operationId, container) {
  const loading = el("p", "muted", "Cargando spans…");
  container.appendChild(loading);
  try {
    const response = await fetch(`/api/traces/${operationId}`);
    loading.remove();
    if (!response.ok) {
      container.appendChild(el("p", "msg error", await errorMessage(response)));
      return;
    }
    const data = await response.json();
    container.appendChild(renderSpanTree(data.items));
  } catch {
    loading.remove();
    container.appendChild(el("p", "msg error", "No se pudo contactar con el servidor."));
  }
}

// Arma el árbol: cada span conoce a su padre (parent_id). Los eventos
// (kind "trace") se cuelgan del span que los generó.
function renderSpanTree(items) {
  const spans = items.filter((i) => i.kind !== "trace");
  const events = items.filter((i) => i.kind === "trace");
  if (spans.length === 0) return el("p", "muted", "La traza no tiene spans (¿aún se está procesando?).");

  const byId = new Map(spans.map((s) => [s.id, { ...s, children: [], events: [] }]));
  const roots = [];
  for (const node of byId.values()) {
    const parent = byId.get(node.parent_id);
    if (parent && parent !== node) parent.children.push(node);
    else roots.push(node);
  }
  const orphanEvents = [];
  for (const ev of events) {
    const owner = byId.get(ev.parent_id);
    if (owner) owner.events.push(ev);
    else orphanEvents.push(ev);
  }

  // Escala de tiempo para la barra tipo "cascada".
  const starts = spans.map((s) => Date.parse(s.timestamp));
  const ends = spans.map((s) => Date.parse(s.timestamp) + (s.duration_ms || 0));
  const t0 = Math.min(...starts);
  const total = Math.max(Math.max(...ends) - t0, 1);

  const list = el("ul", "spans");
  for (const root of roots) list.appendChild(renderSpan(root, t0, total));
  if (orphanEvents.length) {
    const li = el("li", "span");
    li.appendChild(renderEvents(orphanEvents));
    list.appendChild(li);
  }
  return list;
}

function renderSpan(node, t0, total) {
  const li = el("li", "span");
  const row = el("div", "span-row");

  const label = el("div", "span-label");
  label.appendChild(el("span", `dot ${node.success === false ? "fail" : "ok"}`));
  label.appendChild(el("span", "span-name", node.name));
  const kind = node.kind === "request" ? "petición" : node.type;
  if (kind) label.appendChild(el("span", "chip", kind));
  if (node.result_code) label.appendChild(el("span", "chip", node.result_code));
  row.appendChild(label);

  const bar = el("div", "bar");
  const fill = el("div", "bar-fill");
  const left = ((Date.parse(node.timestamp) - t0) / total) * 100;
  const width = Math.max(((node.duration_ms || 0) / total) * 100, 0.5);
  fill.style.marginLeft = `${Math.min(left, 99.5)}%`;
  fill.style.width = `${Math.min(width, 100 - Math.min(left, 99.5))}%`;
  bar.appendChild(fill);
  row.appendChild(bar);
  row.appendChild(el("span", "dur", formatDuration(node.duration_ms)));
  li.appendChild(row);

  li.appendChild(renderAttributes(node.attributes));
  if (node.events.length) li.appendChild(renderEvents(node.events));

  if (node.children.length) {
    const ul = el("ul", "spans");
    node.children.sort((a, b) => Date.parse(a.timestamp) - Date.parse(b.timestamp));
    for (const child of node.children) ul.appendChild(renderSpan(child, t0, total));
    li.appendChild(ul);
  }
  return li;
}

// Atributos del span. Primero los gen_ai.* y webaichat.*, que son los interesantes.
function renderAttributes(attributes) {
  const entries = Object.entries(attributes || {});
  const rank = (k) => (k.startsWith("gen_ai.") ? 0 : k.startsWith("webaichat.") ? 1 : 2);
  entries.sort(([a], [b]) => rank(a) - rank(b) || a.localeCompare(b));

  const details = el("details", "attrs");
  const genai = entries.filter(([k]) => rank(k) < 2).length;
  details.appendChild(el("summary", null, `Atributos (${entries.length}${genai ? `, ${genai} GenAI` : ""})`));
  const table = el("table");
  for (const [key, value] of entries) {
    const tr = el("tr");
    tr.appendChild(el("th", rank(key) < 2 ? "genai" : null, key));
    const td = el("td");
    td.appendChild(el("pre", null, prettyValue(value)));
    tr.appendChild(td);
    table.appendChild(tr);
  }
  details.appendChild(table);
  return details;
}

// Eventos del span: aquí llegan los mensajes (gen_ai.input.messages, etc.).
function renderEvents(events) {
  const wrap = el("div", "events");
  for (const ev of events) {
    const details = el("details", "event");
    details.appendChild(el("summary", null, `◆ ${ev.name}`));
    const attrs = { ...ev.attributes };
    if (Object.keys(attrs).length === 0) details.appendChild(el("p", "muted small", "(sin atributos)"));
    else details.appendChild(renderAttributes(attrs)).open = true;
    wrap.appendChild(details);
  }
  return wrap;
}

// ---------- Eventos ----------

window.addEventListener("hashchange", showView);
document.addEventListener("targetchange", loadTraces);
$range.addEventListener("change", loadTraces);
$refresh.addEventListener("click", loadTraces);

showView();
