(() => {
  // ---- The network: 4 inputs -> 4 hidden neurons (ReLU) -> 2 outputs ------
  // Both weight matrices are padded to 4x4, the size MatrixCore works on.
  // Story: "Should I take an umbrella?"  Each reading is measured against a
  // typical day: 0 = typical, negative = less than usual, positive = more.
  const INPUTS = ["Cloud cover", "Humidity", "Temperature", "Wind"];
  const ENDS = [["clear", "overcast"], ["dry", "damp"], ["cold", "hot"], ["calm", "strong"]];
  const HIDDEN = ["Rain clouds", "Damp air", "Stormy", "Nice day"];
  const CHOICES = ["Take umbrella", "Leave it home"];

  //            cloud humid temp wind
  const W1 = [
    [ 2,  2, -1,  1],   // Rain clouds: cloudy, humid, cool, a little windy
    [ 1,  2, -2, -1],   // Damp air:    humid and cool, calm
    [ 2, -1, -1,  3],   // Stormy:      cloudy and very windy
    [-2, -1,  2, -1],   // Nice day:    clear, dry, warm and calm
  ];
  //            rain damp storm nice
  const W2 = [
    [ 3,  2,  2, -1],   // Take umbrella:  rain, damp air and storm; a nice day lowers it
    [-1, -1, -1,  2],   // Leave it home:  a nice day; rain, damp air and storm lower it
    [ 0,  0,  0,  0],   // padding: the engine works on 4x4
    [ 0,  0,  0,  0],
  ];
  const weights = [W1, W2];
  const x = [3, 2, -1, 1];

  const matVec = (W, v) => W.map(row => row.reduce((s, w, i) => s + w * v[i], 0));
  const relu = v => Math.max(0, v);
  const fmt = n => (n < 0 ? `(−${-n})` : `${n}`);
  const minus = n => (n < 0 ? `−${-n}` : `${n}`);
  const nameOf = (L, j) => (L === 0 ? HIDDEN[j] : CHOICES[j]);

  // ---- Diagram -----------------------------------------------------------
  const NS = "http://www.w3.org/2000/svg";
  const COL_X = [150, 380, 590];
  const yRow = i => 70 + i * 90;
  const yOut = i => 160 + i * 100;
  const pos = [
    x.map((_, i) => [COL_X[0], yRow(i)]),
    [0, 1, 2, 3].map(i => [COL_X[1], yRow(i)]),
    [0, 1].map(i => [COL_X[2], yOut(i)]),
  ];

  const svg = document.getElementById("net");
  const el = (name, attrs = {}, parent = svg) => {
    const n = document.createElementNS(NS, name);
    for (const k in attrs) n.setAttribute(k, attrs[k]);
    parent.appendChild(n);
    return n;
  };
  const label = (text, attrs) => { const t = el("text", attrs); t.textContent = text; return t; };

  ["Weather", "Hidden layer", "Decision"].forEach((t, c) =>
    label(t, { x: COL_X[c], y: 26, "text-anchor": "middle", class: "colLabel" }));

  const lineGroup = el("g");
  const links = [[], []]; // links[layer][to][from]
  for (let L = 0; L < 2; L++) {
    pos[L + 1].forEach((to, j) => {
      links[L][j] = pos[L].map((from, i) => {
        const w = weights[L][j][i];
        return el("line", {
          x1: from[0], y1: from[1], x2: to[0], y2: to[1],
          stroke: w >= 0 ? "var(--pos)" : "var(--neg)",
          "stroke-width": w === 0 ? 0 : 0.6 + Math.abs(w) * 0.9,
          "stroke-linecap": "round",
          opacity: 0.22,
        }, lineGroup);
      });
    });
  }

  const pulseGroup = el("g");

  const nodes = pos.map(col => col.map(([cx, cy]) => {
    const g = el("g");
    el("circle", { cx, cy, r: 24, fill: "var(--paper)", stroke: "var(--ink)", "stroke-width": 1 }, g);
    const fill = el("circle", { cx, cy, r: 23, fill: "var(--pos)", "fill-opacity": 0 }, g);
    const ring = el("circle", { cx, cy, r: 29, fill: "none", stroke: "var(--ink)", "stroke-width": 1.5, opacity: 0 }, g);
    const txt = el("text", { x: cx, y: cy, class: "nodeVal" }, g);
    return { fill, ring, txt };
  }));

  // names next to the nodes
  pos[0].forEach(([cx, cy], i) => label(INPUTS[i], { x: cx - 36, y: cy, "text-anchor": "end", class: "tag" }));
  pos[1].forEach(([cx, cy], i) => label(HIDDEN[i], { x: cx, y: cy + 40, "text-anchor": "middle", class: "tag" }));
  const outTags = pos[2].map(([cx, cy], i) => label(CHOICES[i], { x: cx + 38, y: cy, class: "tag" }));

  const SCALE = [4, 12, 40];
  function showNode(c, i, value, visible = true) {
    const n = nodes[c][i];
    if (!visible) { n.txt.textContent = ""; n.fill.setAttribute("fill-opacity", 0); return; }
    const v = Math.round(value);
    n.txt.textContent = minus(v);
    n.fill.setAttribute("fill", v < 0 ? "var(--neg)" : "var(--pos)");
    n.fill.setAttribute("fill-opacity", Math.min(0.85, Math.abs(v) / SCALE[c] * 0.85));
  }

  function resetView() {
    x.forEach((v, i) => showNode(0, i, v));
    nodes[1].forEach((_, i) => showNode(1, i, 0, false));
    nodes[2].forEach((_, i) => showNode(2, i, 0, false));
    nodes[2].forEach(n => n.ring.setAttribute("opacity", 0));
    outTags.forEach(t => t.classList.remove("win"));
    links.flat(2).forEach(l => l.setAttribute("opacity", 0.22));
    pulseGroup.replaceChildren();
  }

  // ---- Side panel --------------------------------------------------------
  const $ = id => document.getElementById(id);
  const say = t => { $("say").textContent = t; };
  const title = t => { $("layerTitle").textContent = t; };
  const note = t => { $("note").textContent = t; };

  function markStep(active) {
    [...$("steps").children].forEach((li, i) => {
      li.className = i < active ? "done" : i === active ? "active" : "";
    });
  }

  function cell(text, cls = "") {
    const d = document.createElement("div");
    d.textContent = text;
    d.className = cls;
    return d;
  }

  // Draws  weights × vector = result.  res[i] may be null (not computed yet).
  function drawEquation({ W, v, res, row = -1, padRows = [], names }) {
    const isOn = r => (Array.isArray(row) ? row.includes(r) : r === row);
    $("capW").textContent = names.w;
    $("capX").textContent = names.x;
    $("capZ").textContent = names.z;

    const m = $("matrix"); m.replaceChildren();
    W.forEach((r, ri) => r.forEach(w => {
      const tone = padRows.includes(ri) || w === 0 ? "dim" : w > 0 ? "pos" : "neg";
      m.appendChild(cell(minus(w), tone + (isOn(ri) ? " on" : "")));
    }));

    const vec = $("vector"); vec.replaceChildren();
    v.forEach((a, i) => vec.appendChild(cell(minus(a), (i < 0 ? "" : "") + (a < 0 ? "neg" : ""))));

    const out = $("result"); out.replaceChildren();
    res.forEach((a, i) => {
      const dim = padRows.includes(i);
      const cls = (a === null ? "dim" : dim ? "dim" : a < 0 ? "neg" : "") + (isOn(i) ? " on" : "");
      out.appendChild(cell(a === null ? "·" : minus(a), cls));
    });
  }

  const NAMES1 = { w: "Layer 1 weights", x: "Readings", z: "Neurons" };
  const NAMES2 = { w: "Layer 2 weights", x: "Neurons", z: "Scores" };
  const EMPTY = [null, null, null, null];

  // ---- Timing helpers (pausable, cancellable) -----------------------------
  let runId = 0;
  let paused = false;
  const speed = () => parseFloat($("speed").value);
  const ease = t => (t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2);
  class Cancelled extends Error {}

  function tween(ms, fn, id, linear = false) {
    ms = ms / speed();
    return new Promise((resolve, reject) => {
      let elapsed = 0, last = performance.now();
      const frame = now => {
        if (id !== runId) return reject(new Cancelled());
        if (!paused) elapsed += now - last;
        last = now;
        const t = Math.min(1, elapsed / ms);
        fn(linear ? t : ease(t));
        t < 1 ? requestAnimationFrame(frame) : resolve();
      };
      requestAnimationFrame(frame);
    });
  }
  const wait = (ms, id) => tween(ms, () => {}, id);

  // ---- Stages ------------------------------------------------------------
  let h = [];  // hidden values before ReLU
  let y = [];  // output scores

  function pulse(from, to, color) {
    const c = el("circle", { r: 4, fill: color, cx: from[0], cy: from[1] }, pulseGroup);
    return t => {
      c.setAttribute("cx", from[0] + (to[0] - from[0]) * t);
      c.setAttribute("cy", from[1] + (to[1] - from[1]) * t);
      c.setAttribute("opacity", t > 0 && t < 1 ? 1 : 0);
    };
  }

  // ---- The three matrix engines, as animations ---------------------------
  // Cycle counts are for one 4x4 multiply, measured in simulation.
  const ENGINES = {
    sequential: {
      cycles: 96,
      note: "One multiply-accumulate unit is reused, one neuron after another.",
    },
    parallel: {
      cycles: 6,
      note: "Every neuron has its own multipliers, so all run at the same time.",
    },
    systolic: {
      cycles: 12,
      note: "Readings move through a grid in a wave, and each cell keeps a running sum.",
    },
  };
  let engineMode = "systolic"; // what the board is built with by default

  const clamp01 = v => Math.max(0, Math.min(1, v));
  const setLinks = (L, j, opacity) => links[L][j].forEach(l => l.setAttribute("opacity", opacity));
  const pulseColor = w => (w >= 0 ? "var(--pos)" : "var(--neg)");

  async function multiplyLayer(L, input, id) {
    const W = weights[L];
    const names = L === 0 ? NAMES1 : NAMES2;
    const pad = L === 1 ? [2, 3] : [];
    const n = pos[L + 1].length;
    const rows = [...Array(n).keys()];
    const totals = rows.map(j => W[j].reduce((s, w, i) => s + w * input[i], 0));
    const res = [null, null, null, null];
    if (L === 1) { res[2] = 0; res[3] = 0; }
    const draw = row => drawEquation({ W, v: input, res, row, padRows: pad, names });

    if (engineMode === "sequential") {
      // one neuron after the other
      for (const j of rows) {
        const terms = W[j].map((w, i) => `${fmt(w)}×${fmt(input[i])}`).join(" + ");
        say(`${nameOf(L, j)}\n= ${terms} = ${minus(totals[j])}`);
        draw(j);
        setLinks(L, j, 0.9);
        const moves = W[j].map((w, i) => pulse(pos[L][i], pos[L + 1][j], pulseColor(w)));
        await tween(650, t => moves.forEach(m => m(t)), id);
        pulseGroup.replaceChildren();
        await tween(350, t => showNode(L + 1, j, totals[j] * t), id);
        setLinks(L, j, 0.22);
        res[j] = totals[j];
        draw(-1);
      }
    } else if (engineMode === "parallel") {
      // every neuron at the same moment
      say(`All ${n} ${L === 0 ? "neurons" : "scores"} at once,\neach with its own multipliers.`);
      draw(rows);
      rows.forEach(j => setLinks(L, j, 0.9));
      const moves = rows.flatMap(j => W[j].map((w, i) => pulse(pos[L][i], pos[L + 1][j], pulseColor(w))));
      await tween(650, t => moves.forEach(m => m(t)), id);
      pulseGroup.replaceChildren();
      await tween(350, t => rows.forEach(j => showNode(L + 1, j, totals[j] * t)), id);
      rows.forEach(j => { setLinks(L, j, 0.22); res[j] = totals[j]; });
      draw(-1);
    } else {
      // systolic: values enter staggered, running sums build up diagonally
      const STEP = 140, TRAVEL = 450;
      const total = TRAVEL + (INPUTS.length - 1 + n - 1) * STEP;
      say(`Values enter in a staggered wave.\nEach cell keeps a running sum.`);
      draw(rows);
      const items = rows.flatMap(j => W[j].map((w, i) => ({
        j, i, delay: (i + j) * STEP, move: pulse(pos[L][i], pos[L + 1][j], pulseColor(w)),
      })));
      await tween(total, t => {
        const ms = t * total;
        items.forEach(it => {
          const p = clamp01((ms - it.delay) / TRAVEL);
          it.move(p);
          links[L][it.j][it.i].setAttribute("opacity", p > 0 && p < 1 ? 0.9 : 0.22);
        });
        rows.forEach(j => {
          let partial = 0;
          W[j].forEach((w, i) => { if (ms - (i + j) * STEP >= TRAVEL) partial += w * input[i]; });
          showNode(L + 1, j, partial);
        });
      }, id, true);
      pulseGroup.replaceChildren();
      rows.forEach(j => { showNode(L + 1, j, totals[j]); res[j] = totals[j]; });
      draw(-1);
    }
    return totals;
  }

  const stages = [
    async id => {
      markStep(0);
      title("Layer 1: multiply");
      note(ENGINES[engineMode].note);
      h = await multiplyLayer(0, x, id);
    },
    async id => {
      markStep(1);
      title("ReLU: drop negatives");
      const neg = h.map((v, i) => (v < 0 ? i + 1 : null)).filter(Boolean);
      const names = neg.map(n => HIDDEN[n - 1]).join(" and ");
      say(neg.length
        ? `${names} came out negative,\nso ${neg.length > 1 ? "they are" : "it is"} switched off (0).\nThe rest are kept as they are.`
        : "Every neuron is positive,\nso nothing changes.");
      note("A negative neuron means that sign is absent today, so it should not count. ReLU turns it to 0.");
      drawEquation({ W: W1, v: x, res: h, padRows: [], names: NAMES1 });
      await wait(600, id);
      await tween(900, t => h.forEach((v, i) => { if (v < 0) showNode(1, i, v * (1 - t)); }), id);
      drawEquation({ W: W1, v: x, res: h.map(relu), padRows: [], names: NAMES1 });
    },
    async id => {
      markStep(2);
      title("Layer 2: multiply");
      note("Same engine again, now with the layer 2 weights. Only 2 scores are needed, so the last two rows are zero padding.");
      y = await multiplyLayer(1, h.map(relu), id);
    },
    async id => {
      markStep(3);
      title("Result: the decision");
      const win = y[0] >= y[1] ? 0 : 1;
      say(`${CHOICES[0]} scores ${minus(y[0])}.\n${CHOICES[1]} scores ${minus(y[1])}.\nHigher wins: ${CHOICES[win]}.`);
      note("Drag the weather sliders below and watch the decision change.");
      drawEquation({ W: W2, v: h.map(relu), res: [y[0], y[1], 0, 0], padRows: [2, 3], names: NAMES2 });
      nodes[2][win].ring.setAttribute("opacity", 1);
      outTags[win].classList.add("win");
      await wait(300, id);
      markStep(4);
    },
  ];

  // ---- Controller --------------------------------------------------------
  let stage = 0;
  let busy = false;

  function setButtons() {
    $("play").textContent = busy ? (paused ? "Resume" : "Pause") : "Play";
    $("step").disabled = busy;
  }

  async function runStages(untilEnd) {
    const id = ++runId;
    busy = true; paused = false; setButtons();
    try {
      do {
        if (stage >= stages.length) break;
        await stages[stage](id);
        stage++;
        if (untilEnd) await wait(350, id);
      } while (untilEnd && stage < stages.length);
    } catch (e) {
      if (!(e instanceof Cancelled)) throw e;
      return;
    }
    busy = false; setButtons();
  }

  function reset() {
    runId++; busy = false; paused = false; stage = 0;
    resetView();
    markStep(-1);
    title("Ready");
    say("Press Play to send today's weather\nthrough the network.");
    note("Or use Next step to go one stage at a time.");
    drawEquation({ W: W1, v: x, res: EMPTY, names: NAMES1 });
    setButtons();
  }

  $("play").onclick = () => {
    if (busy) { paused = !paused; setButtons(); return; }
    if (stage >= stages.length) reset();
    runStages(true);
  };
  $("step").onclick = () => {
    if (busy) return;
    if (stage >= stages.length) reset();
    runStages(false);
  };
  $("reset").onclick = reset;

  // ---- Optional check against the Python server (CPU or FPGA) ------------
  let checkId = 0;
  async function checkBackend() {
    const mine = ++checkId;
    const badge = $("badge");
    try {
      const r = await fetch("/forward", { method: "POST", body: JSON.stringify({ x }) });
      const d = await r.json();
      if (mine !== checkId) return;
      if (d.error) throw new Error(d.error);
      const h0 = matVec(W1, x);
      const y0 = matVec(W2, h0.map(relu)).slice(0, 2);
      const same = JSON.stringify(h0) === JSON.stringify(d.h) && JSON.stringify(y0) === JSON.stringify(d.y);
      const where = d.backend === "fpga" ? "FPGA (full network)" : "CPU";
      badge.textContent = `computed on ${where} · ${same ? "matches" : "MISMATCH"}`;
      badge.className = "badge " + (same ? "ok" : "bad");
    } catch (e) {
      if (mine !== checkId) return;
      badge.textContent = "computed in browser";
      badge.className = "badge";
    }
  }

  // ---- Engine switch -----------------------------------------------------
  const engineButtons = [...document.querySelectorAll("#engineSeg button")];
  function setEngine(mode) {
    engineMode = mode;
    engineButtons.forEach(b => b.classList.toggle("sel", b.dataset.mode === mode));
    $("cycles").textContent = `${ENGINES[mode].cycles} clock cycles per layer`;
  }
  engineButtons.forEach(b => {
    b.onclick = () => { setEngine(b.dataset.mode); reset(); };
  });
  setEngine(engineMode);

  // ---- Input sliders -----------------------------------------------------
  let rerun;
  x.forEach((v, i) => {
    const lab = document.createElement("label");
    lab.innerHTML = `<div class="row">${INPUTS[i]} <span>${minus(v)}</span></div>`;
    const r = document.createElement("input");
    r.type = "range"; r.min = -4; r.max = 4; r.step = 1; r.value = v;
    r.setAttribute("aria-label", INPUTS[i]);
    r.oninput = () => {
      x[i] = +r.value;
      lab.querySelector("span").textContent = minus(x[i]);
      reset();
      checkBackend();
      clearTimeout(rerun);
      rerun = setTimeout(() => runStages(true), 350);
    };
    lab.appendChild(r);
    lab.insertAdjacentHTML("beforeend", `<div class="ends"><span>${ENDS[i][0]}</span><span>${ENDS[i][1]}</span></div>`);
    $("inputs").appendChild(lab);
  });

  reset();
  checkBackend();
})();
