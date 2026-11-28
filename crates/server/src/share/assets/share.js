"use strict";
// The share page's player, over what the server rendered: the rows, the
// big play button and the bar on a page; the compact player in an embed.
(() => {
  const data = JSON.parse(document.getElementById("share-data").textContent);
  const PLAY = "M8 5v14l11-7z";
  const PAUSE = "M6 19h4V5H6v14zm8-14v14h4V5h-4z";
  const VOL_ON = "M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 8v8a4.47 4.47 0 0 0 2.5-4zM14 3.23v2.06a7 7 0 0 1 0 13.42v2.06A9 9 0 0 0 14 3.23z";
  const VOL_OFF = "M16.5 12A4.5 4.5 0 0 0 14 8v2.18l2.45 2.45c.03-.2.05-.41.05-.63zm2.5 0c0 .94-.2 1.82-.54 2.64l1.51 1.51A8.8 8.8 0 0 0 21 12a9 9 0 0 0-7-8.77v2.06A7 7 0 0 1 19 12zM4.27 3 3 4.27 7.73 9H3v6h4l5 5v-6.73l4.25 4.25c-.67.52-1.42.93-2.25 1.18v2.06a9 9 0 0 0 3.69-1.81L19.73 21 21 19.73l-9-9L4.27 3zM12 4 9.91 6.09 12 8.18V4z";
  const $ = id => document.getElementById(id);
  const icon = d => `<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="${d}"/></svg>`;
  const mmss = s => { s = Math.max(0, Math.floor(s || 0)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };

  const audio = $("audio");
  const tracks = data.tracks;
  let index = -1;
  const lyrics = window.modulo?.lyrics ? window.modulo.lyrics(() => audio.currentTime * 1000, seekTo) : { show() {} };

  /// Plays the song whose lyrics show (the first, before any has played)
  /// from `ms` in, as a line of them pressed asks.
  function seekTo(ms) {
    if (index < 0) playAt(0);
    const at = ms / 1000;
    if (audio.readyState >= 1) audio.currentTime = at;
    else audio.addEventListener("loadedmetadata", () => { audio.currentTime = at; }, { once: true });
    if (audio.paused) audio.play().catch(() => {});
    update();
  }

  function playAt(i) {
    if (i < 0 || i >= tracks.length) return;
    if (index !== i) { index = i; audio.src = tracks[i].src; }
    audio.play();
    session(tracks[i]);
    update();
  }
  function toggle() { if (index < 0) playAt(0); else if (audio.paused) audio.play(); else audio.pause(); }
  function prev() { if (audio.currentTime > 3 || index <= 0) audio.currentTime = 0; else playAt(index - 1); }
  function next() { if (index < tracks.length - 1) playAt(index + 1); }
  audio.addEventListener("ended", () => { if (index < tracks.length - 1) playAt(index + 1); else update(); });
  ["play", "pause", "timeupdate", "durationchange"].forEach(e => audio.addEventListener(e, update));

  function session(t) {
    if (!("mediaSession" in navigator)) return;
    navigator.mediaSession.metadata = new MediaMetadata({ title: t.title, artist: t.artist, album: t.album, artwork: [{ src: t.cover, sizes: "1200x1200", type: "image/jpeg" }] });
    navigator.mediaSession.setActionHandler("play", () => audio.play());
    navigator.mediaSession.setActionHandler("pause", () => audio.pause());
    navigator.mediaSession.setActionHandler("previoustrack", prev);
    navigator.mediaSession.setActionHandler("nexttrack", next);
    navigator.mediaSession.setActionHandler("seekto", d => { audio.currentTime = d.seekTime; });
  }

  // Seek bars: the bar's or the embed's.
  const seeks = [...document.querySelectorAll(".seek input")];
  let dragging = false;
  seeks.forEach(input => {
    input.addEventListener("input", () => { dragging = true; input.style.setProperty("--p", input.value / 10 + "%"); });
    input.addEventListener("change", () => { if (audio.duration) audio.currentTime = input.value / 1000 * audio.duration; dragging = false; });
  });

  const rows = [...document.querySelectorAll(".row")];
  rows.forEach(r => r.addEventListener("click", e => {
    if (e.target.closest(".dl")) return;
    const i = +r.dataset.i; if (i === index) toggle(); else playAt(i);
  }));
  const buttons = [$("play-big"), $("toggle"), $("embed-play")].filter(Boolean);
  buttons.forEach(b => b.addEventListener("click", toggle));
  $("prev")?.addEventListener("click", prev);
  $("next")?.addEventListener("click", next);
  $("vol")?.addEventListener("input", e => { audio.volume = e.target.value / 100; audio.muted = false; e.target.style.setProperty("--p", e.target.value + "%"); $("mute-path").setAttribute("d", VOL_ON); });
  if ($("vol")) { $("vol").style.setProperty("--p", "80%"); audio.volume = .8; }
  $("mute")?.addEventListener("click", () => { audio.muted = !audio.muted; $("mute-path").setAttribute("d", audio.muted ? VOL_OFF : VOL_ON); });
  document.addEventListener("keydown", e => {
    if (e.code === "Space" && !/^(INPUT|BUTTON|A)$/.test(e.target.tagName)) { e.preventDefault(); toggle(); }
  });

  function update() {
    const t = tracks[index] || tracks[0];
    lyrics.show(t.lyrics, t.lyrics);
    const playing = index >= 0 && !audio.paused;
    // Only the icon's shape changes, and only when playing starts or stops:
    // rebuilding the icon on every time update (several a second) swapped
    // the element under the pointer between press and release, and the
    // click that would have paused was lost.
    const label = playing ? "Pause" : "Play";
    buttons.forEach(b => {
      if (b.getAttribute("aria-label") === label && b.querySelector("path")) return;
      const path = b.querySelector("path");
      if (path) path.setAttribute("d", playing ? PAUSE : PLAY); else b.innerHTML = icon(playing ? PAUSE : PLAY);
      b.setAttribute("aria-label", label);
    });
    if ($("bar-title")) {
      $("bar-cover").src = t.thumb;
      $("bar-title").textContent = t.title;
      $("bar-artist").textContent = t.artist;
      $("prev").disabled = index <= 0 && audio.currentTime <= 3;
      $("next").disabled = index >= tracks.length - 1 || (index < 0 && tracks.length < 2);
    }
    if ($("embed-title") && index >= 0 && tracks.length > 1) $("embed-title").textContent = t.title;
    document.querySelectorAll(".time.now").forEach(e => { e.textContent = mmss(audio.currentTime); });
    document.querySelectorAll(".time.all").forEach(e => { e.textContent = mmss(audio.duration || t.seconds); });
    if (!dragging) {
      const p = audio.duration ? audio.currentTime / audio.duration * 1000 : 0;
      seeks.forEach(s => { s.value = p; s.style.setProperty("--p", p / 10 + "%"); });
    }
    rows.forEach(r => {
      const on = +r.dataset.i === index, n = r.querySelector(".n");
      r.classList.toggle("current", on);
      r.classList.toggle("paused", on && audio.paused);
      if (on && !n.querySelector(".bars")) n.innerHTML = '<span class="bars"><i></i><i></i><i></i></span>';
      if (!on && n.querySelector(".bars")) n.textContent = +r.dataset.i + 1;
    });
  }
  // ?play=3, from a song's button on a card: that song is ready to play,
  // which the browser leaves to a press of play.
  const asked = Number(new URLSearchParams(location.search).get("play"));
  if (Number.isInteger(asked) && asked >= 1 && asked <= tracks.length) {
    index = asked - 1;
    audio.src = tracks[index].src;
    rows[index]?.scrollIntoView({ block: "center" });
  }
  update();
})();
