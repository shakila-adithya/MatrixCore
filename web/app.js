(() => {
  // ---- The network: 4 inputs -> 4 hidden neurons (ReLU) -> 2 outputs ------
  // Both weight matrices are padded to 4x4, the size MatrixCore works on.
  const W1 = [
    [ 2, -1,  0,  1],
    [-1,  2,  1,  0],
    [ 0,  1, -2,  2],
    [ 1,  0,  1, -1],
  ];
  const W2 = [
    [ 1, -1,  2,  0],
    [-1,  2,  0,  1],
    [ 0,  0,  0,  0],
    [ 0,  0,  0,  0],
  ];
  const weights = [W1, W2];
  const CLASSES = ["A", "B"];
  const x = [3, 1, -2, 2];

  const matVec = (W, v) => W.map(row => row.reduce((s, w, i) => s + w * v[i], 0));
  const relu = v => Math.max(0, v);
  const fmt = n => (n < 0 ? `(−${-n})` : `${n}`);
  const minus = n => (n < 0 ? `−${-n}` : `${n}`);
  const nameOf = (L, j) => (L === 0 ? `Neuron ${j + 1}` : `Class ${CLASSES[j]}`);

  // ---- Diagram -----------------------------------------------------------
  const NS = "http://www.w3.org/2000/svg";
  const COL_X = [140, 360, 560];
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

  ["Inputs", "Hidden layer", "Outputs"].forEach((t, c) =>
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
  pos[0].forEach(([cx, cy], i) => label(`Input ${i + 1}`, { x: cx - 36, y: cy, "text-anchor": "end", class: "tag" }));
  pos[1].forEach(([cx, cy], i) => label(`Neuron ${i + 1}`, { x: cx, y: cy + 40, "text-anchor": "middle", class: "tag" }));
  const outTags = pos[2].map(([cx, cy], i) => label(`Class ${CLASSES[i]}`, { x: cx + 38, y: cy, class: "tag" }));

  const SCALE = [4, 12, 30];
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
    $("capW").textContent = names.w;
    $("capX").textContent = names.x;
    $("capZ").textContent = names.z;

    const m = $("matrix"); m.replaceChildren();
    W.forEach((r, ri) => r.forEach(w => {
      const tone = padRows.includes(ri) || w === 0 ? "dim" : w > 0 ? "pos" : "neg";
      m.appendChild(cell(minus(w), tone + (ri === row ? " on" : "")));
    }));

    const vec = $("vector"); vec.replaceChildren();
    v.forEach((a, i) => vec.appendChild(cell(minus(a), (i < 0 ? "" : "") + (a < 0 ? "neg" : ""))));

    const out = $("result"); out.replaceChildren();
    res.forEach((a, i) => {
      const dim = padRows.includes(i);
      const cls = (a === null ? "dim" : dim ? "dim" : a < 0 ? "neg" : "") + (i === row ? " on" : "");
      out.appendChild(cell(a === null ? "·" : minus(a), cls));
    });
  }

  const NAMES1 = { w: "Layer 1 weights", x: "Inputs", z: "Neurons" };
  const NAMES2 = { w: "Layer 2 weights", x: "Neurons", z: "Scores" };
  const EMPTY = [null, null, null, null];

  // ---- Timing helpers (pausable, cancellable) -----------------------------
  let runId = 0;
  let paused = false;
  const speed = () => parseFloat($("speed").value);
  const ease = t => (t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2);
  class Cancelled extends Error {}

  function tween(ms, fn, id) {
    ms = ms / speed();
    return new Promise((resolve, reject) => {
      let elapsed = 0, last = performance.now();
      const frame = now => {
        if (id !== runId) return reject(new Cancelled());
        if (!paused) elapsed += now - last;
        last = now;
        const t = Math.min(1, elapsed / ms);
        fn(ease(t));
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
    };
  }

  async function multiplyLayer(L, input, id) {
    const W = weights[L];
    const names = L === 0 ? NAMES1 : NAMES2;
    const pad = L === 1 ? [2, 3] : [];
    const res = [null, null, null, null];
    if (L === 1) { res[2] = 0; res[3] = 0; }

    for (let j = 0; j < pos[L + 1].length; j++) {
      const total = W[j].reduce((s, w, i) => s + w * input[i], 0);
      const terms = W[j].map((w, i) => `${fmt(w)}×${fmt(input[i])}`).join(" + ");
      say(`${nameOf(L, j)}\n= ${terms}\n= ${minus(total)}`);
      drawEquation({ W, v: input, res, row: j, padRows: pad, names });

      links[L][j].forEach(l => l.setAttribute("opacity", 0.9));
      const moves = W[j].map((w, i) => pulse(pos[L][i], pos[L + 1][j], w >= 0 ? "var(--pos)" : "var(--neg)"));
      await tween(650, t => moves.forEach(m => m(t)), id);
      pulseGroup.replaceChildren();
      await tween(350, t => showNode(L + 1, j, total * t), id);
      links[L][j].forEach(l => l.setAttribute("opacity", 0.22));

      res[j] = total;
      drawEquation({ W, v: input, res, row: -1, padRows: pad, names });
    }
    return res.slice(0, pos[L + 1].length);
  }

  const stages = [
    async id => {
      markStep(0);
      title("Layer 1: multiply");
      note("Each row of weights is multiplied with the inputs and added up. That gives one neuron.");
      h = await multiplyLayer(0, x, id);
    },
    async id => {
      markStep(1);
      title("ReLU: drop negatives");
      const neg = h.map((v, i) => (v < 0 ? i + 1 : null)).filter(Boolean);
      say(neg.length
        ? `Neuron ${neg.join(" and ")} came out negative,\nso ${neg.length > 1 ? "they become" : "it becomes"} 0.\nThe rest are kept as they are.`
        : "Every neuron is positive,\nso nothing changes.");
      note("ReLU switches off any neuron with a negative value. Only active neurons pass information on.");
      drawEquation({ W: W1, v: x, res: h, padRows: [], names: NAMES1 });
      await wait(600, id);
      await tween(900, t => h.forEach((v, i) => { if (v < 0) showNode(1, i, v * (1 - t)); }), id);
      drawEquation({ W: W1, v: x, res: h.map(relu), padRows: [], names: NAMES1 });
    },
    async id => {
      markStep(2);
      title("Layer 2: multiply");
      note("Same idea again. Only 2 scores are needed, so the last two rows are zero padding to fill the 4×4 matrix.");
      y = await multiplyLayer(1, h.map(relu), id);
    },
    async id => {
      markStep(3);
      title("Result: pick the winner");
      const win = y[0] >= y[1] ? 0 : 1;
      say(`Class A scores ${minus(y[0])}.\nClass B scores ${minus(y[1])}.\nClass ${CLASSES[win]} is higher, so the network picks ${CLASSES[win]}.`);
      note("Change an input value below and watch the answer move.");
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
    say("Press Play to send the four input\nvalues through the network.");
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
      badge.textContent = `computed on ${d.backend.toUpperCase()} · ${same ? "matches" : "MISMATCH"}`;
      badge.className = "badge " + (same ? "ok" : "bad");
    } catch (e) {
      if (mine !== checkId) return;
      badge.textContent = "computed in browser";
      badge.className = "badge";
    }
  }

  // ---- Input sliders -----------------------------------------------------
  let rerun;
  x.forEach((v, i) => {
    const lab = document.createElement("label");
    lab.innerHTML = `<div class="row">Input ${i + 1} <span>${minus(v)}</span></div>`;
    const r = document.createElement("input");
    r.type = "range"; r.min = -4; r.max = 4; r.step = 1; r.value = v;
    r.setAttribute("aria-label", `Input ${i + 1}`);
    r.oninput = () => {
      x[i] = +r.value;
      lab.querySelector("span").textContent = minus(x[i]);
      reset();
      checkBackend();
      clearTimeout(rerun);
      rerun = setTimeout(() => runStages(true), 350);
    };
    lab.appendChild(r);
    $("inputs").appendChild(lab);
  });

  reset();
  checkBackend();
})();
