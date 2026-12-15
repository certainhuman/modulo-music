"use strict";
// A listen party's page: what the host plays, kept up to date over a live
// connection, and once Join is pressed, played here in step with the host.
(() => {
  const data = JSON.parse(document.getElementById("party-data").textContent);
  const LISTEN = "M12 3a9 9 0 0 0-9 9v7a2 2 0 0 0 2 2h3v-8H5v-1a7 7 0 0 1 14 0v1h-3v8h3a2 2 0 0 0 2-2v-7a9 9 0 0 0-9-9z";
  const STOP = "M6 6h12v12H6z";
  const VOL_ON = "M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 8v8a4.47 4.47 0 0 0 2.5-4zM14 3.23v2.06a7 7 0 0 1 0 13.42v2.06A9 9 0 0 0 14 3.23z";
  const VOL_OFF = "M16.5 12A4.5 4.5 0 0 0 14 8v2.18l2.45 2.45c.03-.2.05-.41.05-.63zm2.5 0c0 .94-.2 1.82-.54 2.64l1.51 1.51A8.8 8.8 0 0 0 21 12a9 9 0 0 0-7-8.77v2.06A7 7 0 0 1 19 12zM4.27 3 3 4.27 7.73 9H3v6h4l5 5v-6.73l4.25 4.25c-.67.52-1.42.93-2.25 1.18v2.06a9 9 0 0 0 3.69-1.81L19.73 21 21 19.73l-9-9L4.27 3zM12 4 9.91 6.09 12 8.18V4z";
  // Where this browser keeps how loud, for this party and the next.
  const VOLUME_KEY = "modulo.volume";
  // Further from the host than this, and what is shown is the host's
  // place rather than what is heard here, which is moved to the host's.
  const DRIFT_MS = 1500;
  // Kept in step with the host (see step()): further out than this, the
  // song is moved to where the host will be; nearer, played a little
  // faster or slower, at most by FURTHEST, to make up for it over
  // MAKE_UP_MS. Where the host's word on where it was is only rough, as
  // from an older app, it is only moved, when further out than ROUGHLY_MS.
  const SEEK_BEYOND_MS = 100;
  const ROUGHLY_MS = 250;
  const CLOSE_ENOUGH_MS = 0.5;
  const MAKE_UP_MS = 1500;
  const FURTHEST = 0.01;
  const STEP_MS = 250;
  // Moved no more than this often: what moving doesn't put right, playing
  // faster or slower does.
  const SEEKS_AT_MOST = 3;
  const SEEKS_WITHIN_MS = 10000;
  // How long after the song moves until where it is heard is believed:
  // then only once it is seen to move, as it holds still until the sound
  // is out of the speakers.
  const SETTLES_MS = 150;
  // How long a change of song waits for its cover before it shows a
  // smaller one meanwhile.
  const COVER_WAIT_MS = 1500;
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
  let listening = false; // whether Join was pressed, and not paused since
  let playingId = null;  // the song loaded here
  let over = false;      // the party or its link has ended
  let socket = null;
  let ours = 0;          // until when a pause is this page's own doing
  let shownId = $("party-cover").dataset.id || null; // the song shown
  let changing = 0;      // the latest change of song, so an older stops
  let ahead = null;      // the next song, whose cover is loaded ahead
  const still = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  // Lyrics follow what is heard here, or the host where nothing is.
  const lyrics = window.modulo.lyrics(() => position());

  /// Pauses here, as this page means to; any other pause is the listener's.
  function hush() {
    ours = Date.now() + 1000;
    audio.pause();
    unsteer();
  }

  const current = () => frame && frame.tracks && frame.tracks[0];

  /// This page's time, in milliseconds, to a fraction of one.
  const pageNow = () => performance.timeOrigin + performance.now();

  // How far the server's clock is ahead of this page's, from clock frames
  // that went there and back, as NTP does: halfway through the round trip,
  // the server's time was what it said. A trip held up on the way is
  // lopsided, so only the quickest count; of those, the latest. Until one
  // comes back, roughly, from what the server last said in passing.
  const trips = [];
  let roughly = 0;
  function serverAhead() {
    if (!trips.length) return roughly;
    const quickest = Math.min(...trips.map(trip => trip.took));
    const allowed = quickest + Math.max(1, quickest / 4);
    for (let i = trips.length - 1; ; i--) if (trips[i].took <= allowed) return trips[i].ahead;
  }

  /// Asks the server the time, `times` times one after another.
  let asking = 0;
  function askTime(times) {
    asking = times;
    if (socket && socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type: "clock", t: pageNow() }));
    }
  }

  function told(answer) {
    const heard = pageNow();
    const took = heard - answer.t;
    if (typeof answer.t !== "number" || !(took >= 0) || answer.now_us == null) return;
    trips.push({ took, ahead: answer.now_us / 1000 - (answer.t + took / 2) });
    if (trips.length > 16) trips.shift();
    if (--asking > 0) askTime(asking);
  }

  /// Whether the host's word on where it was says to the microsecond when
  /// it was there, by a clock this page knows to the millisecond or so.
  const exact = () => Boolean(frame && frame.position_at_us != null && trips.length);

  /// Where the host is in the song playing, in milliseconds, at this
  /// page's time `at`.
  function hostAt(at) {
    if (!frame) return 0;
    let where = frame.position_ms || 0;
    if (frame.playing) {
      if (frame.position_at_us != null) where += at + serverAhead() - frame.position_at_us / 1000;
      else if (frame.position_at != null) where += at + serverAhead() - frame.position_at;
      else where += (frame.updated_ms_ago || 0) + (at - heardAt);
    }
    const song = current();
    return song && song.duration_ms ? Math.min(where, song.duration_ms) : where;
  }

  /// Where the host is now.
  const hostPosition = () => hostAt(pageNow());

  /// Where in the song the sound heard here is, in milliseconds: the
  /// audio's own time, which allows for how long the sound takes to come
  /// out of the speakers, as browsers say it. Not while it waits, seeks or
  /// is not this song.
  function heardHere() {
    const song = current();
    const playable = listening && song && playingId === song.id && !audio.paused
      && !audio.seeking && audio.readyState >= 3;
    return playable ? audio.currentTime * 1000 : null;
  }

  /// Where the song is as heard here: the audio's own time once it plays
  /// where the host is, else the host's. Listening starts at 0:00 until
  /// the audio has moved to the host, which is not to be shown.
  function position() {
    const host = hostPosition();
    const heard = heardHere();
    return heard != null && Math.abs(heard - host) < DRIFT_MS ? heard : host;
  }

  // Keeping in step: the rate played at, how far out it was heard to be
  // lately, when it last moved, how long moving was found to take (what it
  // aims ahead by: a seek as it plays, and a start, of a song loaded or from
  // paused), kept while the page is open, and which was last made.
  let rate = 1;
  let offs = [];
  const sought = [];
  const takes = { seek: 100, start: 100 };
  let aimed = null;
  let aimedBy = null;    // the host's exact word it was aimed by, if any
  let quietUntil = 0;
  let lastHeard = null;

  function setRate(to) {
    if (Math.abs(to - rate) < 0.00002 && (to !== 1 || rate === 1)) return;
    rate = to;
    // Kept, the pitch is kept by stretching the sound, which skips or
    // repeats a little of it now and then; a small change of pitch is
    // heard as none.
    audio.preservesPitch = false;
    audio.playbackRate = to;
  }

  /// Plays at its own pace, forgetting how far out it was.
  function unsteer() {
    offs = [];
    aimed = null;
    lastHeard = null;
    setRate(1);
  }

  /// Moves the song to where the host will be once it has moved, as it
  /// plays (`seek`) or about to start (`start`).
  function moveToHost(kind) {
    setRate(1);
    const now = performance.now();
    if (kind === "seek") sought.push(now);
    offs = [];
    aimed = kind;
    aimedBy = exact() ? frame.position_at_us : null;
    lastHeard = null;
    quietUntil = now + SETTLES_MS;
    audio.currentTime = Math.max(0, hostAt(pageNow() + takes[kind])) / 1000;
  }

  /// Hears where the song is here against the host, and makes up for it.
  function step() {
    if (!frame || !frame.playing || over) return;
    const now = performance.now();
    if (now < quietUntil) return;
    const heard = heardHere();
    const before = lastHeard;
    lastHeard = heard == null ? null : { heard, now };
    // Only once it is seen to move at about the pace it plays at.
    if (heard == null || !before || now - before.now > 1000
      || heard - before.heard < (now - before.now) * rate / 2) return;
    const off = heard - hostPosition();
    if (aimed) {
      // Aimed too far ahead, moving was quicker than thought: only as told
      // exactly where the host was, and still, as the host's first word
      // after a change is only rough.
      if (aimedBy != null && aimedBy === frame.position_at_us && Math.abs(off) < 1000) {
        takes[aimed] = Math.min(2000, Math.max(0, takes[aimed] - 0.6 * off));
      }
      aimed = null;
    }
    offs.push(off);
    if (offs.length > 3) offs.shift();
    const middle = [...offs].sort((a, b) => a - b)[offs.length >> 1];
    while (sought.length && now - sought[0] > SEEKS_WITHIN_MS) sought.shift();
    if (Math.abs(middle) > (exact() ? SEEK_BEYOND_MS : ROUGHLY_MS) && sought.length < SEEKS_AT_MOST) {
      moveToHost("seek");
    } else if (!exact() || Math.abs(off) < CLOSE_ENOUGH_MS) {
      setRate(1);
    } else {
      // Slower ahead, faster behind.
      setRate(1 - Math.min(FURTHEST, Math.max(-FURTHEST, off / MAKE_UP_MS)));
    }
  }

  const coverOf = (id, small) =>
    data.cover + "?" + (small ? "size=small&" : "") + "id=" + encodeURIComponent(id);

  /// Whether the picture at `src` loads within `ms`.
  function loads(src, ms) {
    return new Promise(resolve => {
      const img = new Image();
      const timer = setTimeout(() => resolve(false), ms);
      img.onload = () => { clearTimeout(timer); resolve(true); };
      img.onerror = () => { clearTimeout(timer); resolve(false); };
      img.src = src;
    });
  }

  const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

  /// Moves `parts` by `frames`, unless motion is better left out or the
  /// page is not shown (where it would not move, and nothing waits on it).
  function move(parts, frames, ms, easing) {
    if (still || document.hidden) return [];
    return parts.map(part => part.animate(frames, { duration: ms, easing, fill: "forwards" }));
  }

  /// Shows `song` in place of the one shown: the cover, its name and who,
  /// fading out and the new ones in, once its cover has loaded (or a
  /// smaller one meanwhile, should it take long), and the backdrop too.
  async function change(song) {
    const mine = ++changing;
    shownId = song.id;
    const cover = $("party-cover");
    const parts = [cover, $("party-title"), document.querySelector(".party .byline")];
    const src = coverOf(song.id);
    const ready = loads(src, COVER_WAIT_MS);
    parts.forEach(part => part.getAnimations().forEach(a => a.cancel()));
    const out = move(parts, [{ opacity: 1, transform: "none" }, { opacity: 0, transform: "scale(.97)" }], 180, "ease-in");
    // Timed rather than waited on: a page in the background moves nothing.
    const [loaded] = await Promise.all([ready, out.length ? pause(180) : null]);
    if (mine !== changing) return;
    cover.dataset.id = song.id;
    cover.onerror = () => { cover.hidden = true; };
    cover.onload = () => { cover.hidden = false; $("party-placeholder")?.remove(); };
    cover.src = loaded ? src : coverOf(song.id, true);
    if (!loaded) loads(src, 30000).then(ok => { if (ok && shownId === song.id) cover.src = src; });
    $("party-title").textContent = song.title;
    $("party-artist").textContent = song.artist;
    $("party-album").textContent = song.album;
    document.querySelector(".time.all").textContent = mmss(song.duration_ms);
    const backdrop = document.querySelector(".solo .backdrop");
    if (backdrop) backdrop.style.backgroundImage = `url("${coverOf(song.id, true)}")`;
    parts.forEach(part => part.getAnimations().forEach(a => a.cancel()));
    move(parts, [{ opacity: 0, transform: "scale(.97)" }, { opacity: 1, transform: "none" }], 260, "ease-out");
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
    // "Stop", short, so Lyrics and the volume still fit beside it.
    join.querySelector(".label").textContent = on ? "Stop" : "Listen";
    join.setAttribute("aria-label", on ? "Stop listening" : "Listen");
  }

  function say(text) {
    status.textContent = text;
  }

  function render() {
    const song = current();
    if (song && song.id !== shownId) change(song);
    else if (!song) {
      shownId = null;
      changing += 1;
      $("party-title").textContent = "Nothing playing yet";
      $("party-artist").textContent = "";
      $("party-album").textContent = "";
      document.querySelector(".time.all").textContent = "";
    }
    // The next song's cover, loaded ahead, so it shows as soon as it plays.
    const coming = frame && frame.tracks && frame.tracks[1];
    if (coming && coming.id !== ahead) {
      ahead = coming.id;
      loads(coverOf(coming.id), 30000);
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
    // Listening needs no saying: the button says Stop.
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
      // A new song plays at its own pace until it is heard where it is.
      unsteer();
      rate = audio.defaultPlaybackRate = 1;
      audio.src = data.audio + "?id=" + encodeURIComponent(song.id) + "&g=" + encodeURIComponent(key);
      audio.addEventListener("loadedmetadata", () => moveToHost("start"), { once: true });
      audio.play().catch(() => {});
      return;
    }
    if (audio.paused) {
      // Started where the host will be as its sound comes out.
      if (audio.readyState >= 1) moveToHost("start");
      audio.play().catch(() => {});
    } else if (audio.readyState >= 1 && !audio.seeking
      && Math.abs(audio.currentTime * 1000 - hostPosition()) > DRIFT_MS) {
      moveToHost("seek");
    }
  }

  /// The party ended, or has no room: the player gives way to saying so,
  /// as a link that ended does, with Try again where it may help.
  function end(title, words, again) {
    if (over) return;
    over = true;
    listening = false;
    hush();
    audio.removeAttribute("src");
    lyrics.show(null);
    if ("mediaSession" in navigator) navigator.mediaSession.metadata = null;
    if (socket) socket.close();
    const page = document.querySelector(".solo.party");
    const told = document.createElement("div");
    told.className = "party-over";
    told.setAttribute("role", "status");
    told.innerHTML = `<div class="wordmark">modulo</div><h1>${esc(title)}</h1><p>${esc(words)}</p>` +
      (again ? '<button class="pill again" type="button">Try again</button>' : "");
    told.querySelector(".again")?.addEventListener("click", () => location.reload());
    page.classList.add("over");
    page.append(told);
  }

  const ended = () => end("This party has ended.", "Ask the host for a new link to listen again.");

  function connect() {
    const scheme = location.protocol === "https:" ? "wss://" : "ws://";
    socket = new WebSocket(scheme + location.host + data.live);
    socket.onmessage = event => {
      const message = JSON.parse(event.data);
      if (message.type === "hello") {
        key = message.key;
        join.disabled = false;
        // What the clocks are apart by, a few times over to find a quick
        // trip; again every so often, as they drift.
        trips.length = 0;
        askTime(5);
      } else if (message.type === "clock") {
        told(message);
      } else if (message.type === "live") {
        frame = message;
        heardAt = pageNow();
        roughly = message.now - heardAt;
        render();
        follow();
      } else if (message.type === "ended") {
        ended();
      } else if (message.type === "full") {
        end("This party is full.", "Twenty are listening already. Try again in a while.", true);
      }
    };
    socket.onclose = event => {
      if (over) return;
      // Ended, said by how it closed, should the saying have been lost.
      if (event.code === 4000) return ended();
      // A connection lost is tried again; the key changes with it. A link
      // that ended while this page could not hear of it (the server
      // restarted, say) no longer opens its page: said at once, not tried
      // again for ever.
      key = null;
      join.disabled = true;
      say("Reconnecting…");
      fetch(location.pathname, { method: "HEAD", cache: "no-store" })
        .then(answer => { if (answer.status === 404) ended(); else setTimeout(connect, 2000); })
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

  /// How loud, where the browser lets a page say: not on an iPhone, whose
  /// own buttons are the only volume, so none is shown there.
  function volume() {
    const slider = $("vol");
    const mute = $("mute");
    if (!slider || !mute) return;
    audio.volume = 0.5;
    const settable = audio.volume === 0.5;
    audio.volume = 1;
    if (!settable) return;
    let kept = null;
    try { kept = JSON.parse(localStorage.getItem(VOLUME_KEY)); } catch { kept = null; }
    if (kept && Number.isFinite(kept.level)) audio.volume = Math.min(1, Math.max(0, kept.level));
    audio.muted = Boolean(kept && kept.muted);
    const draw = () => {
      const silent = audio.muted || audio.volume === 0;
      const level = silent ? 0 : Math.round(audio.volume * 100);
      slider.value = level;
      slider.style.setProperty("--p", level + "%");
      mute.querySelector("path").setAttribute("d", silent ? VOL_OFF : VOL_ON);
      mute.setAttribute("aria-label", silent ? "Unmute" : "Mute");
    };
    const keep = () => {
      try { localStorage.setItem(VOLUME_KEY, JSON.stringify({ level: audio.volume, muted: audio.muted })); } catch { /* not kept */ }
    };
    slider.addEventListener("input", () => {
      audio.volume = Number(slider.value) / 100;
      audio.muted = false;
      draw();
      keep();
    });
    // Muted, the slider shows nothing; unmuted, it is back where it was.
    mute.addEventListener("click", () => {
      if (audio.muted || audio.volume === 0) {
        audio.muted = false;
        if (audio.volume === 0) audio.volume = 0.5;
      } else {
        audio.muted = true;
      }
      draw();
      keep();
    });
    draw();
    $("volume").hidden = false;
  }

  join.addEventListener("click", () => listen(!listening));
  // Where it is heard is believed again once a move has settled.
  audio.addEventListener("seeked", () => { quietUntil = performance.now() + SETTLES_MS; });
  audio.addEventListener("playing", () => { quietUntil = performance.now() + SETTLES_MS; });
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
    const at = position();
    document.querySelector(".time.now").textContent = mmss(at);
    const fill = document.querySelector(".progress .fill");
    fill.style.width = song && song.duration_ms ? Math.min(100, at / song.duration_ms * 100) + "%" : "0";
  }, 250);
  setInterval(follow, 2000);
  setInterval(step, STEP_MS);
  setInterval(() => askTime(1), 5000);

  setButton(false);
  volume();
  thumbs();
  connect();
})();
