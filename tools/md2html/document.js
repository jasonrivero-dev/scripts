const COPIED_MS = 1500;
const STORE = `md2page:${document.body.dataset.source}`;
let state = {};
try { state = JSON.parse(localStorage.getItem(STORE)) || {}; } catch { state = {}; }

async function copy(button) {
  const text = button.previousElementSibling;
  try { await navigator.clipboard.writeText(text.textContent); button.textContent = "Copied"; }
  catch { getSelection().selectAllChildren(text); button.textContent = "Press Ctrl+C"; }
  setTimeout(() => { button.textContent = "Copy"; }, COPIED_MS);
}
document.querySelectorAll(".copy").forEach(b => b.addEventListener("click", () => copy(b)));

const ticks = [...document.querySelectorAll(".tick")];
const keyOf = (tick, i) => `${tick.closest(".card").querySelector(".number").textContent} ${i}`;
function save() {
  ticks.forEach((tick, i) => { state[keyOf(tick, i)] = tick.checked; });
  localStorage.setItem(STORE, JSON.stringify(state));
}
ticks.forEach((tick, i) => {
  const key = keyOf(tick, i);
  if (key in state) tick.checked = state[key];
  tick.addEventListener("change", save);
  tick.closest(".card").querySelector(".upto").addEventListener("click", () => {
    ticks.slice(0, i + 1).forEach(t => { t.checked = true; });
    save();
  });
});

document.getElementById("reset")?.addEventListener("click", () => {
  if (!confirm("Clear every tick in this guide?")) return;
  ticks.forEach(t => { t.checked = false; });
  save();
});
