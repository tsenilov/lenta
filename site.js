const movie = document.querySelector("video");
const motion = matchMedia("(prefers-reduced-motion: reduce)");
if (!motion.matches && !navigator.connection?.saveData) {
  movie.muted = true;
  movie.autoplay = true;
  movie.play().catch(() => { /* Keep native controls if autoplay is blocked. */ });
}
motion.addEventListener("change", () => { if (motion.matches) movie.pause(); });
const gallery = document.querySelector(".gallery");
const detail = document.querySelector("#detail");
const tabs = document.querySelectorAll(".switch button");
for (const tab of tabs) {
  tab.addEventListener("click", () => {
    for (const other of tabs) other.setAttribute("aria-pressed", String(tab === other));
    const { state, src, alt, copy } = tab.dataset;
    gallery.dataset.state = state;
    gallery.href = src;
    gallery.firstElementChild.src = src;
    gallery.firstElementChild.alt = alt;
    detail.textContent = copy;
  });
}
