"use strict";
// A listen party's page: what the host plays, kept up to date over a live
// connection, and once Join is pressed, played here in step with the host.
(() => {
  const data = JSON.parse(document.getElementById("party-data").textContent);
  const LISTEN = "M12 3a9 9 0 0 0-9 9v7a2 2 0 0 0 2 2h3v-8H5v-1a7 7 0 0 1 14 0v1h-3v8h3a2 2 0 0 0 2-2v-7a9 9 0 0 0-9-9z";
  const STOP = "M6 6h12v12H6z";
  // Further from the host than this, and the song is moved to where the
  // host is.
  const DRIFT_MS = 1500;
  const ENDED = "This party has ended.";
  const $ = id => document.getElementById(id);
  const audio = $("audio");
  const join = $("join");
  const status = $("party-status");
  const mmss = ms => {
    const s = Math.max(0, Math.floor((ms || 0) / 1000));
    return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
  };
  const esc = text => String(text).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

  let key = null;        // what the audio is asked for with
  let frame = null;      // what the host plays, as last told
  let heardAt = 0;       // this page's clock when it was told
  let offset = 0;        // the server's clock less this page's
  let listening = false; // whether Join was pressed, and not paused since
  let playingId = null;  // the song loaded here
  let over = false;      // the party or its link has ended
  let socket = null;
  let ours = 0;          // until when a pause is this page's own doing
  // Lyrics follow what is heard here, or the host where nothing is.
  const lyrics = window.modulo.lyrics(() =>
    listening && !audio.paused ? audio.currentTime * 1000 : hostPosition());

  /// Pauses here, as this page means to; any other pause is the listener's.
  function hush() {
    ours = Date.now() + 1000;
    audio.pause();
  }

  const current = () => frame && frame.tracks && frame.tracks[0];

  /// Where the host is in the song playing, in milliseconds, now.
  function hostPosition() {
    if (!frame) return 0;
    let at = frame.position_ms || 0;
    if (frame.playing) {
      if (frame.position_at != null) at += Date.now() + offset - frame.position_at;
      else at += (frame.updated_ms_ago || 0) + (Date.now() - heardAt);
    }
    const song = current();
    return song && song.duration_ms ? Math.min(at, song.duration_ms) : at;
  }

  /// A song without a cover shows a plain square in its place.
  function thumbs() {
    for (const img of $("upnext").querySelectorAll("img.thumb")) {
      if (img.complete && img.naturalWidth === 0) img.removeAttribute("src");
      else img.onerror = () => img.removeAttribute("src");
    }
  }

  function setButton(on) {
    join.classList.toggle("on", on);
    join.querySelector("path").setAttribute("d", on ? STOP : LISTEN);
    join.querySelector(".label").textContent = on ? "Stop listening" : "Listen";
  }

  function say(text) {
    status.textContent = text;
  }

  function render() {
    const song = current();
    $("party-title").textContent = song ? song.title : "Nothing playing yet";
    $("party-artist").textContent = song ? song.artist : "";
    $("party-album").textContent = song ? song.album : "";
    document.querySelector(".time.all").textContent = song ? mmss(song.duration_ms) : "";
    const cover = $("party-cover");
    if (song && cover.dataset.id !== song.id) {
      cover.dataset.id = song.id;
      cover.hidden = false;
      cover.src = data.cover + "?id=" + encodeURIComponent(song.id);
      cover.onerror = () => { cover.hidden = true; };
      cover.onload = () => { cover.hidden = false; $("party-placeholder")?.remove(); };
    }
    // Asked for with the key, as the audio is; kept through a reconnection.
    if (!song) lyrics.show(null);
    else if (key) lyrics.show(song.id, data.lyrics + "?id=" + encodeURIComponent(song.id) + "&g=" + encodeURIComponent(key));
    const next = (frame && frame.tracks || []).slice(1);
    const list = $("upnext");
    // Drawn again only when what is next changes, so the covers stay.
    const ids = next.map(track => track.id).join(",");
    if (list.dataset.ids !== ids) {
      list.dataset.ids = ids;
      list.innerHTML = next.map(track =>
        `<li class="row"><img class="thumb" width="44" height="44" alt="" ` +
        `src="${esc(data.cover + "?size=small&id=" + encodeURIComponent(track.id))}">` +
        `<span class="name"><div class="t">${esc(track.title)}</div>` +
        (track.artist ? `<div class="a">${esc(track.artist)}</div>` : "") +
        `</span><span class="dur">${mmss(track.duration_ms)}</span></li>`).join("");
      thumbs();
    }
    list.closest(".upnext").hidden = next.length === 0;
    if (over) return;
    if (!frame.host_online) say("Waiting for the host");
    else if (!song) say("Nothing playing yet");
    else if (!listening) say(key ? "" : "Connecting…");
    // Listening needs no saying: the button says Stop listening.
    else say(frame.playing ? "" : "The host has paused");
    if ("mediaSession" in navigator && song) {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: song.title, artist: song.artist, album: song.album,
        artwork: [{ src: data.cover + "?id=" + encodeURIComponent(song.id), sizes: "1200x1200", type: "image/jpeg" }],
      });
    }
  }

  /// Plays here what the host plays, where the host is.
  function follow() {
    if (!listening || !frame || over) return;
    const song = current();
    if (!song || !frame.playing || !frame.host_online) {
      if (!audio.paused) hush();
      return;
    }
    if (playingId !== song.id) {
      playingId = song.id;
      ours = Date.now() + 1000;
      audio.src = data.audio + "?id=" + encodeURIComponent(song.id) + "&g=" + encodeURIComponent(key);
      audio.addEventListener("loadedmetadata", () => { audio.currentTime = hostPosition() / 1000; }, { once: true });
      audio.play().catch(() => {});
      return;
    }
    if (audio.readyState >= 1 && Math.abs(audio.currentTime * 1000 - hostPosition()) > DRIFT_MS) {
      audio.currentTime = hostPosition() / 1000;
    }
    if (audio.paused) audio.play().catch(() => {});
  }

  function end(text) {
    over = true;
    listening = false;
    hush();
    audio.removeAttribute("src");
    join.disabled = true;
    setButton(false);
    say(text);
    lyrics.show(null);
    $("upnext").closest(".upnext").hidden = true;
    if ("mediaSession" in navigator) navigator.mediaSession.metadata = null;
    if (socket) socket.close();
  }

  function connect() {
    const scheme = location.protocol === "https:" ? "wss://" : "ws://";
    socket = new WebSocket(scheme + location.host + data.live);
    socket.onmessage = event => {
      const message = JSON.parse(event.data);
      if (message.type === "hello") {
        key = message.key;
        join.disabled = false;
      } else if (message.type === "live") {
        frame = message;
        heardAt = Date.now();
        offset = message.now - heardAt;
        render();
        follow();
      } else if (message.type === "ended") {
        end(ENDED);
      } else if (message.type === "full") {
        end("This party is full. Try again later.");
      }
    };
    socket.onclose = event => {
      if (over) return;
      // Ended, said by how it closed, should the saying have been lost.
      if (event.code === 4000) return end(ENDED);
      // A connection lost is tried again; the key changes with it. A link
      // that ended while this page could not hear of it (the server
      // restarted, say) no longer opens its page: said at once, not tried
      // again for ever.
      key = null;
      join.disabled = true;
      say("Reconnecting…");
      fetch(location.pathname, { method: "HEAD", cache: "no-store" })
        .then(answer => { if (answer.status === 404) end(ENDED); else setTimeout(connect, 2000); })
        .catch(() => setTimeout(connect, 2000));
    };
  }

  /// Starts or stops listening along.
  function listen(on) {
    if (over || (on && !key)) return;
    listening = on;
    setButton(on);
    if (on) {
      // The press lets the browser play; a new key may have come since.
      playingId = null;
      follow();
    } else {
      hush();
    }
    render();
  }

  join.addEventListener("click", () => listen(!listening));
  audio.addEventListener("ended", () => { playingId = null; });
  // Paused from elsewhere (headphones, the lock screen, the browser's own
  // controls): no longer listening along, until played again.
  audio.addEventListener("pause", () => {
    if (!listening || audio.ended || Date.now() < ours) return;
    listening = false;
    setButton(false);
    render();
  });
  if ("mediaSession" in navigator) {
    navigator.mediaSession.setActionHandler("play", () => listen(true));
    navigator.mediaSession.setActionHandler("pause", () => listen(false));
  }

  // Where the host is, drawn as time passes, and drift put right.
  setInterval(() => {
    if (!frame || over) return;
    const song = current();
    const at = listening && !audio.paused ? audio.currentTime * 1000 : hostPosition();
    document.querySelector(".time.now").textContent = mmss(at);
    const fill = document.querySelector(".progress .fill");
    fill.style.width = song && song.duration_ms ? Math.min(100, at / song.duration_ms * 100) + "%" : "0";
  }, 250);
  setInterval(follow, 2000);

  setButton(false);
  thumbs();
  connect();
})();
