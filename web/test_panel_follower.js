// Tests for panel.js (no browser needed). Run: node web/test_panel_follower.js
const assert = require("assert");
const PanelFollower = require("./panel.js");

const state = (over = {}) => Object.assign({
  available: true, tenths: [59, 28, 43, 13], selected: 0, engine: 2, run_seq: 0, decision: 1,
  cycles: 30, seed: 44257, epochs: 100, train_seq: 0,
}, over);

function follower(script) {
  const events = [];
  let i = 0;
  const fetch = async () => {
    const next = script[Math.min(i++, script.length - 1)];
    if (next instanceof Error) throw next;
    return { json: async () => next };
  };
  const f = PanelFollower({ fetch, emit: (name, detail) => events.push([name, detail]) });
  return { f, events, names: () => events.map(e => e[0]) };
}

(async () => {
  // the first answer is adopted: flower and engine, but no Play and no training
  let t = follower([state()]);
  await t.f.tick();
  assert.deepStrictEqual(t.names(), ["board-flower", "board-engine"]);
  assert.deepStrictEqual(t.events[0][1].raw, [5.9, 2.8, 4.3, 1.3]);
  assert.strictEqual(t.events[1][1].engine, 2);

  // nothing changed: nothing happens
  t = follower([state(), state(), state()]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick(); await t.f.tick();
  assert.deepStrictEqual(t.names(), []);

  // the arrow buttons: a new flower, negative values included
  t = follower([state(), state({ tenths: [60, 28, 43, -2] })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.names(), ["board-flower"]);
  assert.deepStrictEqual(t.events[0][1].raw, [6.0, 2.8, 4.3, -0.2]);

  // the engine switch
  t = follower([state(), state({ engine: 0 })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.events, [["board-engine", { engine: 0 }]]);

  // Play: the flower arrives first, then the play, with what the board answered
  t = follower([state(), state({ tenths: [61, 28, 43, 13], run_seq: 1, decision: 2 })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.names(), ["board-flower", "board-play"]);
  assert.strictEqual(t.events[1][1].decision, 2);

  // the answer counter wraps around at 255
  t = follower([state({ run_seq: 255 }), state({ run_seq: 0 })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.names(), ["board-play"]);

  // a training started on the board
  t = follower([state(), state({ train_seq: 1, seed: 0x1234, epochs: 100 })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.events, [["board-train", { seed: 0x1234, epochs: 100 }]]);

  // no board: polling stops for good
  t = follower([{ available: false }, state()]);
  t.f.running = true;
  await t.f.tick();
  assert.strictEqual(t.f.running, false);
  assert.deepStrictEqual(t.names(), []);

  // a board that does not answer for a moment (error replies, network errors) is asked again
  t = follower([state(), { available: true, error: "timeout" }, new Error("network"), state({ tenths: [62, 28, 43, 13] })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick(); await t.f.tick();
  assert.deepStrictEqual(t.names(), []);
  await t.f.tick();
  assert.deepStrictEqual(t.names(), ["board-flower"]);
  assert.deepStrictEqual(t.f.last.tenths, [62, 28, 43, 13]);

  // A slow panel read cannot be overtaken by a newer poll.
  let polls = 0, finishPoll;
  const f = PanelFollower({
    fetch: () => { polls++; return new Promise(resolve => { finishPoll = resolve; }); },
    emit: () => {},
  });
  const pending = f.tick();
  await f.tick();
  assert.strictEqual(polls, 1);
  finishPoll({ json: async () => state() });
  await pending;

  // Reset clears the result and must not be replayed as a button press.
  t = follower([state({ run_seq: 12 }), state({ has_result: false })]);
  await t.f.tick(); t.events.length = 0;
  await t.f.tick();
  assert.deepStrictEqual(t.names(), []);

  console.log("OK: PanelFollower, 11 scenarios");
})().catch(e => { console.error(e); process.exit(1); });
