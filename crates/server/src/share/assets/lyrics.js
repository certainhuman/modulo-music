"use strict";
// Lyrics in the cover's place, for a share page's script: the words of
// what plays, and when they are timed, the line sung now bright and kept in
// the middle as the song goes on. Lyrics, shown only for a song that has
// some, swaps the cover for them and back. Given `seek`, a timed line
// pressed plays the song from there.
window.modulo = window.modulo || {};
window.modulo.lyrics = function (now, seek) {
  const button = document.getElementById("lyrics-btn");
  const box = document.getElementById("lyrics");
  if (!button || !box) return { show() {} };
  const holder = box.parentElement;
  // The box keeps still, the cover's size and shape; the words scroll in it.
  const scroller = box.querySelector(".lines") || box;
  const esc = text => String(text).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

  let song = null;    // what the lyrics shown are of
  let url = null;     // where they are asked for
  let known = false;  // whether it is known what that song has: words or none
  let again = null;   // asking again, after an answer that said nothing
  let tries = 0;
  let lines = null;   // their times, when they are timed
  let current = -1;   // the line sung now
  let open = false;
  let heldUntil = 0;  // a hand scrolled them: left there until then

  box.classList.toggle("seekable", Boolean(seek));

  function setOpen(on) {
    open = on;
    holder.classList.toggle("lyrics-on", on);
    button.classList.toggle("on", on);
    button.setAttribute("aria-pressed", String(on));
    if (on) follow("at once");
  }

  function draw(found) {
    current = -1;
    lines = found && found.lines && found.lines.length ? found.lines : null;
    if (!found) scroller.innerHTML = "";
    else if (found.instrumental) scroller.innerHTML = '<p class="note">Instrumental</p>';
    else if (lines) scroller.innerHTML = lines.map(line => `<p>${line.text ? esc(line.text) : "♪"}</p>`).join("");
    else scroller.innerHTML = (found.plain || "").split("\n").map(line => `<p>${esc(line) || "&nbsp;"}</p>`).join("");
    box.classList.toggle("timed", Boolean(lines));
    scroller.scrollTop = 0;
    button.hidden = !found;
    if (!found && open) setOpen(false);
    follow("at once");
  }

  /// Asks for the lyrics of the song shown. A 404 says it has none; any
  /// other failure (the server busy, its lookup failed, a party's key not
  /// yet good) is asked again a while later, while that song is shown.
  function ask() {
    clearTimeout(again);
    if (known || !song) return;
    const id = song;
    fetch(url, { cache: "no-store" })
      .then(answer => {
        if (answer.ok) return answer.json();
        if (answer.status === 404) return null;
        throw new Error(String(answer.status));
      })
      .then(found => {
        if (song !== id || known) return;
        known = true;
        draw(found);
      })
      .catch(() => {
        if (song !== id || known) return;
        tries += 1;
        clearTimeout(again);
        again = setTimeout(ask, Math.min(60000, 2000 * 2 ** tries));
      });
  }

  /// The lyrics of `id`, from `address`; with no ID, none. The same song
  /// from a new address (a party's new key) is asked for again if what it
  /// has is not yet known.
  function show(id, address) {
    if (id === song && (known || address === url)) return;
    url = address;
    if (id !== song) {
      song = id;
      known = false;
      tries = 0;
      // Never another song's words meanwhile.
      scroller.innerHTML = "";
      lines = null;
      if (!id) {
        known = true;
        clearTimeout(again);
        return draw(null);
      }
    }
    ask();
  }

  /// Marks the line sung now and keeps it in the middle: "at once" when
  /// the lyrics have just come, or smoothly.
  function follow(how) {
    if (!open || !lines) return;
    const at = now();
    let i = -1;
    while (i + 1 < lines.length && lines[i + 1].time_ms <= at) i++;
    if (i === current && !how) return;
    const rows = scroller.children;
    rows[current]?.classList.remove("now");
    current = i;
    rows[i]?.classList.add("now");
    const row = rows[Math.max(i, 0)];
    if (row && (how || Date.now() > heldUntil)) {
      scroller.scrollTo({
        top: row.offsetTop - scroller.clientHeight / 2 + row.offsetHeight / 2,
        behavior: how === "at once" ? "auto" : "smooth",
      });
    }
  }

  button.addEventListener("click", () => setOpen(!open));
  if (seek) {
    scroller.addEventListener("click", event => {
      const row = event.target.closest("p");
      if (!lines || !row || row.parentElement !== scroller) return;
      const line = lines[[...scroller.children].indexOf(row)];
      if (!line) return;
      seek(line.time_ms);
      // Following again, from the line chosen.
      heldUntil = 0;
      follow("smoothly");
    });
  }
  for (const kind of ["wheel", "touchmove"]) {
    scroller.addEventListener(kind, () => { heldUntil = Date.now() + 4000; }, { passive: true });
  }
  setInterval(follow, 200);
  return { show };
};
