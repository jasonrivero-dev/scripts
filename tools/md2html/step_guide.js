const COPIED_MS = 1500;
const STORE = `md2page:${document.body.dataset.source}`;
const start = document.getElementById("start");
const steps = [...document.querySelectorAll(".panel[data-key]")];
const entry = step => document.querySelector(`nav li a[href="#${step.id}"]`).parentElement;
let state = {};
try { state = JSON.parse(localStorage.getItem(STORE)) || {}; } catch { state = {}; }

const finished = step => Boolean(state[step.dataset.key]);
const current = () => steps.find(step => !finished(step)) || steps[steps.length - 1];
const show = panel => { if (location.hash === `#${panel.id}`) draw(); else location.hash = panel.id; };

function draw() {
  const shown = [start, ...steps].find(panel => location.hash === `#${panel.id}`) || (Object.keys(state).length ? current() : start);
  start.classList.toggle("shown", shown === start);
  steps.forEach(step => {
    for (const part of [step, entry(step)]) {
      part.classList.toggle("shown", step === shown);
      part.classList.toggle("finished", finished(step));
    }
  });
  if (shown !== start) entry(shown).scrollIntoView({ block: "nearest" });
  const total = steps.filter(finished).length;
  document.getElementById("bar").max = steps.length;
  document.getElementById("bar").value = total;
  document.getElementById("count").textContent = `${total} of ${steps.length} steps finished`;
}

function save(change) {
  change();
  localStorage.setItem(STORE, JSON.stringify(state));
}

function finish(step, value) {
  save(() => { state[step.dataset.key] = value; });
  show(steps.slice(steps.indexOf(step) + 1).find(next => !finished(next)) || current());
}

async function copy(button) {
  const text = button.previousElementSibling;
  try { await navigator.clipboard.writeText(text.textContent); button.textContent = "Copied"; }
  catch { getSelection().selectAllChildren(text); button.textContent = "Press Ctrl+C"; }
  setTimeout(() => { button.textContent = "Copy"; }, COPIED_MS);
}

steps.forEach((step, i) => {
  step.querySelector(".done").addEventListener("click", () => finish(step, "done"));
  step.querySelector(".skip")?.addEventListener("click", () => finish(step, "skipped"));
  step.querySelector(".undo").addEventListener("click", () => { save(() => { delete state[step.dataset.key]; }); draw(); });
  step.querySelector(".upto").addEventListener("click", () => {
    save(() => steps.slice(0, i).forEach(s => { state[s.dataset.key] ||= "done"; }));
    finish(step, "done");
  });
});
document.querySelectorAll(".copy").forEach(b => b.addEventListener("click", () => copy(b)));
document.querySelector(".begin").addEventListener("click", () => show(current()));
document.getElementById("reset").addEventListener("click", () => {
  if (!confirm("Clear every tick and start again at step 1?")) return;
  save(() => { state = {}; });
  show(start);
});
addEventListener("hashchange", draw);
draw();
