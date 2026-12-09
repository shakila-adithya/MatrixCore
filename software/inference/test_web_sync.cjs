const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const assert = require("node:assert/strict");
const { test } = require("node:test");
const { createContext, runInContext, runInNewContext } = require("node:vm");

const source = readFileSync(join(__dirname, "../../web/inference_sync.js"), "utf8");

function board(overrides = {}) {
  return { connection: "connected", generation: 1, snapshot: {
    board_active: false, handoff_pending: false, busy: false, result_present: true,
    result_current: true, inputs: [-128, 127, -1, 1], engine: 2, last_error: 0,
    config_revision: 3, state_revision: 20, result_id: 2, decision: 0,
    scores: [4524, -1084, -3394], cycles: 30, cycles_l1: 14, cycles_l2: 14,
    ...overrides,
  } };
}

function fixture(first) {
  let response = first, next, error = null, disconnected = false;
  const calls = [], nodes = new Map(), selected = [];
  const element = () => ({
    value: "", textContent: "", disabled: false, ownerDocument: { activeElement: null },
    addEventListener(event, callback) { this[event] = callback; },
    get valueAsNumber() { return this.value === "" ? NaN : Number(this.value); },
  });
  const fields = Array.from({ length: 4 }, element);
  const scores = Array.from({ length: 3 }, element);
  const panel = {
    hidden: true,
    querySelector(key) {
      if (!nodes.has(key)) nodes.set(key, element());
      return nodes.get(key);
    },
    querySelectorAll(key) { return key === "[data-quantized]" ? fields : scores; },
  };
  const vm = {
    window: {}, AbortSignal,
    setTimeout(fn) { next = fn; return fn; },
    clearTimeout() { next = null; },
  };
  runInNewContext(source, vm);
  const control = vm.window.MatrixCoreSync.mount({
    panel, classes: ["setosa", "versicolor", "virginica"],
    onState(state, canEdit) { selected.push({ state, canEdit }); },
    async api(path, options) {
      const body = options.body ? JSON.parse(options.body) : null;
      calls.push({ path, body });
      if (disconnected) throw new Error("Network unavailable");
      if (path !== "/state" && error) {
        const message = error;
        error = null;
        return { ok: false, json: async () => ({ error: message }) };
      }
      if (path === "/configuration") {
        response = { ...response, snapshot: { ...response.snapshot,
          inputs: body.inputs, engine: body.engine, config_revision: body.revision + 1,
          result_current: false,
        } };
      }
      if (path === "/forward") {
        response.snapshot = { ...response.snapshot, result_current: true, result_id: 3 };
      }
      const result = structuredClone(response);
      return { ok: true, json: async () => result };
    },
  });
  control.start();
  return { control, panel, fields, scores, calls, selected,
    node: id => panel.querySelector("#" + id),
    async step() { assert.ok(next, "expected scheduled UI polling or command"); await next(); },
    state(value) { response = value; },
    error(value) { error = value; },
    offline(value) { disconnected = value; },
  };
}

test("polls authoritative board inputs and renders busy, stale, disconnect and reconnect", async () => {
  const t = fixture(board({ board_active: true, busy: true, last_error: 9, engine: 1 }));
  assert.equal(t.node("fpgaRun").disabled, true);
  await t.step();
  assert.equal(t.node("fpgaConnection").textContent, "FPGA connected");
  assert.equal(t.node("fpgaControl").textContent, "Board Control");
  assert.equal(t.node("fpgaEngine").textContent, "Broadcast Parallel");
  assert.equal(t.node("fpgaResultState").textContent, "Inference busy");
  assert.equal(t.node("fpgaError").textContent, "UART checksum error");
  assert.deepEqual(t.fields.map(field => field.value), [-128, 127, -1, 1]);
  assert.ok(t.fields.every(field => field.disabled));
  assert.deepEqual(t.scores.map(field => field.textContent), ["4524", "-1084", "-3394"]);
  assert.equal(t.node("fpgaClass").textContent, "setosa");
  assert.match(t.node("fpgaCycles").textContent, /30 cycles/);
  t.node("fpgaRun").click();
  t.control.edit([0, 0, 0, 0], 0);
  t.state(board({ board_active: true, result_current: false, inputs: [4, -5, 6, 7], decision: 2 }));
  await t.step();
  assert.equal(t.node("fpgaResultState").textContent, "Stale result");
  assert.equal(t.node("fpgaClass").textContent, "virginica");
  assert.deepEqual(t.fields.map(field => field.value), [4, -5, 6, 7]);
  t.offline(true);
  await t.step();
  assert.match(t.node("fpgaConnection").textContent, /disconnected.*reconnecting/i);
  assert.ok(t.scores.every(field => field.textContent === "—"));
  assert.equal(t.node("fpgaClass").textContent, "—");
  t.offline(false);
  t.state({ ...board({ board_active: true, inputs: [9, 8, 7, 6] }), generation: 2 });
  await t.step();
  assert.deepEqual(t.fields.map(field => field.value), [9, 8, 7, 6]);
  assert.equal(t.node("fpgaResultState").textContent, "Result complete");
  assert.equal(t.node("fpgaError").textContent, "");
  assert.ok(t.calls.every(call => call.path === "/state"));
  t.control.stop();
  assert.ok(t.panel.hidden);
});

