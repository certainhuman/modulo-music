"use strict";
// Lyrics in the cover's place, for a share page's script: the words of
// what plays, and when they are timed, the line sung now bright and kept in
// the middle as the song goes on. Lyrics, shown only for a song that has
// some, swaps the cover for them and back.
window.modulo = window.modulo || {};
window.modulo.lyrics = function (now) {
  const button = document.getElementById("lyrics-btn");
  const box = document.getElementById("lyrics");
  if (!button || !box) return { show() {} };
  const holder = box.parentElement;
  const esc = text => String(text).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

  let song = null;    // what the lyrics shown are of
  let lines = null;   // their times, when they are timed
  let current = -1;   // the line sung now
  let open = false;
  let heldUntil = 0;  // a hand scrolled them: left there until then

  function setOpen(on) {
    open = on;
    holder.classList.toggle("lyrics-on", on);
    button.classList.toggle("on", on);
    button.setAttribute("aria-pressed", String(on));
    if (on) follow(true);
  }

  function draw(found) {
    current = -1;
    lines = found && found.lines && found.lines.length ? found.lines : null;
    if (!found) box.innerHTML = "";
    else if (found.instrumental) box.innerHTML = '<p class="note">Instrumental</p>';
    else if (lines) box.innerHTML = lines.map(line => `<p>${line.text ? esc(line.text) : "♪"}</p>`).join("");
    else box.innerHTML = (found.plain || "").split("\n").map(line => `<p>${esc(line) || "&nbsp;"}</p>`).join("");
    box.classList.toggle("timed", Boolean(lines));
    box.scrollTop = 0;
    button.hidden = !found;
    if (!found && open) setOpen(false);
    follow(true);
  }

  /// The lyrics of `id`, from `url`; with no ID, none.
  function show(id, url) {
    if (id === song) return;
    song = id;
    // Never another song's words meanwhile.
    box.innerHTML = "";
    lines = null;
    if (!id) return draw(null);
    fetch(url, { cache: "no-store" })
      .then(answer => answer.ok ? answer.json() : null)
      .catch(() => null)
      .then(found => { if (song === id) draw(found); });
  }

  function follow(jump) {
    if (!open || !lines) return;
    const at = now();
    let i = -1;
    while (i + 1 < lines.length && lines[i + 1].time_ms <= at) i++;
    if (i === current && jump !== true) return;
    const rows = box.children;
    rows[current]?.classList.remove("now");
    current = i;
    rows[i]?.classList.add("now");
    const row = rows[Math.max(i, 0)];
    if (row && (jump === true || Date.now() > heldUntil)) {
      box.scrollTo({
        top: row.offsetTop - box.clientHeight / 2 + row.offsetHeight / 2,
        behavior: jump === true ? "auto" : "smooth",
      });
    }
  }

  button.addEventListener("click", () => setOpen(!open));
  for (const kind of ["wheel", "touchmove"]) {
    box.addEventListener(kind, () => { heldUntil = Date.now() + 4000; }, { passive: true });
  }
  setInterval(follow, 200);
  return { show };
};
