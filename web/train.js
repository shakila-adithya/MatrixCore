(() => {
  // ---- Mode B: the FPGA teaches itself the iris task ----------------------------------
  // The page asks the server which bitstream it is talking to (GET /mode) and opens the
  // matching view: "inference" -> run the trained network, "training" -> train on the FPGA.
  // There is no switch: the board holds one bitstream at a time, and each server serves one.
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
    $("tabTrain").classList.toggle("sel", v === "B");
    $("tabClassify").classList.toggle("sel", v === "A");
  }
  // The two steps of Mode B: train, then classify with what was learned. Classify unlocks
  // once the trained network is ready, and the user can switch freely in both directions.
  function unlockClassify(on) {
    const b = $("tabClassify");
    b.disabled = !on;
    b.title = on ? "Watch the chip classify a flower with the trained weights" : "Train the network first";
    b.classList.toggle("ready", on);
  }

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
  const say = t => { const e = $("sayB"); e.classList.remove("scores"); e.textContent = t; };
  // Result of one classification: a bar per species, the winner highlighted.
  function sayScores(vals, win) {
    const e = $("sayB");
    e.classList.add("scores");
    const lo = Math.min(...vals), hi = Math.max(...vals), span = Math.max(1, hi - lo);
    e.innerHTML = `<span class="lead">Score for each species</span>` +
      vals.map((v, j) => `<span class="score${j === win ? " win" : ""}"><b>${CLASSES[j]}</b>` +
        `<i><u style="width:${(8 + 92 * (v - lo) / span).toFixed(1)}%"></u></i><em>${minus(v)}</em></span>`).join("") +
      `<span class="verdict">Highest score wins: <b>${CLASSES[win]}</b></span>`;
  }
  const title = t => { $("titleB").textContent = t; };
  const note = (t, bad = false) => { $("noteB").textContent = t; $("noteB").className = "note" + (bad ? " bad" : ""); };
  function markStep(active) {
    [...$("stepsB").children].forEach((li, i) => { li.className = i < active ? "done" : i === active ? "active" : ""; });
  }
  const pct = (a, b) => `${(100 * a / b).toFixed(1)}%<small>${a} of ${b}</small>`;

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
  let animModel = null;
  let switchTimer = null;

  // ---- classify view: the systolic animation with the weights the chip learned -------
  // The animation is the Mode A page. It runs the learned weights converted to 8 bit (the
  // server does the conversion), and the server also asks the chip, so the page shows the
  // chip's own answer next to what the animation computes.
  async function prepareClassifyView() {
    clearTimeout(switchTimer);
    try {
      const m = await api("/trained_model");
      animModel = Object.assign({}, NN_MODEL, m);
      $("classifyCta").hidden = false;   // the user decides when to leave the results
      unlockClassify(true);
    } catch (e) {
      note(`Could not prepare the systolic view: ${e.message}`, true);
    }
  }
  function showClassify(autoplay = false, flower = null) {
    if (!animModel) return;
    clearTimeout(switchTimer);
    $("classifyCta").hidden = true;
    showView("A");
    $("engineBox").hidden = false;     // the board runs the trained network on any of the three engines
    intro.textContent = "The FPGA trained this network from random weights. Pick a matrix engine and change the flower, then press Play and the engine " +
      "runs the network step by step. The badge shows where it ran.";
    if (flower) { raw = flower.slice(); x = raw.map((v, i) => quantise(v, M.features[i])); }
    window.bootAnimation(animModel, { raw: raw.slice(), autoplay: autoplay === true });
  }
  function showTraining() {
    showView("B");
  }
  $("classifyBtn").onclick = () => showClassify();
  $("tabTrain").onclick = showTraining;
  $("tabClassify").onclick = () => showClassify();
  // Play pressed on the board after training: show the classify page and run it there
  window.addEventListener("board-play", e => { if (trained && animModel && view !== "A") showClassify(true, e.detail.raw); });
  // the board's arrow buttons change the flower here too
  window.addEventListener("board-flower", e => {
    if (e.detail.raw.every((v, i) => v === raw[i])) return;
    raw = e.detail.raw.slice();
    raw.forEach((v, i) => { sliders[i].value = v; valueLabels[i](); });
    flowerChanged();
  });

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
    classifyId++;                               // drop any answer still on its way
    if (trained && animModel) showClassify();   // moving a slider after training opens the systolic view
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

  // ---- chart --------------------------------------------------------------------------
  const CH = { x0: 24, x1: 314, y0: 6, y1: 56 };
  const chart = $("chart");
  let chartParts = null;
  function buildChart(epochs, hist) {
    chart.innerHTML = "";
    [0, 50, 100].forEach(p => {
      const y = CH.y1 - (CH.y1 - CH.y0) * p / 100;
      el("line", { x1: CH.x0, x2: CH.x1, y1: y, y2: y, class: "grid" }, chart);
      const tx = el("text", { x: CH.x0 - 3, y: y + 3, "text-anchor": "end" }, chart); tx.textContent = `${p}%`;
    });
    const t = el("text", { x: CH.x0, y: 67 }, chart); t.textContent = "epoch 0";
    const t2 = el("text", { x: CH.x1, y: 67, "text-anchor": "end" }, chart); t2.textContent = `${epochs}`;
    chartParts = {
      epochs, maxLoss: Math.max(1e-9, ...hist.map(h => h.loss)),
      train: el("polyline", { class: "trainLine" }, chart),
      test: el("polyline", { class: "testLine" }, chart),
      loss: el("polyline", { class: "lossLine" }, chart),
      cursor: el("line", { class: "cursor", y1: CH.y0, y2: CH.y1 }, chart),
    };
  }
  function drawChart(hist, upto, trainTotal, testTotal) {
    const c = chartParts;
    const X = e => CH.x0 + (CH.x1 - CH.x0) * e / c.epochs;
    const Y = f => CH.y1 - (CH.y1 - CH.y0) * f;
    const pts = fn => hist.slice(0, upto + 1).map((h, e) => `${X(e).toFixed(1)},${Y(fn(h)).toFixed(1)}`).join(" ");
    c.train.setAttribute("points", pts(h => h.train_hits / trainTotal));
    c.test.setAttribute("points", pts(h => h.test_hits / testTotal));
    c.loss.setAttribute("points", pts(h => h.loss / c.maxLoss));
    c.cursor.setAttribute("x1", X(upto)); c.cursor.setAttribute("x2", X(upto));
  }

  // ---- test flowers -------------------------------------------------------------------
  function buildDots(results) {
    $("dots").innerHTML = "";
    return results.map(r => {
      const d = document.createElement("span");
      d.className = `dot s${r.label}`;
      d.title = `${CLASSES[r.label]} flower`;
      $("dots").appendChild(d);
      return d;
    });
  }

  // ---- training state -----------------------------------------------------------------
  let playId = 0;
  let skipNow = null;

  function render(st) {
    const bar = st.epochs ? Math.min(100, (100 * st.epoch) / st.epochs) : 0;
    $("bar").style.width = `${st.phase === "done" ? 100 : bar}%`;
    $("epochText").textContent = `Epoch ${st.epoch} of ${st.epochs || $("epochs").value}`;
    if (st.phase === "running") {
      $("bar").parentNode.classList.add("working");
      markStep(st.epoch === 0 ? 0 : 1);
      title(st.epoch === 0 ? "Random start" : "Learning");
      say(st.epoch === 0 ? "The chip draws random weights.\nNothing is learned yet."
                         : `The chip is learning from 120 flowers.\nEpoch ${st.epoch} of ${st.epochs}.`);
    }
  }

  function finish(st) {
    trained = true;
    trainBtn.disabled = false;
    trainBtn.textContent = trainLabel();
    $("bar").parentNode.classList.remove("working");
    $("skipBtn").hidden = true;
    classifyTimer = setTimeout(classify, 600);
    prepareClassifyView();
  }

  // The chip finishes in milliseconds, far too fast to watch. So the page replays the same
  // training epoch by epoch (history comes from the Python model of the chip) at a pace
  // that can be followed. The final weights are the chip's own when a board is connected.
  function play(st, instant) {
    if (!Array.isArray(st.history) || !Array.isArray(st.test_results)) {
      trainBtn.disabled = false; trainBtn.textContent = trainLabel();
      $("bar").parentNode.classList.remove("working");
      title("Old server");
      say("Training finished, but this server is an\nolder version and sent no replay data.");
      note("Stop training_server.py (Ctrl+C) and start it again, then press Train. The page and the server must be from the same version.", true);
      return;
    }
    const id = ++playId;
    const hist = st.history, E = hist.length - 1;
    const results = st.test_results;
    const flower = () => x.slice();
    weightScale = TrainerMath.maxWeight(hist);
    buildChart(E, hist);
    $("chartBox").hidden = false; $("sayB").hidden = true;
    $("testStrip").hidden = false;
    const dots = buildDots(results);
    $("stripCount").textContent = "";
    const where = st.matches === true ? "The final weights are the chip's own, and match the model."
      : st.matches === false ? "Warning: the chip's weights differ from the model."
      : "Computed by the Python model of the chip.";
    const b = $("badgeB");
    if (st.matches === true) { b.textContent = "computed on FPGA · weights match the model"; b.className = "badge ok"; }
    else if (st.matches === false) { b.textContent = "computed on FPGA · MISMATCH with the model"; b.className = "badge bad"; }

    const showEpoch = (pos) => {
      const e = Math.min(E, Math.floor(pos));
      const net = TrainerMath.blend(hist[e], hist[Math.min(E, e + 1)], pos - e);
      drawNetwork(net);
      const f = TrainerMath.forward(net, flower());
      f.h.forEach((v, i) => showNode(1, i, v, 150));
      f.sums.forEach((v, k) => showNode(2, k, v, 6000));
      nodes[2].forEach((n, k) => n.ring.setAttribute("opacity", k === f.decision ? 1 : 0));
      outTags.forEach((t, k) => t.classList.toggle("win", k === f.decision));
      drawChart(hist, e, st.train_total, st.test_total);
      const h = hist[e];
      $("epochText").textContent = `Epoch ${e} of ${E}`;
      $("bar").style.width = `${100 * e / E}%`;
      $("trainHits").innerHTML = pct(h.train_hits, st.train_total);
      $("testHits").innerHTML = pct(h.test_hits, st.test_total);
    };

    const reveal = () => {
      if (id !== playId) return;
      markStep(2); title("Testing");
      note("Now the 30 flowers it never saw, one by one.");
      let n = 0, right = 0;
      const step = () => {
        if (id !== playId) return;
        if (n >= results.length) {
          markStep(3); title(`Result: ${right} of ${results.length} right`);
          $("sayB").hidden = false; $("chartBox").hidden = true;
          say(`The chip got ${right} of ${results.length} new flowers right.\nFilled = right, orange ring = wrong.`);
          note(`${where} Training took ${st.seconds}s${info && info.backend === "fpga" ? " on the board" : ""}; the replay is slowed down. Move the sliders to classify a flower.`);
          finish(st);
          return;
        }
        const r = results[n], ok = r.pred === r.label;
        dots[n].classList.add(ok ? "right" : "wrong");
        if (ok) right++;
        $("stripCount").textContent = `${right} / ${n + 1} right`;
        n++;
        setTimeout(step, instant ? 0 : 90);
      };
      step();
    };

    markStep(1); title("Learning");
    note("Slowed-down replay: the chip itself needs only milliseconds.");
    say("");
    if (instant) { showEpoch(E); reveal(); return; }

    $("skipBtn").hidden = false;
    const total = clampInt(E * 45, 3000, 8000);
    const start = performance.now();
    let done = false;
    const end = () => { if (done) return; done = true; $("skipBtn").hidden = true; skipNow = null; showEpoch(E); reveal(); };
    skipNow = end;
    const frame = now => {
      if (id !== playId || done) return;
      const t = Math.min(1, (now - start) / total);
      showEpoch(E * t);
      if (t < 1) requestAnimationFrame(frame); else end();
    };
    requestAnimationFrame(frame);
  }
  $("skipBtn").onclick = () => skipNow && skipNow();

  async function refresh() {
    try {
      const st = await api("/status");
      if (st.run_id) knownRunId = st.run_id;
      if (st.initial && !initialNet) { initialNet = st.initial; weightScale = maxWeight(initialNet); drawNetwork(initialNet); }
      render(st);
      if (st.phase === "done") { clearInterval(poll); poll = null; play(st, false); }
      if (st.phase === "error") {
        clearInterval(poll); poll = null;
        trainBtn.disabled = false; trainBtn.textContent = trainLabel();
        $("bar").parentNode.classList.remove("working");
        title("Problem"); say("Training did not finish."); note(st.error, true);
      }
    } catch (e) {
      clearInterval(poll); poll = null;
      trainBtn.disabled = false; note(e.message, true);
    }
  }

  const trainBtn = $("trainBtn");
  const trainLabel = () => (info && info.backend === "fpga" ? "Train on the FPGA" : "Train (Python model)");

  // Everything that belongs to the previous training goes, before a new one (or one that
  // someone started on the board) is shown.
  function prepareTrainingView() {
    trainBtn.disabled = true;
    trainBtn.textContent = "Training…";
    trained = false; initialNet = null; finalNet = null; ++morphId; ++classifyId; ++playId; skipNow = null;
    clearTimeout(switchTimer); animModel = null; $("classifyCta").hidden = true; unlockClassify(false);
    resetNodes(); drawBlank();
    $("chartBox").hidden = true; $("sayB").hidden = false; $("testStrip").hidden = true; $("skipBtn").hidden = true;
    $("trainHits").textContent = "–"; $("testHits").textContent = "–";
    $("badgeB").className = "badge";
    $("badgeB").textContent = backendName();
    note("");
  }

  // A training the page did not start (the board's train button): the server noticed it and
  // gives every training a run_id, so the page takes it over like its own.
  let knownRunId = 0;
  const seedText = seed => "0x" + seed.toString(16).toUpperCase().padStart(4, "0");
  async function watchRuns() {
    if (poll || trainBtn.disabled || !info || info.mode !== "training") return;
    let st;
    try { st = await api("/status"); } catch (e) { return; }
    if (!st.run_id || st.run_id === knownRunId) return;
    knownRunId = st.run_id;
    if (st.phase !== "running" && st.phase !== "done") return;
    prepareTrainingView();
    if (view !== "B") showTraining();
    $("seed").value = seedText(st.seed);
    $("epochs").value = st.epochs;
    $("netNote").textContent = `seed ${seedText(st.seed)}`;
    if (st.phase === "running") {
      initialNet = st.initial; weightScale = maxWeight(initialNet); drawNetwork(initialNet);
      render({ phase: "running", epoch: st.epoch || 0, epochs: st.epochs });
      refresh();
      poll = setInterval(refresh, 120);
    } else {
      play(st, false);
    }
  }
  setInterval(watchRuns, 500);

  trainBtn.onclick = async () => {
    const seed = parseSeed(), epochs = parseEpochs();
    if (seed === null || epochs === null) { note("Seed: 1 to 65535 (or 0x0001 to 0xFFFF). Epochs: 1 to 500.", true); return; }
    prepareTrainingView();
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
    $("viewTabs").hidden = !training;
    showView(training ? "B" : "A");
    $("badgeB").textContent = backendName();
    trainBtn.textContent = trainLabel();
    if (!training) return;
    // the server may already hold a result (page reloaded)
    try {
      const st = await api("/status");
      knownRunId = st.run_id || 0;
      if (st.phase === "running") {
        $("seed").value = "0x" + st.seed.toString(16).toUpperCase().padStart(4, "0");
        $("epochs").value = st.epochs;
        trainBtn.disabled = true; trainBtn.textContent = "Training…";
        initialNet = st.initial; weightScale = maxWeight(initialNet); drawNetwork(initialNet);
        poll = setInterval(refresh, 120);
      } else if (st.phase === "done") {
        $("seed").value = "0x" + st.seed.toString(16).toUpperCase().padStart(4, "0");
        $("epochs").value = st.epochs;
        $("netNote").textContent = `seed 0x${st.seed.toString(16).toUpperCase().padStart(4, "0")}`;
        play(st, true);
      }
    } catch (e) { /* nothing to restore */ }
  }
  start();
})();
