// Follows the board's own buttons (rtl/shared/panel/board_panel.v is the hardware side).
// The server reads the panel state from the board (GET /panel); this turns every change into an
// event on `window`, so every page reacts the same way:
//
//   board-flower  the measurements changed      detail: { raw: [cm x4], tenths: [x4] }
//                 (also once on the first answer, so a page that opens adopts the board's flower)
//   board-engine  the engine changed            detail: { engine: 0 | 1 | 2 }
//   board-play    Play was pressed on the board detail: { raw, engine, decision, cycles }
//   board-train   a training was started there  detail: { seed, epochs }
//
// Without a board /panel says `available: false` and the polling stops. A board that is busy or
// does not answer for a moment is simply asked again.
(function (root) {
  function PanelFollower(options = {}) {
    const fetchFn = options.fetch || (typeof fetch === "function" ? fetch.bind(root) : null);
    const emit = options.emit || ((name, detail) => root.dispatchEvent(new CustomEvent(name, { detail })));
    const interval = options.interval || 250;
    const self = { last: null, running: false, timer: null };
    let reading = false;

    self.tick = async function () {
      if (reading) return;
      reading = true;
      let p;
      try { p = await (await fetchFn("/panel")).json(); } catch (e) { return; }
      finally { reading = false; }
      if (!p || p.available === false) { self.stop(); return; }
      if (p.error || !p.tenths) return;
      const prev = self.last;
      self.last = p;
      const raw = p.tenths.map(t => t / 10);
      if (!prev || prev.tenths.join(",") !== p.tenths.join(",")) {
        emit("board-flower", { raw, tenths: p.tenths.slice(), initial: !prev });
      }
      if (!prev || prev.engine !== p.engine) emit("board-engine", { engine: p.engine });
      if (prev && p.has_result !== false && prev.run_seq !== p.run_seq) {
        emit("board-play", { raw, engine: p.engine_used ?? p.engine, decision: p.decision, cycles: p.cycles });
      }
      if (prev && prev.train_seq !== p.train_seq) emit("board-train", { seed: p.seed, epochs: p.epochs });
    };

    self.start = function () {
      if (self.running) return;
      self.running = true;
      self.tick();
      self.timer = setInterval(self.tick, interval);
    };
    self.stop = function () {
      self.running = false;
      clearInterval(self.timer);
      self.timer = null;
    };
    return self;
  }

  root.PanelFollower = PanelFollower;
  if (typeof module !== "undefined" && module.exports) module.exports = PanelFollower;
  // The page's loader starts it once app.js and train.js are in place and listening.
  if (typeof document !== "undefined") root.panelFollower = PanelFollower();
})(typeof window !== "undefined" ? window : globalThis);
