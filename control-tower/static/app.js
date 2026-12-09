"use strict";

const state = {
  overview: null,
  mode: null,
  supplierSort: { key: "risk", direction: "desc" },
  humidityZone: "All",
  toastTimer: null,
};

const $ = (selector) => document.querySelector(selector);
const SVG_NS = "http://www.w3.org/2000/svg";

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined && text !== null) node.textContent = String(text);
  return node;
}

function svgElement(tag, attributes, text) {
  const node = document.createElementNS(SVG_NS, tag);
  Object.entries(attributes || {}).forEach(([key, value]) => node.setAttribute(key, value));
  if (text !== undefined) node.textContent = String(text);
  return node;
}

async function api(path, options = {}) {
  const request = { ...options, headers: { Accept: "application/json", ...(options.headers || {}) } };
  if (request.body && typeof request.body !== "string") {
    request.headers["Content-Type"] = "application/json";
    request.body = JSON.stringify(request.body);
  }
  const response = await fetch(path, request);
  const text = await response.text();
  let payload = null;
  try {
    payload = text ? JSON.parse(text) : {};
  } catch (error) {
    throw new Error(`Service returned invalid JSON (HTTP ${response.status}).`);
  }
  if (!response.ok) {
    const detail = payload && payload.error;
    const message = typeof detail === "string" ? detail : detail && detail.message;
    throw new Error(message || `Request failed with HTTP ${response.status}.`);
  }
  return payload;
}

function formatNumber(value, digits = 0) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return "--";
  return new Intl.NumberFormat("en-US", {
    minimumFractionDigits: 0,
    maximumFractionDigits: digits,
  }).format(numeric);
}

function formatMoney(value) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return "--";
  return new Intl.NumberFormat("en-US", {
    style: "currency",
    currency: "USD",
    maximumFractionDigits: 0,
  }).format(numeric);
}

function formatDate(value) {
  if (!value) return "--";
  const text = String(value);
  const date = new Date(text.length === 10 ? `${text}T00:00:00` : text);
  if (Number.isNaN(date.getTime())) return text.slice(0, 10);
  return new Intl.DateTimeFormat("en-US", {
    month: "short",
    day: "2-digit",
    year: "numeric",
  }).format(date);
}

function formatTime(value) {
  const text = String(value || "");
  return text.length >= 16 ? text.slice(11, 16) : text;
}

function showToast(message, isError = false) {
  const toast = $("#toast");
  window.clearTimeout(state.toastTimer);
  toast.textContent = message;
  toast.classList.toggle("error", isError);
  toast.hidden = false;
  state.toastTimer = window.setTimeout(() => {
    toast.hidden = true;
  }, 5000);
}

function showServiceError(message) {
  const notice = $("#service-error");
  notice.textContent = message;
  notice.hidden = !message;
}

function renderError(container, message, retry) {
  const wrapper = element("div", "empty-state error-state");
  wrapper.append(element("div", "", message));
  if (retry) {
    const button = element("button", "button secondary-button retry-button", "Try again");
    button.type = "button";
    button.addEventListener("click", retry);
    wrapper.append(button);
  }
  container.replaceChildren(wrapper);
  container.setAttribute("aria-busy", "false");
}

function updateMode(mode, upstreamStatus) {
  if (!mode) return;
  state.mode = mode;
  const status = $("#connection-status");
  const text = $("#connection-text");
  status.classList.remove("checking", "online", "offline", "failed");
  if (mode === "offline") {
    status.classList.add("offline");
    text.textContent = "Offline snapshot";
    $("#offline-banner").hidden = false;
    $("#source-label").textContent = "OFFLINE SNAPSHOT / local CSVs";
    $("#live-button").disabled = true;
    $("#live-button").title = "Live humidity ingestion requires live SCO mode";
  } else {
    status.classList.add(upstreamStatus === "failed" ? "failed" : "online");
    text.textContent = upstreamStatus === "failed" ? "SCO unavailable" : "Live SCO connected";
    $("#offline-banner").hidden = true;
    $("#source-label").textContent = "Live SCO / server-side proxy";
    $("#live-button").disabled = upstreamStatus === "failed";
    $("#live-button").title = upstreamStatus === "failed" ? "SCO upstream is unavailable" : "Request a live humidity reading";
  }
}

