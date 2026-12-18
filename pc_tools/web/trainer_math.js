// The chip's maths written in JavaScript (same rounding and shifts), so the page can follow the training.
(function (root) {
  // run one flower through the network and return the middle values, the three sums and the winner
  function forward(net, x) {
    // layer 1: multiply and add, then ReLU and scale down (divide by 256)
    const acc1 = net.w1.map((row, j) => row.reduce((s, w, i) => s + w * x[i], net.b1[j]));
    const h = acc1.map(a => Math.max(0, Math.floor(a / 256)));
    // layer 2: one sum for each species
    const acc2 = net.w2.map((row, k) => row.reduce((s, w, j) => s + w * h[j], net.b2[k]));
    let decision = 0;                       // the biggest sum wins (a tie goes to the lower number, like the chip)
    acc2.forEach((v, k) => { if (v > acc2[decision]) decision = k; });
    return { h, sums: acc2, decision };
  }

  // The network part-way between two rounds of training, rounded to whole numbers like the chip's weights.
  function blend(a, b, t) {
    const mix = (u, v) => Math.round(u + (v - u) * t);
    return {
      w1: a.w1.map((r, j) => r.map((w, i) => mix(w, b.w1[j][i]))),
      b1: a.b1.map((w, j) => mix(w, b.b1[j])),
      w2: a.w2.map((r, k) => r.map((w, j) => mix(w, b.w2[k][j]))),
      b2: a.b2.map((w, k) => mix(w, b.b2[k])),
    };
  }

  // the biggest weight in a list of networks
  const maxWeight = nets => Math.max(1, ...nets.flatMap(n => [...n.w1.flat(), ...n.w2.flat()].map(Math.abs)));

  const api = { forward, blend, maxWeight };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.TrainerMath = api;
})(typeof window !== "undefined" ? window : globalThis);
