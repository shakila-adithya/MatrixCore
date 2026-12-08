// Loads the page scripts in order. With /?trained (opened from the training page) it first
// replaces the built-in model with the weights the FPGA learned, converted to 8 bit by the
// training server, so the same systolic animation can show them.
(async () => {
  const trained = new URLSearchParams(location.search).has("trained");
  const scripts = ["app.js"];
  if (trained) {
    try {
      const r = await fetch("/trained_model");
      const d = await r.json();
      if (!r.ok || d.error) throw new Error(d.error || `request failed (${r.status})`);
      Object.assign(NN_MODEL, d);   // NN_MODEL comes from model.js
      document.getElementById("intro").textContent =
        "These are the weights the FPGA learned, converted to 8 bit. The animation below runs them " +
        "through the same systolic view as the trained network.";
      const back = document.createElement("a");
      back.href = "/";
      back.className = "backlink";
      back.textContent = "← Back to training";
      document.querySelector(".titleRow").insertBefore(back, document.getElementById("engineBox"));
    } catch (e) {
      document.body.insertAdjacentHTML("afterbegin",
        `<p class="loadError">Could not load the learned weights: ${e.message}. <a href="/">Back to training</a></p>`);
      return;
    }
  } else {
    scripts.push("train.js");
  }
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