async function refreshHealth() {
  const status = $("#connection-status");
  status.className = "status-pill checking";
  $("#connection-text").textContent = "Checking service";
  try {
    const health = await api("/api/health");
    updateMode(health.mode, "connected");
  } catch (error) {
    if (state.mode === "offline") {
      updateMode("offline");
    } else {
      updateMode("live", "failed");
      showServiceError(`Health check failed: ${error.message}`);
    }
  }
}

function renderKpis(data) {
  const kpis = data.kpis || {};
  const inventory = data.inventory || {};
  $("#kpi-ontime").textContent = `${formatNumber(kpis.supplierOnTimePercent, 1)}%`;
  $("#kpi-ontime-note").textContent = `${formatNumber(kpis.deliveredShipments)} delivered supply shipments in scope`;
  $("#kpi-expiring").textContent = `${formatNumber(kpis.expiringInventoryPercent, 1)}%`;
  $("#kpi-expiring-note").textContent = `${formatNumber(inventory.atRiskQuantity, 1)} units across ${formatNumber(inventory.atRiskLotCount)} lots expired or expiring through Jan 25`;
  $("#kpi-late").textContent = formatNumber(kpis.lateSalesOrders);
  $("#kpi-late-note").textContent = `${formatMoney(kpis.lateSalesValue)} requested-value exposure in unfinished orders`;
  $("#kpi-humidity").textContent = formatNumber(kpis.openHumidityIssues);
  const readings = data.humidity && data.humidity.readings ? data.humidity.readings.length : 0;
  $("#kpi-humidity-note").textContent = readings
    ? `${formatNumber(readings)} readings evaluated at 80% and 90% RH thresholds`
    : "Replay readings or request live data to evaluate zones";
  $("#kpi-section").setAttribute("aria-busy", "false");
}

function renderActions(actions) {
  const list = $("#action-list");
  const rows = Array.isArray(actions) ? actions : [];
  $("#action-count").textContent = `${rows.length} decisions`;
  list.setAttribute("aria-busy", "false");
  if (!rows.length) {
    list.replaceChildren(element("div", "empty-state", "No actions are open in this snapshot. Review the KPI evidence below."));
    return;
  }
  const fragment = document.createDocumentFragment();
  rows.forEach((action, index) => {
    const severity = ["critical", "high", "medium", "low"].includes(action.severity) ? action.severity : "medium";
    const item = element("article", `action-item ${severity}`);
    const flag = element("span", "severity-label", severity);
    flag.title = `Priority ${index + 1}`;
    const copy = element("div", "action-copy");
    copy.append(element("h4", "", action.title || "Operational review"));
    copy.append(element("p", "", action.decision || "Review the supporting operational data."));
    item.append(flag, copy);
    const side = element("div", "action-side");
    side.append(element("span", "action-category", action.category || "Operations"));
    if (action.supplierId) {
      const button = element("button", "action-link", "Filter supplier");
      button.type = "button";
      button.addEventListener("click", () => {
        $("#supplier-search").value = action.supplierId;
        renderSuppliers();
        $("#supplier-title").scrollIntoView({ behavior: "smooth", block: "start" });
      });
      side.append(button);
    } else if (action.item) {
      const button = element("button", "action-link", "Check next lot");
      button.type = "button";
      button.addEventListener("click", () => {
        $("#lot-item").value = action.item;
        $("#lot-location").value = action.location || "LOC-WARE-001";
        $("#lot-title").scrollIntoView({ behavior: "smooth", block: "start" });
        findLot();
      });
      side.append(button);
    } else if (action.issueUid) {
      const button = element("button", "action-link", "View issue");
      button.type = "button";
      button.addEventListener("click", () => {
        $("#humidity-title").scrollIntoView({ behavior: "smooth", block: "start" });
        const input = document.querySelector(`[data-issue-input="${CSS.escape(action.issueUid)}"]`);
        if (input) input.focus({ preventScroll: true });
      });
      side.append(button);
    }
    item.append(side);
    fragment.append(item);
  });
  list.replaceChildren(fragment);
}

