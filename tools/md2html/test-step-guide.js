// Runs step_guide.js against a minimal stand-in for the browser. Argument: a guide page with three steps, the second optional.
const fs = require("fs");
const page = fs.readFileSync(process.argv[2], "utf8");
const code = page.match(/<script>([\s\S]*)<\/script>\s*<\/body>/)[1];
const store = {};
const localStorage = { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
const make = (extra = {}) => {
  const on = {}, classes = new Set();
  return { addEventListener: (e, f) => { on[e] = f; }, click: () => on.click(), scrollIntoView() {}, classes,
    classList: { toggle: (c, yes) => (yes ? classes.add(c) : classes.delete(c)) }, ...extra };
};
function load(hash = "") {
  let changed = () => {};
  const location = { get hash() { return hash; }, set hash(v) { hash = `#${v}`; changed(); } };
  const steps = [...page.matchAll(/<article class="panel" id="(step-\d+)" data-key="([^"]*)">([\s\S]*?)<\/article>/g)].map(m => {
    const parts = { ".done": make(), ".undo": make(), ".upto": make(), ".skip": m[3].includes('class="skip"') ? make() : null };
    return make({ id: m[1], dataset: { key: m[2] }, parts, querySelector: s => parts[s] });
  });
  const entries = Object.fromEntries(steps.map(s => [`nav li a[href="#${s.id}"]`, { parentElement: make() }]));
  const ids = { start: make({ id: "start" }), bar: make(), count: make(), reset: make() }, begin = make();
  const document = { body: { dataset: { source: "g" } }, getElementById: i => ids[i],
    querySelector: s => (s === ".begin" ? begin : entries[s]), querySelectorAll: s => (s === ".copy" ? [] : steps) };
  new Function("document", "localStorage", "location", "confirm", "addEventListener", code)(
    document, localStorage, location, () => true, (_, f) => { changed = f; });
  const shown = () => [ids.start, ...steps].filter(p => p.classes.has("shown")).map(p => p.id).join();
  return { steps, ids, begin, shown };
}
const check = (what, got, want) => console.log(got === want ? "PASS" : `FAIL (${got})`, what);
let p = load();
check("first visit: before you start", p.shown(), "start");
p.begin.click(); check("go to the current step", p.shown(), "step-1");
p.steps[0].parts[".done"].click(); check("done shows the next step", p.shown(), "step-2");
p = load(); check("a later visit opens the current step", p.shown(), "step-2");
p.steps[1].parts[".skip"].click(); check("skip shows the next step", p.shown(), "step-3");
p.steps[0].parts[".undo"].click(); p = load(); check("not done makes it current again", p.shown(), "step-1");
check("a link to a step opens it", load("#step-3").shown(), "step-3");
p.ids.reset.click(); check("clear all: before you start", p.shown(), "start");
p.steps[2].parts[".upto"].click(); check("mark up to here", p.ids.count.textContent, "3 of 3 steps finished");
