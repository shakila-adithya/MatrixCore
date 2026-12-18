// Loads the page's scripts one after another: panel.js, app.js, then train.js.
(async () => {
  for (const src of ["panel.js", "app.js", "train.js"]) {
    await new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error(`could not load ${src}`));
      document.body.appendChild(s);
    });
  }
  if (window.panelFollower) window.panelFollower.start();   // everything is loaded and listening, so start watching the board
})();