test("signed input and engine edits apply without running until explicit Run", async () => {
  const t = fixture(board());
  await t.step();
  assert.equal(t.node("fpgaControl").textContent, "PC Control");
  assert.equal(t.node("fpgaRun").disabled, false);
  t.fields[1].value = -42;
  t.fields[1].change();
  t.control.edit(t.control.inputs(), 0);
  assert.equal(t.node("fpgaRun").disabled, true);
  t.node("fpgaRun").click();
  await t.step();
  assert.deepEqual(t.calls, [{ path: "/state", body: null },
    { path: "/configuration", body: { inputs: [-128, -42, -1, 1], engine: 0, revision: 3, generation: 1 } }]);
  assert.equal(t.node("fpgaEngine").textContent, "Sequential");
  assert.equal(t.node("fpgaResultState").textContent, "Stale result");
  t.node("fpgaRun").click();
  await t.step();
  assert.deepEqual(t.calls.at(-2), { path: "/forward", body: {
    x: [-128, -42, -1, 1], engine: 0, revision: 4, generation: 1,
  } });
  assert.equal(t.node("fpgaResultState").textContent, "Result complete");
});

test("reports rejected edits, reads fresh state, and never replays an edit", async () => {
  const t = fixture(board());
  await t.step();
  t.control.edit([10, 20, 30, 40], 0);
  t.error("FPGA configuration revision changed");
  t.state(board({ config_revision: 4, handoff_pending: true }));
  await t.step();
  await t.step();
  assert.equal(t.calls.filter(call => call.path === "/configuration").length, 1);
  assert.equal(t.node("fpgaControl").textContent, "PC Control · switching");
  assert.equal(t.node("fpgaRun").disabled, true);
  assert.match(t.node("fpgaError").textContent, /revision changed/);
  assert.deepEqual(t.fields.map(field => field.value), [-128, 127, -1, 1]);
});

test("a new board result plays the full walkthrough without a Play click", async () => {
  function element() {
    return {
      children: [], textContent: "", value: "1",
      classList: { add() {}, remove() {}, toggle() {} },
      appendChild(child) { this.children.push(child); },
      replaceChildren() { this.children = []; },
      setAttribute() {},
      querySelector() { return this.label ??= element(); },
    };
  }
  const elements = new Map();
  const getElementById = id => {
    if (!elements.has(id)) elements.set(id, element());
    return elements.get(id);
  };
  const document = { getElementById, createElement: element, createElementNS: element,
    querySelectorAll: () => [] };
  let onState;
  const window = { matrixCoreMode: { sync: true }, MatrixCoreSync: {
    mount(options) { onState = options.onState; return { start() {} }; },
  } };
  let time = 0;
  const context = createContext({ window, document, clearTimeout,
    performance: { now: () => time },
    requestAnimationFrame: frame => setImmediate(() => frame(time += 10000)),
  });
  for (const name of ["model.js", "app.js"]) {
    runInContext(readFileSync(join(__dirname, "../../web", name), "utf8"), context);
  }
  const display = id => getElementById(id).textContent;
  const state = board({ board_active: true, hidden: [36, 12, -1, 0] }).snapshot;
  onState({ ...state, result_id: 0, result_present: false, result_current: false }, false, 1);
  assert.equal(display("layerTitle"), "Ready");
  onState(state, false, 1);
  assert.equal(display("layerTitle"), "Layer 1: multiply");
  assert.equal(display("play"), "Pause");
  onState(state, false, 1);
  for (let i = 0; i < 40 && display("play") === "Pause"; i++) {
    await new Promise(resolve => setImmediate(resolve));
  }
  assert.equal(display("play"), "Play");
  assert.equal(display("layerTitle"), "FPGA inference complete");
  assert.match(getElementById("say").innerHTML, /Highest score wins: <b>setosa/);
  assert.match(getElementById("say").innerHTML, /4524/);
  getElementById("reset").onclick();
  onState(state, false, 1);
  assert.equal(display("layerTitle"), "Ready");
  onState({ ...state, result_id: 3, decision: 1, scores: [-12, 81, 23] }, false, 1);
  assert.equal(display("play"), "Pause");
  onState({ ...state, result_id: 3, result_current: false }, false, 1);
  assert.equal(display("layerTitle"), "Ready");
  onState(state, false, 2);
  assert.equal(display("layerTitle"), "Ready");
  onState(null, false, 2);
  assert.equal(display("layerTitle"), "Ready");
});
