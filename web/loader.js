// Loads the page scripts in order: app.js (the animation, used by both modes) and train.js
// (the training page, which decides at start-up whether this server is Mode A or Mode B).
(async () => {
  try {
    const response = await fetch("/mode", { cache: "no-store", signal: AbortSignal.timeout(2000) });
    window.matrixCoreMode = response.ok ? await response.json() : null;
  } catch {
    window.matrixCoreMode = null;
  }
  const scripts = window.matrixCoreMode?.mode === "inference" && window.matrixCoreMode.sync
    ? ["inference_sync.js", "app.js", "train.js"] : ["app.js", "train.js"];
  for (const src of scripts) {
    await new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error(`could not load ${src}`));
      document.body.appendChild(s);
    });
  }
})();
