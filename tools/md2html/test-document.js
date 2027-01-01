// Runs document.js against a minimal stand-in for the browser. No arguments.
const code = require("fs").readFileSync(`${__dirname}/document.js`, "utf8");
const store = {};
const localStorage = { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
const make = () => { const on = {}; return { checked: false, addEventListener: (e, f) => { on[e] = f; }, fire: e => on[e]() }; };
let answer = true;
function load() {
  const reset = make();
  const cards = ["A1", "A2", "B1", "B2"].map(number => {
    const parts = { ".number": { textContent: number }, ".upto": make() }, tick = make();
    tick.closest = () => ({ querySelector: s => parts[s] });
    return { tick, upto: parts[".upto"] };
  });
  const document = { body: { dataset: { source: "d" } }, getElementById: id => (id === "reset" ? reset : null), querySelectorAll: s => (s === ".tick" ? cards.map(c => c.tick) : []) };
  new Function("document", "localStorage", "confirm", code)(document, localStorage, () => answer);
  return { cards, reset, ticked: () => cards.map(c => (c.tick.checked ? 1 : 0)).join("") };
}
const check = (what, got, want) => console.log(got === want ? "PASS" : `FAIL (${got})`, what);
let p = load();
check("first visit: nothing ticked", p.ticked(), "0000");
p.cards[2].upto.fire("click"); check("up to here ticks this step and all before it", p.ticked(), "1110");
p = load(); check("the ticks are kept", p.ticked(), "1110");
p.cards[0].tick.checked = false; p.cards[0].tick.fire("change");
check("one tick can be taken away", load().ticked(), "0110");
answer = false; p = load(); p.reset.fire("click"); check("clear all, answered no: the ticks stay", p.ticked(), "0110");
answer = true; p.reset.fire("click"); check("clear all: nothing ticked", p.ticked(), "0000");
check("clear all is kept after a reload", load().ticked(), "0000");
