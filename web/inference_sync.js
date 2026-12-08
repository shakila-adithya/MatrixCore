(() => {
  const ENGINES = ["Sequential", "Broadcast Parallel", "Systolic"];
  const ERRORS = ["", "Invalid engine", "Invalid Iris example", "Switches are settling",
    "Inference busy", "Conflicting board buttons", "Control source refused", "Legacy UART error",
    "UART framing error", "UART checksum error", "UART receive timeout", "Malformed UART frame"];

  function mount({ panel, classes, pollMs = 100, onState, api = fetch }) {
    const find = id => panel.querySelector("#" + id);
    const fields = [...panel.querySelectorAll("[data-quantized]")];
    const scores = [...panel.querySelectorAll("[data-score]")];
    const runButton = find("fpgaRun");
    const renderText = (node, value) => { if (node.textContent !== value) node.textContent = value; };

    let view = { connection: "connecting", snapshot: null };
    let draft = null, applying = null, operation = null, runQueued = null;
    let timer, active = false, stopped = false, message = "";
    const snapshot = () => view.connection === "connected" ? view.snapshot : null;
    const writable = () => {
      const state = snapshot();
      return Boolean(state && !state.board_active && !state.handoff_pending && !state.busy &&
        !runQueued && operation !== "run");
    };
    const inputs = () => (draft?.inputs || applying?.inputs || snapshot()?.inputs || []).slice();
    const engine = () => draft?.engine ?? applying?.engine ?? snapshot()?.engine;

    function render() {
      const state = snapshot();
      const edit = writable();
      const waiting = Boolean(draft || applying);
      panel.hidden = false;
      renderText(find("fpgaConnection"), view.connection === "connected" ? "FPGA connected" :
        view.connection === "connecting" ? "Connecting to FPGA" : "FPGA disconnected · reconnecting");
      renderText(find("fpgaControl"), !state ? "Control source unavailable" :
        (state.board_active ? "Board Control" : "PC Control") + (state.handoff_pending ? " · switching" : ""));
      renderText(find("fpgaEngine"), state ? ENGINES[state.engine] || "Reserved engine" : "—");
      const result = state?.result_present ? state : null;
      const busy = state?.busy || runQueued || operation === "run";
      renderText(find("fpgaResultState"), busy ? "Inference busy" : !result ? "Result unavailable" :
        result.result_current ? "Result complete" : "Stale result");
      renderText(find("fpgaClass"), result ? classes[result.decision] : "—");
      renderText(find("fpgaCycles"), result ?
        `${result.cycles} cycles · layers ${result.cycles_l1} / ${result.cycles_l2}` : "—");
      scores.forEach((field, i) => renderText(field, result ? String(result.scores[i]) : "—"));

      const shown = edit && waiting ? inputs() : state?.inputs;
      fields.forEach((field, i) => {
        field.disabled = !edit;
        if (!edit || field !== field.ownerDocument.activeElement || waiting) {
          field.value = shown ? shown[i] : "";
        }
      });
      renderText(find("fpgaCommitted"), state ? state.inputs.join(", ") : "—");
      renderText(find("fpgaPending"), waiting ? "Applying configuration…" : "");
      const boardError = state?.last_error
        ? ERRORS[state.last_error] || `FPGA error ${state.last_error}` : "";
      renderText(find("fpgaError"), [message, view.error, boardError].filter(Boolean).join(" · "));
      runButton.disabled = !edit || waiting || state.engine > 2;
      onState(state, edit, view.generation);
    }

    async function read(path, body) {
      const options = { cache: "no-store", signal: AbortSignal.timeout(10000) };
      if (body) Object.assign(options, {
        method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body)
      });
      const response = await api(path, options);
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || "FPGA request failed");
      return data;
    }

    function schedule(delay) {
      clearTimeout(timer);
      if (!active && !stopped) timer = setTimeout(cycle, delay);
    }

    async function cycle() {
      if (active || stopped) return;
      active = true;
      try {
        if (draft) {
          applying = draft;
          draft = null;
          operation = "configure";
          render();
          const data = await read("/configuration", applying);
          if (draft && draft.generation === applying.generation && draft.revision === applying.revision) {
            draft.revision = data.snapshot.config_revision;
          }
          view = data;
          message = "";
        } else if (runQueued) {
          const run = runQueued;
          runQueued = null;
          operation = "run";
          render();
          await read("/forward", run);
          view = await read("/state");
          message = "";
        } else {
          view = await read("/state");
          const state = snapshot();
          if ((draft || runQueued) && (!state || state.board_active || state.handoff_pending || state.busy)) {
            draft = null;
            runQueued = null;
            message = "PC Control changed before the command was sent";
          }
        }
      } catch (error) {
        draft = null;
        runQueued = null;
        if (operation) {
          message = error.message;
          try {
            view = await read("/state");
          } catch {
            view = { connection: "disconnected", snapshot: null };
          }
        } else {
          view = { connection: "disconnected", snapshot: null, error: error.message };
        }
      } finally {
        applying = null;
        operation = null;
        active = false;
        if (!stopped) {
          render();
          schedule(draft || runQueued ? 0 : pollMs);
        }
      }
    }

    function edit(nextInputs, nextEngine) {
      if (!writable()) return;
      if (![0, 1, 2].includes(nextEngine)) {
        message = "Select a matrix engine before applying inputs";
        render();
        return;
      }
      const state = snapshot();
      draft = { inputs: nextInputs.slice(), engine: nextEngine,
        revision: state.config_revision, generation: view.generation };
      message = "";
      render();
      schedule(100);
    }

    fields.forEach((field, i) => {
      field.addEventListener("change", () => {
        if (!writable()) return;
        const value = field.valueAsNumber;
        if (!Number.isInteger(value) || value < -128 || value > 127) {
          field.value = inputs()[i];
          message = "Enter a signed integer from −128 to 127";
          render();
          return;
        }
        const next = inputs();
        next[i] = value;
        edit(next, engine());
      });
    });
    runButton.addEventListener("click", () => {
      if (!writable() || draft || applying || snapshot().engine > 2) return;
      const state = snapshot();
      runQueued = { x: state.inputs.slice(), engine: state.engine,
        revision: state.config_revision, generation: view.generation };
      message = "";
      render();
      schedule(0);
    });

    return {
      edit, inputs, engine,
      start() { render(); schedule(0); },
      stop() { stopped = true; clearTimeout(timer); panel.hidden = true; },
    };
  }

  window.MatrixCoreSync = { mount };
})();