function supplierMatches(supplier, query) {
  if (!query) return true;
  const haystack = [
    supplier.id,
    supplier.name,
    supplier.type,
    ...(Array.isArray(supplier.reasons) ? supplier.reasons : []),
  ].join(" ").toLowerCase();
  return haystack.includes(query);
}

function renderSuppliers() {
  const body = $("#supplier-body");
  const suppliers = state.overview && Array.isArray(state.overview.suppliers) ? state.overview.suppliers : [];
  const query = $("#supplier-search").value.trim().toLowerCase();
  const { key, direction } = state.supplierSort;
  const rows = suppliers.filter((supplier) => supplierMatches(supplier, query)).sort((left, right) => {
    let a = left[key];
    let b = right[key];
    if (key === "name") {
      a = String(a || "").toLowerCase();
      b = String(b || "").toLowerCase();
      return direction === "asc" ? a.localeCompare(b) : b.localeCompare(a);
    }
    const result = Number(a || 0) - Number(b || 0);
    return direction === "asc" ? result : -result;
  });

  document.querySelectorAll("#supplier-table th[data-field]").forEach((header) => {
    const selected = header.dataset.field === key;
    header.setAttribute("aria-sort", selected ? (direction === "asc" ? "ascending" : "descending") : "none");
  });
  $("#supplier-empty").hidden = rows.length > 0;
  if (!rows.length) {
    body.replaceChildren();
    return;
  }
  const fragment = document.createDocumentFragment();
  rows.forEach((supplier) => {
    const row = document.createElement("tr");
    const nameCell = document.createElement("td");
    nameCell.append(element("span", "supplier-name", supplier.name || supplier.id));
    nameCell.append(element("span", "supplier-id", `${supplier.id || "--"} / ${supplier.type || "supplier"}`));
    row.append(nameCell);
    row.append(element("td", "numeric-cell", `${formatNumber(supplier.onTimePercent, 1)}%`));
    const lateCell = element("td", "numeric-cell", `${formatNumber(supplier.lateShipments)} / ${formatNumber(supplier.totalShipments)}`);
    lateCell.title = "Late deliveries / total delivered shipments";
    row.append(lateCell);
    row.append(element("td", "numeric-cell", formatNumber(supplier.overdueOrders)));
    row.append(element("td", "numeric-cell", `${formatNumber(supplier.averageLateHours, 1)} h`));
    const riskCell = element("td", "risk-cell");
    const riskLine = element("div", "risk-line");
    riskLine.append(element("span", "risk-score", formatNumber(supplier.risk, 1)));
    const progress = document.createElement("progress");
    progress.max = 100;
    progress.value = Math.max(0, Math.min(100, Number(supplier.risk) || 0));
    progress.setAttribute("aria-label", `${supplier.name || supplier.id} risk ${formatNumber(supplier.risk, 1)} out of 100`);
    riskLine.append(progress);
    riskCell.append(riskLine);
    const reasons = Array.isArray(supplier.reasons) ? supplier.reasons.join(" | ") : "Review delivery evidence";
    riskCell.append(element("p", "risk-reasons", reasons));
    row.append(riskCell);
    fragment.append(row);
  });
  body.replaceChildren(fragment);
}

function renderRevenue(rows, total) {
  const list = $("#revenue-list");
  const data = Array.isArray(rows) ? rows : [];
  $("#revenue-total").textContent = formatMoney(total);
  list.setAttribute("aria-busy", "false");
  if (!data.length) {
    list.replaceChildren(element("div", "empty-state", "No sales order revenue is available."));
    return;
  }
  const maximum = Math.max(...data.map((row) => Number(row.revenue) || 0), 1);
  const fragment = document.createDocumentFragment();
  data.forEach((product) => {
    const row = element("div", "revenue-row");
    const label = element("div", "revenue-label");
    const name = element("span", "", product.productName || product.productId);
    name.title = product.productId || "";
    label.append(name, element("strong", "", formatMoney(product.revenue)));
    const progress = document.createElement("progress");
    progress.max = maximum;
    progress.value = Number(product.revenue) || 0;
    progress.setAttribute("aria-label", `${product.productName || product.productId}: ${formatMoney(product.revenue)}`);
    const meta = element("span", "revenue-meta", `${product.productId || "--"} / ${formatNumber(product.quantity, 1)} units / ${formatNumber(product.orderCount)} orders`);
    row.append(label, progress, meta);
    fragment.append(row);
  });
  list.replaceChildren(fragment);
}

