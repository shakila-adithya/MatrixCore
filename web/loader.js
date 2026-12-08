// Loads the page scripts in order: app.js (the animation, used by both modes) and train.js
// (the training page, which decides at start-up whether this server is Mode A or Mode B).
(async () => {
  for (const src of ["app.js", "train.js"]) {
    await new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error(`could not load ${src}`));
      document.body.appendChild(s);
    });
  }
})();
