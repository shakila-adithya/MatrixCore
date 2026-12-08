(() => {
  // ---- The network: 4 inputs -> 4 hidden (ReLU) -> 2 outputs -------------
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
  const OUT_NAMES = ["A", "B"];
  const x = [3, 1, -2, 2];

  const matVec = (W, v) => W.map(row => row.reduce((s, w, i) => s + w * v[i], 0));
  const relu = v => Math.max(0, v);

  // ---- Layout ------------------------------------------------------------
  const NS = "http://www.w3.org/2000/svg";
  const COL_X = [100, 320, 540];
  const yIn  = i => 70 + i * 90;
  const yHid = i => 70 + i * 90;
  const yOut = i => 160 + i * 100;
  const pos = [
    x.map((_, i) => [COL_X[0], yIn(i)]),
    [0, 1, 2, 3].map(i => [COL_X[1], yHid(i)]),
    [0, 1].map(i => [COL_X[2], yOut(i)]),
  ];

  const svg = document.getElementById("net");
  const el = (name, attrs = {}, parent = svg) => {
    const n = document.createElementNS(NS, name);
    for (const k in attrs) n.setAttribute(k, attrs[k]);
    parent.appendChild(n);
    return n;
  };

  ["Input", "Hidden", "Output"].forEach((t, c) => {
    const e = el("text", { x: COL_X[c], y: 28, "text-anchor": "middle", class: "colLabel" });
    e.textContent = t;
  });

  // connections
  const lineGroup = el("g");
  const links = [[], []]; // links[layer][to][from]
  const weights = [W1, W2];
  for (let L = 0; L < 2; L++) {
    pos[L + 1].forEach((to, j) => {
      links[L][j] = pos[L].map((from, i) => {
        const w = weights[L][j][i];
        const ln = el("line", {
          x1: from[0], y1: from[1], x2: to[0], y2: to[1],
          stroke: w >= 0 ? "var(--pos)" : "var(--neg)",
          "stroke-width": w === 0 ? 0 : 0.6 + Math.abs(w) * 0.9,
          "stroke-linecap": "round",
          opacity: 0.22,
        }, lineGroup);
        return ln;
      });
    });
  }

  // pulses live above lines, below nodes
  const pulseGroup = el("g");

  // nodes
  const nodes = pos.map((col, c) => col.map(([cx, cy]) => {
    const g = el("g");
    el("circle", { cx, cy, r: 24, fill: "var(--paper)", stroke: "var(--ink)", "stroke-width": 1 }, g);
    const fill = el("circle", { cx, cy, r: 23, fill: "var(--pos)", "fill-opacity": 0 }, g);
    const ring = el("circle", { cx, cy, r: 28, fill: "none", stroke: "var(--ink)", "stroke-width": 1.5, opacity: 0 }, g);
    const txt = el("text", { x: cx, y: cy, class: "nodeVal" }, g);
    return { fill, ring, txt };
  }));

  const outLabels = OUT_NAMES.map((n, i) => {
    const t = el("text", { x: COL_X[2] + 40, y: yOut(i), class: "outLabel" });
    t.textContent = "class " + n;
    return t;
  });

  // ---- Display state -----------------------------------------------------
  const SCALE = [4, 12, 30];
  function showNode(c, i, value, visible = true) {
    const n = nodes[c][i];
    if (!visible) { n.txt.textContent = ""; n.fill.setAttribute("fill-opacity", 0); return; }
    const v = Math.round(value);
    n.txt.textContent = v;
    n.fill.setAttribute("fill", v < 0 ? "var(--neg)" : "var(--pos)");
    n.fill.setAttribute("fill-opacity", Math.min(0.85, Math.abs(v) / SCALE[c] * 0.85));
  }

  function resetView() {
    x.forEach((v, i) => showNode(0, i, v));
    nodes[1].forEach((_, i) => showNode(1, i, 0, false));
    nodes[2].forEach((_, i) => showNode(2, i, 0, false));
    nodes[2].forEach(n => n.ring.setAttribute("opacity", 0));
    outLabels.forEach(t => t.classList.remove("win"));
    links.flat(2).forEach(l => l.setAttribute("opacity", 0.22));
    pulseGroup.replaceChildren();
  }

  // ---- Side panel --------------------------------------------------------
  const $ = id => document.getElementById(id);
  const sign = n => (n < 0 ? `(${n})` : `${n}`);

  function drawMatrix(W, v, activeRow, dimRows = []) {
    const m = $("matrix");
    m.replaceChildren();
    W.forEach((row, r) => row.forEach(w => {
      const d = document.createElement("div");
      d.textContent = w;
      d.className = [
        r === activeRow ? "on" : "",
        dimRows.includes(r) ? "dim" : (w > 0 ? "pos" : w < 0 ? "neg" : "dim"),
      ].join(" ");
      m.appendChild(d);
    }));
    const vec = $("vector");
    vec.replaceChildren();
    v.forEach(a => {
      const d = document.createElement("div");
      d.textContent = a;
      vec.appendChild(d);
    });
  }

  const say = t => { $("say").textContent = t; };
  const title = t => { $("layerTitle").textContent = t; };
  const note = t => { $("note").textContent = t; };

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

  // ---- The stages --------------------------------------------------------
  let h = [];       // hidden pre-activation
  let y = [];       // output

  function pulse(from, to, color) {
    const c = el("circle", { r: 4, fill: color, cx: from[0], cy: from[1] }, pulseGroup);
    return { c, move: t => {
      c.setAttribute("cx", from[0] + (to[0] - from[0]) * t);
      c.setAttribute("cy", from[1] + (to[1] - from[1]) * t);
    }};
  }

  async function multiplyLayer(L, input, id) {
    const W = weights[L];
    const count = pos[L + 1].length;
    const result = [];
    for (let j = 0; j < count; j++) {
      drawMatrix(W, input, j, L === 1 ? [2, 3] : []);
      const terms = W[j].map((w, i) => `${sign(w)}×${sign(input[i])}`).join(" + ");
      const total = W[j].reduce((s, w, i) => s + w * input[i], 0);
      say(`${L === 0 ? "h" : "y"}${j + 1} = ${terms}\n    = ${total}`);

      links[L][j].forEach(l => l.setAttribute("opacity", 0.9));
      const ps = W[j].map((w, i) => pulse(pos[L][i], pos[L + 1][j], w >= 0 ? "var(--pos)" : "var(--neg)"));
      await tween(650, t => {
        ps.forEach(p => p.move(t));
      }, id);
      pulseGroup.replaceChildren();
      await tween(350, t => showNode(L + 1, j, total * t), id);
      links[L][j].forEach(l => l.setAttribute("opacity", 0.22));
      result.push(total);
    }
    return result;
  }

  const stages = [
    async id => {
      title("Layer 1 · W₁ × x");
      note("One row of W times the input vector gives one hidden neuron.");
      h = await multiplyLayer(0, x, id);
    },
    async id => {
      title("ReLU");
      drawMatrix(W1, x, -1);
      const neg = h.map((v, i) => v < 0 ? i + 1 : null).filter(Boolean);
      say(neg.length
        ? `Negative values become 0:\n    h${neg.join(", h")} → 0`
        : "All values are positive, so nothing changes.");
      note("ReLU keeps positive numbers and sets negative ones to zero.");
      await tween(900, t => h.forEach((v, i) => {
        if (v < 0) showNode(1, i, v * (1 - t));
      }), id);
    },
    async id => {
      title("Layer 2 · W₂ × h");
      note("Only 2 outputs are needed, so two rows of W₂ are zero padding for the 4×4 engine.");
      const hr = h.map(relu);
      y = await multiplyLayer(1, hr, id);
    },
    async id => {
      title("Result");
      const win = y[0] >= y[1] ? 0 : 1;
      drawMatrix(W2, h.map(relu), -1, [2, 3]);
      say(`Class ${OUT_NAMES[win]} scores highest\n    (${y[0]} vs ${y[1]})`);
      note("Change an input below to see the result move.");
      nodes[2][win].ring.setAttribute("opacity", 1);
      outLabels[win].classList.add("win");
      await wait(300, id);
    },
  ];

  // ---- Controller --------------------------------------------------------
  let stage = 0;
  let busy = false;

  function setButtons() {
    $("play").textContent = busy && !paused ? "Pause" : (busy && paused ? "Resume" : "Play");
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
    title("Ready");
    say("Press play, or step through one layer at a time.");
    note("");
    drawMatrix(W1, x, -1);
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
  // On file:// or without the server this fails quietly and the page keeps
  // using the in-browser maths above.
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
    lab.innerHTML = `x${i + 1} = <span>${v}</span>`;
    const r = document.createElement("input");
    r.type = "range"; r.min = -4; r.max = 4; r.step = 1; r.value = v;
    r.oninput = () => {
      x[i] = +r.value;
      lab.querySelector("span").textContent = r.value;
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