function renderOverview(data) {
  state.overview = data;
  updateMode(data.mode || state.mode || "live");
  $("#snapshot-date").textContent = data.snapshotDisplay || formatDate(data.snapshot) || "Dec 11 2026";
  if (data.source && data.source.label) $("#source-label").textContent = data.source.label;
  renderKpis(data);
  renderActions(data.actions);
  renderSuppliers();
  renderRevenue(data.revenue, data.revenueTotal);
  if (data.humidity) renderHumidity(data.humidity);
}

async function refreshOverview() {
  if (!state.overview) {
    $("#action-list").setAttribute("aria-busy", "true");
    $("#revenue-list").setAttribute("aria-busy", "true");
  } else {
    $("#action-count").textContent = "Refreshing";
  }
  try {
    const data = await api("/api/overview");
    showServiceError("");
    renderOverview(data);
    return data;
  } catch (error) {
    showServiceError(`Overview could not be loaded: ${error.message}`);
    if (!state.overview) {
      renderError($("#action-list"), error.message, refreshOverview);
      renderError($("#revenue-list"), error.message, refreshOverview);
      $("#supplier-body").replaceChildren();
      const cell = element("td", "table-message error-state", error.message);
      cell.colSpan = 6;
      const row = document.createElement("tr");
      row.append(cell);
      $("#supplier-body").append(row);
      $("#kpi-section").setAttribute("aria-busy", "false");
    }
    return null;
  }
}

function renderSkipGrid(skipped) {
  const labels = {
    nonPositive: "Non-positive",
    expired: "Expired",
    tooSoon: "Under 21 days",
    invalid: "Invalid dates",
  };
  const grid = element("div", "skip-grid");
  Object.entries(labels).forEach(([key, label]) => {
    const item = element("div", "skip-item");
    item.append(element("strong", "", formatNumber(skipped && skipped[key])));
    item.append(element("span", "", label));
    grid.append(item);
  });
  return grid;
}

function renderLot(result) {
  const container = $("#lot-result");
  container.setAttribute("aria-busy", "false");
  const fragment = document.createDocumentFragment();
  if (!result.lot) {
    const empty = element("div", "empty-state", result.message || "No shippable lot was found.");
    fragment.append(empty, renderSkipGrid(result.skipped));
    container.replaceChildren(fragment);
    return;
  }
  const lot = result.lot;
  const hero = element("div", "lot-hero");
  hero.append(element("span", "lot-status", "Shippable / earliest eligible expiry"));
  hero.append(element("h4", "", lot.id || "Lot ID unavailable"));
  hero.append(element("p", "", result.message || "Positive stock with enough remaining shelf life."));
  const facts = element("div", "lot-facts");
  [
    ["Available", `${formatNumber(lot.quantity, 1)} ${lot.uom || "units"}`],
    ["Expires", formatDate(lot.expirationDate)],
    ["Shelf life", `${formatNumber(lot.daysToExpiry)} days`],
  ].forEach(([label, value]) => {
    const fact = element("div", "lot-fact");
    fact.append(element("span", "", label), element("strong", "", value));
    facts.append(fact);
  });
  const evidence = element("p", "panel-intro", `${result.item || lot.productId} at ${result.location || lot.locationId}: ${formatNumber(result.eligibleCount)} eligible of ${formatNumber(result.consideredCount ?? result.considered)} matching lots. Skipped counts are shown below.`);
  fragment.append(hero, facts, evidence, renderSkipGrid(result.skipped));
  container.replaceChildren(fragment);
}

