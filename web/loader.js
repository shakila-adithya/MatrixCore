// Loads the page scripts in order: panel.js (follows the board's buttons), app.js (the animation,
// used by both modes) and train.js
// (the training page, which decides at start-up whether this server is Mode A or Mode B).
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
  if (window.panelFollower) window.panelFollower.start();   // every listener is in place now
})();
