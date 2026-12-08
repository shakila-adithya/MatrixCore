// The arithmetic of the on-chip trainer's forward pass, in JavaScript, so the page can run the
// network at every epoch of the playback. It must give the same integers as forward() in
// training/fpga_trainer_model/fixed_point_trainer.py (software/training/test_training_server.py
// checks that with Node).
//
//   hidden = max(0, (W1 x + b1) >> 8)        sums = W2 hidden + b2        species = biggest sum
// ">> 8" on whole numbers is floor division by 256, which is what Math.floor does here.
(function (root) {
  function forward(net, x) {
    const acc1 = net.w1.map((row, j) => row.reduce((s, w, i) => s + w * x[i], net.b1[j]));
    const h = acc1.map(a => Math.max(0, Math.floor(a / 256)));
    const acc2 = net.w2.map((row, k) => row.reduce((s, w, j) => s + w * h[j], net.b2[k]));
    let decision = 0;                       // ties go to the lowest index, like the chip
    acc2.forEach((v, k) => { if (v > acc2[decision]) decision = k; });
    return { h, sums: acc2, decision };
  }

  // The network part-way between two epochs, rounded to whole numbers like the chip's weights.
  function blend(a, b, t) {
    const mix = (u, v) => Math.round(u + (v - u) * t);
    return {
      w1: a.w1.map((r, j) => r.map((w, i) => mix(w, b.w1[j][i]))),
      b1: a.b1.map((w, j) => mix(w, b.b1[j])),
      w2: a.w2.map((r, k) => r.map((w, j) => mix(w, b.w2[k][j]))),
      b2: a.b2.map((w, k) => mix(w, b.b2[k])),
    };
  }

  const maxWeight = nets => Math.max(1, ...nets.flatMap(n => [...n.w1.flat(), ...n.w2.flat()].map(Math.abs)));

  const api = { forward, blend, maxWeight };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.TrainerMath = api;
})(typeof window !== "undefined" ? window : globalThis);
