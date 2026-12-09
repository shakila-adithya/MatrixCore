(() => {
  // boot(model, options) builds the whole animation for one model. It can be called again with
  // another model (the training page does that with the weights the FPGA just learned): the
  // previous run is cancelled and every element is rebuilt.
  //   options.raw       flower measurements (cm) to start with
  //   options.autoplay  start the animation straight away
  let cancelPrevious = null;
  function boot(M, options = {}) {
  if (cancelPrevious) cancelPrevious();
  // ---- The network: 4 measurements -> 4 hidden neurons (ReLU) -> 3 species ----
  // Everything about the model (weights, biases, scaling, names, accuracy) comes from
  // model.js, which is generated from software/inference/nn_model.json. Both weight matrices are
  // padded to 4x4, the size MatrixCore works on.
  const INPUTS = M.features.map(f => f.name);
  const HIDDEN = M.hidden_names;
  const CLASSES = M.classes;
  const SHIFT = M.layer1.shift;
  const pad4 = rows => [...rows, ...Array(4 - rows.length).fill([0, 0, 0, 0])];
  const W1 = pad4(M.layer1.weights);
  const W2 = pad4(M.layer2.weights);
  const B1 = M.layer1.bias;
  const B2 = M.layer2.bias;
  const weights = [W1, W2];

  const clampInt = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  // Same arithmetic as quantize_features in software/inference/run_inference.py.
  const quantise = (raw, f) => clampInt(Math.floor(((raw - f.mean) / f.std) * M.input_scale + 0.5), -128, 127);

  let raw = (options.raw || M.examples[1].features).slice();     // measurements in cm
  let x = raw.map((v, i) => quantise(v, M.features[i])); // int8 inputs of the network
  let sync = null;

  const matVec = (W, v) => W.map(row => row.reduce((s, w, i) => s + w * v[i], 0));
  const relu = v => Math.max(0, v);
  const requant = (acc, i) => Math.floor((acc + B1[i]) / 2 ** SHIFT); // (acc + bias) >>> shift
  const argmax = v => v.reduce((best, a, i) => (a > v[best] ? i : best), 0); // ties: lowest index
  const minus = n => (n < 0 ? `−${-n}` : `${n}`);
  const nameOf = (L, j) => (L === 0 ? HIDDEN[j] : CLASSES[j]);

  // ---- Diagram -----------------------------------------------------------
  const NS = "http://www.w3.org/2000/svg";
  const COL_X = [150, 380, 590];
  const yRow = i => 70 + i * 90;
  const yOut = i => 115 + i * 100;
  const pos = [
    [0, 1, 2, 3].map(i => [COL_X[0], yRow(i)]),
    [0, 1, 2, 3].map(i => [COL_X[1], yRow(i)]),
    [0, 1, 2].map(i => [COL_X[2], yOut(i)]),
  ];

  const svg = document.getElementById("net");
  svg.replaceChildren();
  const el = (name, attrs = {}, parent = svg) => {
    const n = document.createElementNS(NS, name);
    for (const k in attrs) n.setAttribute(k, attrs[k]);
    parent.appendChild(n);
    return n;
  };
  const label = (text, attrs) => { const t = el("text", attrs); t.textContent = text; return t; };

  ["Measurements", "Hidden layer", "Species"].forEach((t, c) =>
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
          "stroke-width": w === 0 ? 0 : 0.5 + (Math.abs(w) / 127) * 6,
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
  const outTags = pos[2].map(([cx, cy], i) => label(CLASSES[i], { x: cx + 38, y: cy, class: "tag" }));

  // How big a value must be to fill a node completely. Raw sums are large, the rest is small.
  const SCALE = { input: 100, acc1: 4000, hidden: 64, acc2: 8000, score: 4000 };
  function showNode(c, i, value, scale, visible = true) {
    const n = nodes[c][i];
    if (!visible) { n.txt.textContent = ""; n.fill.setAttribute("fill-opacity", 0); return; }
    const v = Math.round(value);
    const text = minus(v);
    n.txt.textContent = text;
    n.txt.setAttribute("font-size", text.length > 4 ? 12 : text.length > 3 ? 14 : 17);
    n.fill.setAttribute("fill", v < 0 ? "var(--neg)" : "var(--pos)");
    n.fill.setAttribute("fill-opacity", Math.min(0.85, Math.abs(v) / scale * 0.85));
  }

  function resetView() {
    x.forEach((v, i) => showNode(0, i, v, SCALE.input));
    nodes[1].forEach((_, i) => showNode(1, i, 0, 1, false));
    nodes[2].forEach((_, i) => showNode(2, i, 0, 1, false));
    nodes[2].forEach(n => n.ring.setAttribute("opacity", 0));
    outTags.forEach(t => t.classList.remove("win"));
    links.flat(2).forEach(l => l.setAttribute("opacity", 0.22));
    pulseGroup.replaceChildren();
  }

  // ---- Side panel --------------------------------------------------------
  const $ = id => document.getElementById(id);
  if (options.training) {
    $("badge").textContent = "Ready to classify";
    $("badge").className = "badge";
    $("badge").title = "";
  }
  const say = t => { const e = $("say"); e.classList.remove("scores"); e.textContent = t; };
  function sayScores(vals, win, chip, fromBoard) {
    const e = $("say");
    e.classList.add("scores");
    const lo = Math.min(...vals), span = Math.max(1, Math.max(...vals) - lo);
    e.innerHTML = `<span class="lead">${fromBoard ? "FPGA scores" : "Score for each species"}</span>` +
      vals.map((v, j) => `<span class="score${j === win ? " win" : ""}"><b>${CLASSES[j]}</b>` +
        `<i aria-hidden="true"><u style="width:${(8 + 92 * (v - lo) / span).toFixed(1)}%"></u></i>` +
        `<em>${minus(v)}</em></span>`).join("") +
      `<span class="verdict">Highest score wins: <b>${CLASSES[win]}</b>` +
      (chip === null ? "" : ` <small>· 16-bit result: ${CLASSES[chip]}</small>`) + "</span>";
  }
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
    v.forEach(a => vec.appendChild(cell(minus(a), a < 0 ? "neg" : "")));

    const out = $("result"); out.replaceChildren();
    res.forEach((a, i) => {
      const dim = padRows.includes(i);
      const cls = (a === null ? "dim" : dim ? "dim" : a < 0 ? "neg" : "") + (isOn(i) ? " on" : "");
      out.appendChild(cell(a === null ? "·" : minus(a), cls));
    });
  }

  const NAMES1 = { w: "Layer 1 weights", x: "Inputs", z: "Sums" };
  const NAMES1H = { w: "Layer 1 weights", x: "Inputs", z: "Neurons" };
  const NAMES2 = { w: "Layer 2 weights", x: "Neurons", z: "Sums" };
  const NAMES2S = { w: "Layer 2 weights", x: "Neurons", z: "Scores" };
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
  let acc1 = [];    // layer 1 sums
  let hid = [];     // after bias and shift, before ReLU
  let acc2 = [];    // layer 2 sums
  let scores = [];  // layer 2 sums plus bias
  let decision = 0;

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
      note: "Inputs move through a grid in a wave, and each cell keeps a running sum.",
    },
  };
  let engineMode = "systolic"; // what the board is built with by default

  const clamp01 = v => Math.max(0, Math.min(1, v));
  const setLinks = (L, j, opacity) => links[L][j].forEach(l => l.setAttribute("opacity", opacity));
  const pulseColor = w => (w >= 0 ? "var(--pos)" : "var(--neg)");

  async function multiplyLayer(L, input, id) {
    const W = weights[L];
    const names = L === 0 ? NAMES1 : NAMES2;
    const scale = L === 0 ? SCALE.acc1 : SCALE.acc2;
    const n = pos[L + 1].length;
    const rows = [...Array(n).keys()];
    const pad = [...Array(4).keys()].filter(r => r >= n);
    const totals = rows.map(j => W[j].reduce((s, w, i) => s + w * input[i], 0));
    const res = [null, null, null, null];
    pad.forEach(r => { res[r] = 0; });
    const draw = row => drawEquation({ W, v: input, res, row, padRows: pad, names });

    if (engineMode === "sequential") {
      // one neuron after the other
      for (const j of rows) {
        say(`${nameOf(L, j)}\n= sum of 4 products\n= ${minus(totals[j])}`);
        draw(j);
        setLinks(L, j, 0.9);
        const moves = W[j].map((w, i) => pulse(pos[L][i], pos[L + 1][j], pulseColor(w)));
        await tween(650, t => moves.forEach(m => m(t)), id);
        pulseGroup.replaceChildren();
        await tween(350, t => showNode(L + 1, j, totals[j] * t, scale), id);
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
      await tween(350, t => rows.forEach(j => showNode(L + 1, j, totals[j] * t, scale)), id);
      rows.forEach(j => { setLinks(L, j, 0.22); res[j] = totals[j]; });
      draw(-1);
    } else {
      // systolic: values enter staggered, running sums build up diagonally
      const STEP = 140, TRAVEL = 450;
      const total = TRAVEL + (4 - 1 + n - 1) * STEP;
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
          showNode(L + 1, j, partial, scale);
        });
      }, id, true);
      pulseGroup.replaceChildren();
      rows.forEach(j => { showNode(L + 1, j, totals[j], scale); res[j] = totals[j]; });
      draw(-1);
    }
    return totals;
  }

  const stages = [
    async (id, boardResult) => {
      markStep(0);
      title("Layer 1: multiply");
      note(ENGINES[engineMode].note);
      acc1 = await multiplyLayer(0, x, id);
      hid = boardResult ? boardResult.hidden : acc1.map((a, i) => requant(a, i));
    },
    async id => {
      markStep(1);
      title("Bias, shift, ReLU");
      say(`Add each neuron's bias, then shift\nright by ${SHIFT} (divide by ${2 ** SHIFT}) to get back\nto small numbers. Negatives become 0.`);
      note(`Biases: ${B1.map(minus).join(", ")}. The shift keeps every value in the int8 range.`);
      drawEquation({ W: W1, v: x, res: acc1, names: NAMES1 });
      await wait(500, id);
      await tween(900, t => hid.forEach((v, i) => showNode(1, i, acc1[i] + (v - acc1[i]) * t, t < 0.5 ? SCALE.acc1 : SCALE.hidden)), id);
      drawEquation({ W: W1, v: x, res: hid, names: NAMES1H });
      await wait(500, id);
      await tween(700, t => hid.forEach((v, i) => { if (v < 0) showNode(1, i, v * (1 - t), SCALE.hidden); }), id);
      drawEquation({ W: W1, v: x, res: hid.map(relu), names: NAMES1H });
    },
    async (id, boardResult) => {
      markStep(2);
      title("Layer 2: multiply");
      note("Same engine again, with the layer 2 weights. Only 3 sums are needed, so the last row is zero padding.");
      acc2 = await multiplyLayer(1, hid.map(relu), id);
      scores = boardResult ? boardResult.scores : acc2.map((a, j) => a + B2[j]);
      decision = boardResult ? boardResult.decision : argmax(scores);
    },
    async (id, boardResult) => {
      markStep(3);
      title(boardResult ? "FPGA inference complete" : "Result: the species");
      sayScores(scores, decision, chipAnswer, Boolean(boardResult));
      note(boardResult ? "The FPGA reported these scores." :
        `Biases: ${B2.map(minus).join(", ")}. Drag the sliders below and watch the species change.`);
      drawEquation({ W: W2, v: hid.map(relu), res: [...scores, 0], padRows: [3], row: decision, names: NAMES2S });
      await tween(600, t => scores.forEach((s, j) => showNode(2, j, acc2[j] + (s - acc2[j]) * t, SCALE.score)), id);
      nodes[2][decision].ring.setAttribute("opacity", 1);
      outTags[decision].classList.add("win");
      await wait(300, id);
      markStep(4);
    },
  ];

  // ---- Controller --------------------------------------------------------
  let stage = 0;
  let busy = false;
  let showingBoardResult = false;
  let trainingResult = null;

  function setButtons() {
    $("play").textContent = busy ? (paused ? "Resume" : "Pause") : "Play";
    $("step").disabled = busy;
  }

  async function runStages(untilEnd, boardResult = null) {
    const id = ++runId;
    busy = true; paused = false; setButtons();
    try {
      if (options.training && stage === 0) {
        const result = await checkBackend();
        if (id !== runId) return;
        if (!result) {
          busy = false;
          setButtons();
          return;
        }
        if (result.cycles !== undefined) {
          trainingResult = { hidden: result.h, scores: result.y, decision: result.decision };
        }
      }
      do {
        if (stage >= stages.length) break;
        await stages[stage](id, boardResult || trainingResult);
        if (id !== runId) return;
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
    showingBoardResult = false;
    trainingResult = null;
    chipAnswer = null;
    runId++; busy = false; paused = false; stage = 0;
    resetView();
    markStep(-1);
    title("Ready");
    say(sync ? "Press Play to walk through the accepted inputs in the browser." :
      "Press Play to send this flower's\nmeasurements through the network.");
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
  let chipAnswer = null;   // set when the server also asks the chip (the training page)
  const ENGINE_NUMBER = { sequential: 0, parallel: 1, systolic: 2 };   // as the board numbers them
  async function checkBackend() {
    if (sync || options.localOnly) return;
    const mine = ++checkId;
    const badge = $("badge");
    try {
      const r = await fetch("/forward", { method: "POST", body: JSON.stringify({ x, engine: ENGINE_NUMBER[engineMode] }) });
      const d = await r.json();
      if (mine !== checkId) return;
      if (d.error) throw new Error(d.error);
      const h0 = matVec(W1, x).map((a, i) => requant(a, i));
      const y0 = matVec(W2, h0.map(relu)).slice(0, 3).map((a, j) => a + B2[j]);
      const same = JSON.stringify(h0) === JSON.stringify(d.h)
        && JSON.stringify(y0) === JSON.stringify(d.y)
        && argmax(y0) === d.decision;
      const where = d.backend === "fpga" ? "FPGA (full network)" : "CPU";
      badge.textContent = `computed on ${where} · ${same ? "matches" : "MISMATCH"}`;
      badge.className = "badge " + (same ? "ok" : "bad");
      if (d.chip_decision !== undefined) {
        // The animation runs the 8-bit weights; the chip answered with its 16-bit ones.
        chipAnswer = d.chip_decision;
        const agree = d.chip_decision === d.decision;
        badge.textContent = d.cycles !== undefined ? "Running on the FPGA" : "Running on the CPU";
        badge.title = d.engines_note || (agree ? "The 16-bit and 8-bit results agree." :
          `The 16-bit result is ${CLASSES[d.chip_decision]} and the 8-bit result is ${CLASSES[d.decision]}.`);
        badge.className = "badge " + (agree && same ? "ok" : "bad");
      }
      if (d.cycles !== undefined) {
        $("cycles").textContent = `${d.cycles} clock cycles, counted on the board`;
        $("cycles").title = `Whole run, start to answer. Layer 1: ${d.cycles_l1}, layer 2: ${d.cycles_l2} (one 4×4 product takes ${ENGINES[engineMode].cycles}, plus 2 clocks of start and done per layer).`;
      }
      return d;
    } catch (e) {
      if (mine !== checkId) return;
      badge.textContent = "computed in browser";
      badge.className = "badge";
      if (options.training) note(e.message);
    }
  }

  // ---- Engine switch -----------------------------------------------------
  const engineButtons = [...document.querySelectorAll("#engineSeg button")];
  function setEngine(mode) {
    engineMode = mode;
    engineButtons.forEach(b => b.classList.toggle("sel", b.dataset.mode === mode));
    $("cycles").textContent = `${ENGINES[mode].cycles} clock cycles per 4×4 product`;
    $("cycles").title = "From simulation. With the board connected this shows the count the board measured.";
  }
  engineButtons.forEach(b => {
    b.onclick = () => {
      if (sync) {
        sync.edit(sync.inputs(), ENGINE_NUMBER[b.dataset.mode]);
        return;
      }
      setEngine(b.dataset.mode); reset();
      if (!options.training) checkBackend();
    };
  });
  setEngine(engineMode);

  // ---- Measurement sliders and typical-flower buttons --------------------
  let rerun;
  const sliders = [];
  const valueLabels = [];
  const presets = [];

  function changed(feature) {
    if (sync) {
      const next = sync.inputs();
      if (feature === undefined) {
        sync.edit(raw.map((v, i) => quantise(v, M.features[i])), sync.engine());
      } else {
        next[feature] = quantise(raw[feature], M.features[feature]);
        sync.edit(next, sync.engine());
      }
      return;
    }
    x = raw.map((v, i) => quantise(v, M.features[i]));
    reset();
    if (options.training) return;
    checkBackend();
    clearTimeout(rerun);
    rerun = setTimeout(() => runStages(true), 350);
  }

  $("inputs").replaceChildren();
  $("presets").replaceChildren();
  $("stats").replaceChildren();
  M.features.forEach((f, i) => {
    const lab = document.createElement("label");
    lab.innerHTML = `<div class="row">${f.name} <span></span></div>`;
    const r = document.createElement("input");
    r.type = "range"; r.min = Math.floor(f.min * 10) / 10; r.max = Math.ceil(f.max * 10) / 10;
    r.step = 0.1; r.value = raw[i];
    r.setAttribute("aria-label", `${f.name} in ${f.unit}`);
    const span = lab.querySelector("span");
    const show = () => { span.textContent = `${raw[i].toFixed(1)} ${f.unit}`; };
    r.oninput = () => { raw[i] = +r.value; show(); changed(i); };
    show();
    lab.appendChild(r);
    sliders.push(r); valueLabels.push(show);
    $("inputs").appendChild(lab);
  });

  M.examples.forEach(ex => {
    const b = document.createElement("button");
    b.className = "ghost small";
    b.textContent = `Typical ${ex.class}`;
    b.onclick = () => {
      raw = ex.features.slice();
      raw.forEach((v, i) => { sliders[i].value = v; valueLabels[i](); });
      changed();
    };
    $("presets").appendChild(b);
    presets.push(b);
  });

  const acc = M.accuracy;
  const pct = v => `${(v * 100).toFixed(1)}%`;
  // A model made by the training server brings its own chips (see loader.js).
  (M.stats || [
    [`${M.accuracy.test_size * 5}`, "flowers in the data set"],
    [pct(acc.int8_test), `correct on ${acc.test_size} unseen flowers`],
    [pct(acc.cross_validation_int8), "5-fold cross-validation"],
  ]).forEach(([value, text]) => {
    const li = document.createElement("li");
    li.innerHTML = `<b>${value}</b> ${text}`;
    $("stats").appendChild(li);
  });

  if (options.mode?.sync) {
    let observedResult = null;
    $("badge").textContent = "Browser walkthrough";
    $("measurementLabel").textContent = "PC measurement draft (cm)";
    sync = window.MatrixCoreSync.mount({
      panel: $("fpgaSync"),
      classes: CLASSES,
      pollMs: options.mode.poll_interval_ms,
      onState(state, editable, generation) {
        for (const button of engineButtons) button.disabled = !editable;
        for (const element of [...sliders, ...presets]) element.disabled = !editable || state.engine > 2;
        if (showingBoardResult && (!state?.board_active || !state.result_current)) reset();
        const newResult = state && observedResult && observedResult.generation === generation &&
          observedResult.id !== state.result_id;
        observedResult = state ? { id: state.result_id, generation } : null;
        if (!state) return;
        const mode = Object.keys(ENGINE_NUMBER)[state.engine];
        engineButtons.forEach(button => button.classList.toggle("sel", button.dataset.mode === mode));
        const changed = state.inputs.some((value, i) => value !== x[i]) || (mode && mode !== engineMode);
        if (changed) {
          x = state.inputs.slice();
          if (mode) setEngine(mode);
          reset();
        }
        if (newResult && state.board_active && state.result_present && state.result_current && !state.busy) {
          reset();
          showingBoardResult = true;
          runStages(true, state);
        }
      },
    });
  }
  reset();
  if (sync) sync.start();
  else if (!options.training) checkBackend();
  cancelPrevious = () => { runId++; clearTimeout(rerun); checkId++; sync?.stop(); };
  if (options.autoplay) rerun = setTimeout(() => runStages(true), 500);
  }
  window.bootAnimation = boot;
  if (!window.NN_DEFER && window.matrixCoreMode?.mode !== "training") boot(NN_MODEL, {
    mode: window.matrixCoreMode, localOnly: window.matrixCoreMode === null,
  });
})();
