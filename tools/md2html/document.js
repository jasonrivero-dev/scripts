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

document.querySelectorAll(".tick").forEach((tick, i) => {
  const key = `${i} ${tick.closest(".card").querySelector("pre, .action").textContent}`;
  if (key in state) tick.checked = state[key];
  tick.addEventListener("change", () => {
    state[key] = tick.checked;
    localStorage.setItem(STORE, JSON.stringify(state));
  });
});