async function findLot() {
  const item = $("#lot-item").value.trim();
  const location = $("#lot-location").value.trim();
  if (!item || !location) {
    renderError($("#lot-result"), "Enter both an item and a location.");
    return;
  }
  const button = $("#lot-submit");
  const container = $("#lot-result");
  button.disabled = true;
  button.textContent = "Finding...";
  container.setAttribute("aria-busy", "true");
  container.replaceChildren(element("div", "loading-state", "Evaluating lot quantity, expiration, and shipping floor..."));
  try {
    const query = new URLSearchParams({ item, location });
    const result = await api(`/api/next-lot?${query.toString()}`);
    renderLot(result);
  } catch (error) {
    renderError(container, error.message, findLot);
  } finally {
    button.disabled = false;
    button.textContent = "Find next lot";
  }
}

function chartText(value) {
  return String(value).replace(/[&<>]/g, "");
}

function drawChart(readings) {
  const chart = $("#humidity-chart");
  const data = Array.isArray(readings) ? readings : [];
  chart.replaceChildren(
    svgElement("title", { id: "chart-title" }, "Warehouse humidity trend"),
    svgElement("desc", { id: "chart-desc" }, data.length ? `${data.length} humidity readings plotted with warning and critical thresholds.` : "No readings are available. Replay or read live data.")
  );
  const width = 680;
  const height = 240;
  const bounds = { left: 44, right: 666, top: 16, bottom: 203 };
  const yFor = (humidity) => bounds.bottom - ((humidity - 50) / 50) * (bounds.bottom - bounds.top);
  [50, 60, 70, 80, 90, 100].forEach((tick) => {
    const y = yFor(tick);
    const threshold = tick === 80 || tick === 90;
    chart.append(svgElement("line", {
      x1: bounds.left,
      x2: bounds.right,
      y1: y,
      y2: y,
      stroke: tick === 90 ? "#ff8078" : tick === 80 ? "#f4bc64" : "#213846",
      "stroke-width": threshold ? 1.2 : 1,
      "stroke-dasharray": threshold ? "5 5" : "none",
      opacity: threshold ? 0.65 : 0.75,
    }));
    chart.append(svgElement("text", {
      x: 35,
      y: y + 3,
      "text-anchor": "end",
      fill: tick >= 80 ? (tick === 90 ? "#ff8078" : "#f4bc64") : "#647f8d",
      "font-size": 9,
      "font-family": "ui-monospace, monospace",
    }, `${tick}%`));
  });
  if (!data.length) {
    chart.append(svgElement("text", {
      x: width / 2,
      y: 116,
      "text-anchor": "middle",
      fill: "#91a9b4",
      "font-size": 12,
    }, "No humidity readings yet"));
    return;
  }
  const sorted = [...data].sort((a, b) => String(a.timestamp).localeCompare(String(b.timestamp)));
  const xFor = (index) => bounds.left + (sorted.length === 1 ? (bounds.right - bounds.left) / 2 : index / (sorted.length - 1) * (bounds.right - bounds.left));
  [0, Math.floor((sorted.length - 1) / 2), sorted.length - 1].forEach((index, tickIndex) => {
    const x = xFor(index);
    chart.append(svgElement("text", {
      x,
      y: 226,
      "text-anchor": tickIndex === 0 ? "start" : tickIndex === 2 ? "end" : "middle",
      fill: "#647f8d",
      "font-size": 9,
      "font-family": "ui-monospace, monospace",
    }, formatTime(sorted[index].timestamp)));
  });
  const zones = [...new Set(sorted.map((reading) => reading.zone))];
  const colors = { Dock: "#42d8c8", Packing: "#f4bc64", Mezzanine: "#b9a6f5" };
  zones.forEach((zone, zoneIndex) => {
    const rows = sorted.map((reading, index) => ({ reading, index })).filter((entry) => entry.reading.zone === zone);
    const points = rows.map(({ reading, index }) => `${xFor(index)},${yFor(Number(reading.humidity) || 0)}`);
    if (points.length > 1) {
      chart.append(svgElement("path", {
        d: `M ${points.join(" L ")}`,
        fill: "none",
        stroke: colors[zone] || ["#42d8c8", "#f4bc64", "#b9a6f5"][zoneIndex % 3],
        "stroke-width": 2.2,
        "stroke-linejoin": "round",
        "stroke-linecap": "round",
      }));
    }
    rows.forEach(({ reading, index }) => {
      const humidity = Number(reading.humidity) || 0;
      const circle = svgElement("circle", {
        cx: xFor(index),
        cy: yFor(humidity),
        r: humidity >= 90 ? 4 : humidity >= 80 ? 3.5 : 2.5,
        fill: humidity >= 90 ? "#ff8078" : humidity >= 80 ? "#f4bc64" : colors[zone] || "#42d8c8",
        stroke: "#0d1d29",
        "stroke-width": 1.5,
      });
      circle.append(svgElement("title", {}, chartText(`${zone} ${formatTime(reading.timestamp)}: ${humidity}% RH`)));
      chart.append(circle);
    });
  });
}

