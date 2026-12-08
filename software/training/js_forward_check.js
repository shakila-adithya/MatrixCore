// Reads {cases: [{net, x, expected: {h, acc2, decision}}]} on stdin and checks web/trainer_math.js
// against the numbers the Python model computed. Used by test_training_server.py.
const path = require("path");
const math = require(path.join(__dirname, "..", "..", "web", "trainer_math.js"));
let input = "";
process.stdin.on("data", d => { input += d; });
process.stdin.on("end", () => {
  const { cases } = JSON.parse(input);
  let bad = 0;
  for (const c of cases) {
    const got = math.forward(c.net, c.x);
    if (JSON.stringify(got.h) !== JSON.stringify(c.expected.h) ||
        JSON.stringify(got.sums) !== JSON.stringify(c.expected.acc2) ||
        got.decision !== c.expected.decision) bad++;
  }
  console.log(JSON.stringify({ checked: cases.length, bad }));
  process.exit(bad ? 1 : 0);
});
