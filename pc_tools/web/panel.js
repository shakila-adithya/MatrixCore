// Watches the board's own buttons by asking the server, and turns each change into an event for the page.
(function (root) {
  function PanelFollower(options = {}) {
    const fetchFn = options.fetch || (typeof fetch === "function" ? fetch.bind(root) : null);
    const emit = options.emit || ((name, detail) => root.dispatchEvent(new CustomEvent(name, { detail })));
    const interval = options.interval || 250;
    const self = { last: null, running: false, timer: null };

    // one check: ask the server, compare with the last answer, and send an event for anything that changed:
    // board-flower (measurements), board-engine (engine switch), board-play (classify pressed), board-train (training started)
    // With no board the server says "not available" and the watching stops.
    self.tick = async function () {
      let p;
      try { p = await (await fetchFn("/panel")).json(); } catch (e) { return; }
      if (!p || p.available === false) { self.stop(); return; }
      if (p.error || !p.tenths) return;
      const prev = self.last;
      self.last = p;
      const raw = p.tenths.map(t => t / 10);
      if (!prev || prev.tenths.join(",") !== p.tenths.join(",")) emit("board-flower", { raw, tenths: p.tenths.slice() });
      if (!prev || prev.engine !== p.engine) emit("board-engine", { engine: p.engine });
      if (prev && prev.run_seq !== p.run_seq) {
        emit("board-play", { raw, engine: p.engine, decision: p.decision, cycles: p.cycles });
      }
      if (prev && prev.train_seq !== p.train_seq) emit("board-train", { seed: p.seed, epochs: p.epochs });
    };

    // begin checking regularly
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
  // loader.js starts it once app.js and train.js are ready to listen.
  if (typeof document !== "undefined") root.panelFollower = PanelFollower();
})(typeof window !== "undefined" ? window : globalThis);