function renderHumidity(humidity) {
  const readings = Array.isArray(humidity.readings) ? humidity.readings : [];
  const readingZones = [...new Set(readings.map((reading) => reading.zone))];
  const declaredZones = Array.isArray(humidity.zones) ? humidity.zones : [];
  const zones = declaredZones.length
    ? [...new Set(declaredZones.map((zone) => readingZones.find((candidate) => candidate.toLowerCase() === String(zone).toLowerCase()) || zone))]
    : readingZones;
  const select = $("#zone-select");
  const selected = state.humidityZone;
  select.replaceChildren(new Option("All zones", "All"));
  zones.forEach((zone) => select.add(new Option(zone, zone)));
  state.humidityZone = selected === "All" || zones.includes(selected) ? selected : "All";
  select.value = state.humidityZone;

  const zoneContainer = $("#humidity-zones");
  if (!zones.length) {
    const card = element("div", "zone-card");
    card.append(element("span", "", "Awaiting readings"), element("strong", "", "--"), element("small", "", "No replay has run"));
    zoneContainer.replaceChildren(card);
  } else {
    const fragment = document.createDocumentFragment();
    zones.forEach((zone) => {
      const rows = readings.filter((reading) => reading.zone === zone);
      const latest = rows[rows.length - 1];
      if (!latest) return;
      const humidity = Number(latest.humidity) || 0;
      const level = humidity >= 90 ? "critical" : humidity >= 80 ? "warning" : "normal";
      const card = element("div", `zone-card ${level}`);
      card.append(
        element("span", "", zone),
        element("strong", "", `${formatNumber(humidity, 1)}%`),
        element("small", "", `${formatTime(latest.timestamp)} / ${level === "normal" ? "Below warning" : level}`)
      );
      fragment.append(card);
    });
    zoneContainer.replaceChildren(fragment);
  }
  drawChart(state.humidityZone === "All" ? readings : readings.filter((reading) => reading.zone === state.humidityZone));
  renderIssues(humidity.issues || []);
}

async function closeIssue(uid, input, button) {
  const comment = input.value.trim();
  if (!comment) {
    input.focus();
    showToast("Enter a resolution comment before closing the issue.", true);
    return;
  }
  button.disabled = true;
  input.disabled = true;
  button.textContent = "Closing...";
  try {
    const result = await api("/api/issues/close", {
      method: "POST",
      body: { uid, comment },
    });
    showToast(result.alreadyClosed ? "Issue was already closed; its original resolution was preserved." : "Issue closed with an audit comment.");
    await refreshOverview();
  } catch (error) {
    showToast(`Issue could not be closed: ${error.message}`, true);
    button.disabled = false;
    input.disabled = false;
    button.textContent = "Close issue";
  }
}

