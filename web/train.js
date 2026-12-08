(() => {
  // ---- Mode switch and Mode B: the FPGA teaches itself the iris task ------------------
  // The page asks the server which bitstream it is talking to (GET /mode):
  //   "inference" -> only "Run trained network" works     "training" -> only "Train on the FPGA"
  // Training itself happens on the chip (or in the Python model of it). The page starts it,
  // shows the progress, draws the weights the chip learned, and asks it about flowers.
  const M = NN_MODEL;
  const $ = id => document.getElementById(id);
  const NEW_SAMPLE = [6.1, 2.8, 4.6, 1.4];   // same flower as NEW_SAMPLE in run_inference.py
  const INPUTS = M.features.map(f => f.name);
  const HIDDEN = M.hidden_names;
  const CLASSES = M.classes;
  const minus = n => (n < 0 ? `−${-n}` : `${n}`);
  const clampInt = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  // Same arithmetic as quantize_features in software/inference/run_inference.py.
  const quantise = (raw, f) => clampInt(Math.floor(((raw - f.mean) / f.std) * M.input_scale + 0.5), -128, 127);

  // ---- modes --------------------------------------------------------------------------
  const tabs = [...document.querySelectorAll("#modeSeg button")];
  const intro = $("intro");
  const introA = intro.textContent;
  const introB = "A small neural network that the FPGA teaches itself. It starts from random weights and learns to tell three iris species apart from four measurements.";
  let info = null;
  let view = "A";

  function showView(v) {
    view = v;
    $("viewA").hidden = v !== "A";
    $("viewB").hidden = v !== "B";
    $("badge").hidden = v !== "A";
    $("badgeB").hidden = v !== "B";
    $("engineBox").hidden = v !== "A";
    $("stats").hidden = v !== "A";
    intro.textContent = v === "A" ? introA : introB;
    tabs.forEach(b => b.classList.toggle("sel", b.dataset.view === v));
  }
  tabs.forEach(b => { b.onclick = () => { if (!b.disabled) showView(b.dataset.view); }; });

  // ---- diagram ------------------------------------------------------------------------
  const NS = "http://www.w3.org/2000/svg";
  const svg = $("netB");
  const COL_X = [150, 380, 590];
  const yRow = i => 70 + i * 90;
  const yOut = i => 115 + i * 100;
  const pos = [
    [0, 1, 2, 3].map(i => [COL_X[0], yRow(i)]),
    [0, 1, 2, 3].map(i => [COL_X[1], yRow(i)]),
    [0, 1, 2].map(i => [COL_X[2], yOut(i)]),
  ];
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
  const links = [[], []];   // links[layer][to][from]
  for (let L = 0; L < 2; L++) {
    pos[L + 1].forEach((to, j) => {
      links[L][j] = pos[L].map(from => el("line", {
        x1: from[0], y1: from[1], x2: to[0], y2: to[1],
        stroke: "var(--line)", "stroke-width": 1.2, "stroke-dasharray": "4 5",
        "stroke-linecap": "round", opacity: 0.8,
      }, lineGroup));
    });
  }
  const nodes = pos.map(col => col.map(([cx, cy]) => {
    const g = el("g");
    el("circle", { cx, cy, r: 24, fill: "var(--paper)", stroke: "var(--ink)", "stroke-width": 1 }, g);
    const fill = el("circle", { cx, cy, r: 23, fill: "var(--pos)", "fill-opacity": 0 }, g);
    const ring = el("circle", { cx, cy, r: 29, fill: "none", stroke: "var(--ink)", "stroke-width": 1.5, opacity: 0 }, g);
    const txt = el("text", { x: cx, y: cy, class: "nodeVal" }, g);
    return { fill, ring, txt };
  }));
  pos[0].forEach(([cx, cy], i) => label(INPUTS[i], { x: cx - 36, y: cy, "text-anchor": "end", class: "tag" }));
  pos[1].forEach(([cx, cy], i) => label(HIDDEN[i], { x: cx, y: cy + 40, "text-anchor": "middle", class: "tag" }));
  const outTags = pos[2].map(([cx, cy], i) => label(CLASSES[i], { x: cx + 38, y: cy, class: "tag" }));

  function showNode(c, i, value, scale) {
    const n = nodes[c][i];
    if (value === null) { n.txt.textContent = ""; n.fill.setAttribute("fill-opacity", 0); return; }
    const v = Math.round(value);
    const text = minus(v);
    n.txt.textContent = text;
    n.txt.setAttribute("font-size", text.length > 4 ? 12 : text.length > 3 ? 14 : 17);
    n.fill.setAttribute("fill", v < 0 ? "var(--neg)" : "var(--pos)");
    n.fill.setAttribute("fill-opacity", Math.min(0.85, Math.abs(v) / scale * 0.85));
  }

  // Weights are int16 with 8 fraction bits. The line colour is the sign, the width the size.
  let weightScale = 256;
  function drawLink(line, w) {
    line.setAttribute("stroke", w >= 0 ? "var(--pos)" : "var(--neg)");
    line.setAttribute("stroke-width", Math.abs(w) < 1 ? 0 : 0.5 + (Math.abs(w) / weightScale) * 6);
    line.setAttribute("stroke-dasharray", "none");
    line.setAttribute("opacity", 0.55);
  }
  function drawNetwork(net) {
    for (let j = 0; j < 4; j++) for (let i = 0; i < 4; i++) drawLink(links[0][j][i], net.w1[j][i]);
    for (let k = 0; k < 3; k++) for (let j = 0; j < 4; j++) drawLink(links[1][k][j], net.w2[k][j]);
  }
  function drawBlank() {
    links.flat(2).forEach(l => {
      l.setAttribute("stroke", "var(--line)");
      l.setAttribute("stroke-width", 1.2);
      l.setAttribute("stroke-dasharray", "4 5");
      l.setAttribute("opacity", 0.8);
    });
  }
  const maxWeight = net => Math.max(...net.w1.flat().map(Math.abs), ...net.w2.flat().map(Math.abs), 1);
  const lerpNet = (a, b, t) => ({
    w1: a.w1.map((r, j) => r.map((w, i) => w + (b.w1[j][i] - w) * t)),
    w2: a.w2.map((r, k) => r.map((w, j) => w + (b.w2[k][j] - w) * t)),
  });

  let morphId = 0;
  function morph(from, to, ms = 1400) {
    const id = ++morphId;
    const start = performance.now();
    const frame = now => {
      if (id !== morphId) return;
      const t = Math.min(1, (now - start) / ms);
      const e = t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2;
      drawNetwork(lerpNet(from, to, e));
      if (t < 1) requestAnimationFrame(frame);
    };
    requestAnimationFrame(frame);
  }

  // ---- panel helpers ------------------------------------------------------------------
  const say = t => { $("sayB").textContent = t; };
  const title = t => { $("titleB").textContent = t; };
  const note = (t, bad = false) => { $("noteB").textContent = t; $("noteB").className = "note" + (bad ? " bad" : ""); };
  function markStep(active) {
    [...$("stepsB").children].forEach((li, i) => { li.className = i < active ? "done" : i === active ? "active" : ""; });
  }
  const pct = (a, b) => `${a} / ${b}  (${(100 * a / b).toFixed(1)}%)`;

  // ---- flower sliders -----------------------------------------------------------------
  let raw = M.examples[1].features.slice();
  let x = raw.map((v, i) => quantise(v, M.features[i]));
  const sliders = [];
  const valueLabels = [];

  M.features.forEach((f, i) => {
    const lab = document.createElement("label");
    lab.innerHTML = `<div class="row">${f.name} <span></span></div>`;
    const r = document.createElement("input");
    r.type = "range"; r.min = Math.floor(f.min * 10) / 10; r.max = Math.ceil(f.max * 10) / 10;
    r.step = 0.1; r.value = raw[i];
    r.setAttribute("aria-label", `${f.name} in ${f.unit}`);
    const span = lab.querySelector("span");
    const show = () => { span.textContent = `${raw[i].toFixed(1)} ${f.unit}`; };
    r.oninput = () => { raw[i] = +r.value; show(); flowerChanged(); };
    show();
    lab.appendChild(r);
    sliders.push(r); valueLabels.push(show);
    $("inputsB").appendChild(lab);
  });

  function setFlower(features) {
    raw = features.slice();
    raw.forEach((v, i) => { sliders[i].value = v; valueLabels[i](); });
    flowerChanged();
  }
  [...M.examples.map(ex => [`Typical ${ex.class}`, ex.features]), ["New flower", NEW_SAMPLE]].forEach(([text, features]) => {
    const b = document.createElement("button");
    b.className = "ghost small";
    b.textContent = text;
    b.onclick = () => setFlower(features);
    $("presetsB").appendChild(b);
  });

  // ---- talking to the server ----------------------------------------------------------
  async function api(path, body) {
    const r = await fetch(path, body === undefined ? {} : { method: "POST", body: JSON.stringify(body) });
    const d = await r.json();
    if (!r.ok || d.error) throw new Error(d.error || `request failed (${r.status})`);
    return d;
  }

  const backendName = () => (info && info.backend === "fpga" ? "FPGA" : "Python model of the chip");
  let trained = false;
  let initialNet = null;
  let finalNet = null;
  let poll = null;
  let classifyTimer = null;
  let classifyId = 0;

  function resetNodes() {
    nodes[1].forEach((_, i) => showNode(1, i, null, 1));
    nodes[2].forEach((_, i) => { showNode(2, i, null, 1); nodes[2][i].ring.setAttribute("opacity", 0); });
    outTags.forEach(t => t.classList.remove("win"));
  }
  const showInputs = () => x.forEach((v, i) => showNode(0, i, v, 100));

  function flowerChanged() {
    x = raw.map((v, i) => quantise(v, M.features[i]));
    showInputs();
    resetNodes();
    clearTimeout(classifyTimer);
    if (trained) classifyTimer = setTimeout(classify, 150);
  }

  async function classify() {
    const mine = ++classifyId;
    try {
      const d = await api("/classify", { x });
      if (mine !== classifyId) return;
      d.h.forEach((v, i) => showNode(1, i, v, 150));
      d.sums.forEach((v, k) => showNode(2, k, v, 6000));
      nodes[2].forEach((n, k) => n.ring.setAttribute("opacity", k === d.decision ? 1 : 0));
      outTags.forEach((t, k) => t.classList.toggle("win", k === d.decision));
      markStep(4);
      title(`Result: ${CLASSES[d.decision]}`);
      say(`${CLASSES.map((c, k) => `${c} ${minus(d.sums[k])}`).join("\n")}\nHighest sum wins: ${CLASSES[d.decision]}.`);
      note(`Computed by the ${d.backend === "fpga" ? "chip, using the weights it learned" : "Python model of the chip"}. Move the sliders to try other flowers.`);
    } catch (e) {
      if (mine !== classifyId) return;
      note(e.message, true);
    }
  }

  // ---- training ----------------------------------------------------------------------
  function parseSeed() {
    const text = $("seed").value.trim();
    const v = /^0x/i.test(text) ? parseInt(text, 16) : /^\d+$/.test(text) ? parseInt(text, 10) : NaN;
    const ok = Number.isInteger(v) && v > 0 && v < 65536;
    $("seed").classList.toggle("bad", !ok);
    return ok ? v : null;
  }
  function parseEpochs() {
    const v = Number($("epochs").value);
    const ok = Number.isInteger(v) && v >= 1 && v <= 500;
    $("epochs").classList.toggle("bad", !ok);
    return ok ? v : null;
  }
  $("seed").oninput = parseSeed;
  $("epochs").oninput = parseEpochs;
  $("randSeed").onclick = () => {
    $("seed").value = "0x" + (1 + Math.floor(Math.random() * 65535)).toString(16).toUpperCase().padStart(4, "0");
    parseSeed();
  };

  function render(st) {
    const bar = st.epochs ? Math.min(100, (100 * st.epoch) / st.epochs) : 0;
    $("bar").style.width = `${st.phase === "done" ? 100 : bar}%`;
    $("epochText").textContent = `Epoch ${st.epoch} of ${st.epochs || $("epochs").value}`;
    if (st.phase === "running") {
      markStep(st.epoch === 0 ? 0 : 1);
      title(st.epoch === 0 ? "Random start" : "Learning");
      say(st.epoch === 0 ? "The chip draws random weights.\nNothing is learned yet."
                         : `The chip is learning from 120 flowers.\nEpoch ${st.epoch} of ${st.epochs}.`);
    }
  }

  function onDone(st) {
    trained = true;
    trainBtn.disabled = false;
    trainBtn.textContent = trainLabel();
    $("trainHits").textContent = pct(st.train_hits, st.train_total);
    $("testHits").textContent = pct(st.test_hits, st.test_total);
    const b = $("badgeB");
    if (st.matches === true) { b.textContent = "computed on FPGA · weights match the model"; b.className = "badge ok"; }
    else if (st.matches === false) { b.textContent = "computed on FPGA · MISMATCH with the model"; b.className = "badge bad"; }
    markStep(2);
    title("Trained");
    say(`The chip got ${st.test_hits} of ${st.test_total} new flowers right.\nThe lines now show what it learned.`);
    note((st.matches === true ? "The weights were read back from the chip and are identical to the Python model. " : "") +
         "Move the sliders to classify a flower.");
    finalNet = st.net;
    weightScale = Math.max(maxWeight(initialNet), maxWeight(finalNet));
    morph(initialNet, finalNet);
    classifyTimer = setTimeout(classify, 1500);
  }

  async function refresh() {
    try {
      const st = await api("/status");
      if (st.initial && !initialNet) { initialNet = st.initial; weightScale = maxWeight(initialNet) ; drawNetwork(initialNet); }
      render(st);
      if (st.phase === "done") { clearInterval(poll); poll = null; onDone(st); }
      if (st.phase === "error") {
        clearInterval(poll); poll = null;
        trainBtn.disabled = false; trainBtn.textContent = trainLabel();
        title("Problem"); say("Training did not finish."); note(st.error, true);
      }
    } catch (e) {
      clearInterval(poll); poll = null;
      trainBtn.disabled = false; note(e.message, true);
    }
  }

  const trainBtn = $("trainBtn");
  const trainLabel = () => (info && info.backend === "fpga" ? "Train on the FPGA" : "Train (Python model)");

  trainBtn.onclick = async () => {
    const seed = parseSeed(), epochs = parseEpochs();
    if (seed === null || epochs === null) { note("Seed: 1 to 65535 (or 0x0001 to 0xFFFF). Epochs: 1 to 500.", true); return; }
    trainBtn.disabled = true;
    trainBtn.textContent = "Training…";
    trained = false; initialNet = null; finalNet = null; ++morphId; ++classifyId;
    resetNodes(); drawBlank();
    $("trainHits").textContent = "–"; $("testHits").textContent = "–";
    $("badgeB").className = "badge";
    $("badgeB").textContent = backendName();
    note("");
    try {
      await api("/train", { seed, epochs });
    } catch (e) {
      trainBtn.disabled = false; trainBtn.textContent = trainLabel();
      note(e.message, true);
      return;
    }
    $("netNote").textContent = `seed 0x${seed.toString(16).toUpperCase().padStart(4, "0")}`;
    render({ phase: "running", epoch: 0, epochs });
    refresh();
    poll = setInterval(refresh, 120);
  };

  // ---- start up -----------------------------------------------------------------------
  function idleView() {
    markStep(-1);
    title("Ready");
    say("Press Train. The chip starts from random\nweights and learns from 120 flowers.");
    note("The dashed lines are the weights: there are none yet.");
    $("epochText").textContent = `Epoch 0 of ${$("epochs").value}`;
    drawBlank();
    showInputs();
  }

  async function start() {
    idleView();
    try {
      const r = await fetch("/mode");
      info = r.ok ? await r.json() : null;
    } catch (e) { info = null; }
    const training = info && info.mode === "training";
    const other = { A: "To run the trained network, start software/inference/nn_server.py.",
                    B: "To train on the FPGA, start software/training/training_server.py." };
    tabs.forEach(b => {
      const usable = b.dataset.view === "B" ? training : !training;
      b.disabled = !usable;
      b.title = usable ? "" : other[b.dataset.view];
    });
    showView(training ? "B" : "A");
    $("badgeB").textContent = backendName();
    trainBtn.textContent = trainLabel();
    if (!training) return;
    // the server may already hold a result (page reloaded)
    try {
      const st = await api("/status");
      if (st.phase === "running") {
        $("seed").value = "0x" + st.seed.toString(16).toUpperCase().padStart(4, "0");
        $("epochs").value = st.epochs;
        trainBtn.disabled = true; trainBtn.textContent = "Training…";
        initialNet = st.initial; weightScale = maxWeight(initialNet); drawNetwork(initialNet);
        poll = setInterval(refresh, 120);
      } else if (st.phase === "done") {
        $("seed").value = "0x" + st.seed.toString(16).toUpperCase().padStart(4, "0");
        $("epochs").value = st.epochs;
        initialNet = st.initial;
        render(st);
        onDone(st);
      }
    } catch (e) { /* nothing to restore */ }
  }
  start();
})();
