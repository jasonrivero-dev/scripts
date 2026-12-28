// Runs document.js against a minimal stand-in for the browser. No arguments.
const code = require("fs").readFileSync(`${__dirname}/document.js`, "utf8");
const store = {};
const localStorage = { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
const make = () => { const on = {}; return { checked: false, addEventListener: (e, f) => { on[e] = f; }, fire: e => on[e]() }; };
function load() {
  const cards = ["A1", "A2", "B1", "B2"].map(number => {
    const parts = { ".number": { textContent: number }, ".upto": make() }, tick = make();
    tick.closest = () => ({ querySelector: s => parts[s] });
    return { tick, upto: parts[".upto"] };
  });
  const document = { body: { dataset: { source: "d" } }, querySelectorAll: s => (s === ".tick" ? cards.map(c => c.tick) : []) };
  new Function("document", "localStorage", code)(document, localStorage);
  return { cards, ticked: () => cards.map(c => (c.tick.checked ? 1 : 0)).join("") };
}
const check = (what, got, want) => console.log(got === want ? "PASS" : `FAIL (${got})`, what);
let p = load();
check("first visit: nothing ticked", p.ticked(), "0000");
p.cards[2].upto.fire("click"); check("up to here ticks this step and all before it", p.ticked(), "1110");
p = load(); check("the ticks are kept", p.ticked(), "1110");
p.cards[0].tick.checked = false; p.cards[0].tick.fire("change");
check("one tick can be taken away", load().ticked(), "0110");