function renderIssues(issues) {
  const list = $("#issue-list");
  const open = issues.filter((issue) => issue.status === "Open").length;
  $("#issue-count").textContent = `${open} open / ${issues.length} total`;
  if (!issues.length) {
    const hasReadings = state.overview && state.overview.humidity && state.overview.humidity.readings && state.overview.humidity.readings.length;
    list.replaceChildren(element("div", "empty-state compact", hasReadings ? "No threshold issues exist for these readings." : "Replay the custom dataset to create threshold-based issues."));
    return;
  }
  const fragment = document.createDocumentFragment();
  issues.forEach((issue) => {
    const closed = issue.status === "Closed";
    const severity = issue.severity === "critical" ? "critical" : "high";
    const card = element("article", `issue-card ${severity}${closed ? " closed" : ""}`);
    const top = element("div", "issue-topline");
    top.append(element("strong", "", issue.message || `${issue.zone} humidity alert`));
    top.append(element("span", "", `${formatNumber(issue.humidity, 1)}% RH`));
    card.append(top);
    card.append(element("p", "issue-meta", `${issue.zone || "--"} / ${formatTime(issue.createdAt)} / ${issue.status || "Open"} / ${issue.uid || "No UID"}`));
    if (closed) {
      card.append(element("p", "issue-comment", `Resolution: ${issue.comment || "Closed"}`));
    } else {
      const form = document.createElement("form");
      form.className = "close-form";
      const label = element("label", "sr-only", `Resolution comment for ${issue.uid}`);
      const inputId = `resolution-${issue.uid}`;
      label.htmlFor = inputId;
      const input = document.createElement("input");
      input.id = inputId;
      input.dataset.issueInput = issue.uid;
      input.value = "Inspected zone and verified a normal follow-up reading";
      input.maxLength = 1000;
      input.required = true;
      const button = element("button", "button secondary-button", "Close issue");
      button.type = "submit";
      form.append(label, input, button);
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        closeIssue(issue.uid, input, button);
      });
      card.append(form);
    }
    fragment.append(card);
  });
  list.replaceChildren(fragment);
}

async function runHumidity(kind) {
  const replay = kind === "replay";
  const button = replay ? $("#replay-button") : $("#live-button");
  const other = replay ? $("#live-button") : $("#replay-button");
  const message = $("#humidity-message");
  button.disabled = true;
  other.disabled = true;
  button.textContent = replay ? "Replaying..." : "Reading...";
  message.classList.remove("error");
  message.textContent = replay ? "Reading the local CSV and applying thresholds..." : "Requesting live humidity through SCO...";
  try {
    const result = await api(`/api/humidity/${kind}`, { method: "POST", body: {} });
    renderHumidity(result);
    message.textContent = replay
      ? `Replay complete: ${formatNumber(result.addedReadings)} new readings and ${formatNumber(result.addedIssues)} new issues. Existing issues were preserved.`
      : "Live humidity request completed. Review the latest readings and issues.";
    await refreshOverview();
  } catch (error) {
    message.textContent = error.message;
    message.classList.add("error");
  } finally {
    button.disabled = false;
    button.textContent = replay ? "Replay dataset" : "Read live";
    other.disabled = false;
    if (state.mode === "offline") {
      $("#live-button").disabled = true;
    }
  }
}

function initialize() {
  $("#lot-form").addEventListener("submit", (event) => {
    event.preventDefault();
    findLot();
  });
  $("#supplier-search").addEventListener("input", renderSuppliers);
  document.querySelectorAll("[data-sort]").forEach((button) => {
    button.addEventListener("click", () => {
      const key = button.dataset.sort;
      if (state.supplierSort.key === key) {
        state.supplierSort.direction = state.supplierSort.direction === "asc" ? "desc" : "asc";
      } else {
        state.supplierSort = { key, direction: key === "name" ? "asc" : "desc" };
      }
      renderSuppliers();
    });
  });
  $("#zone-select").addEventListener("change", (event) => {
    state.humidityZone = event.target.value;
    if (state.overview && state.overview.humidity) {
      const readings = state.overview.humidity.readings || [];
      drawChart(state.humidityZone === "All" ? readings : readings.filter((reading) => reading.zone === state.humidityZone));
    }
  });
  $("#replay-button").addEventListener("click", () => runHumidity("replay"));
  $("#live-button").addEventListener("click", () => runHumidity("live"));
  $("#live-button").disabled = true;
  refreshHealth();
  refreshOverview();
  findLot();
}

initialize();
