const base = {
  status: "READY", key: "Ebm", lock: "LOCKED", sure: 86, bpm: "128", cents: ".04", file: "Beat A",
  top3: [["Ebm", 86], ["Gb", 9], ["Bbm", 5]],
  root: 3, pitches: [1, 3, 5, 6, 8, 10, 11], scale: "E♭ minor", notes: "E♭ F G♭ A♭ B♭ C♭ D♭",
  tuning: "+12.0 ct  A4 = 443.1 Hz", source: "System Audio", format: "MP3", heard: [22, 5, 33, 100, 11, 44, 9, 78, 17, 33, 95, 11],
  camelot: "2A", chords: [["E♭m", "i"], ["Fdim", "ii°"], ["G♭", "III"], ["A♭m", "iv"], ["B♭m", "v"], ["C♭", "VI"], ["D♭", "VII"]],
  borrowed: [["E♭", "I"], ["F♭", "♭II"], null, ["A♭", "IV"], ["B♭", "V"]], match: "Fm", fit: "Pitch the beat +2 to fit Fm", shift: 2,
  tips: {"showInFinder": ["SHOW IN FINDER", "Reveal the file in Finder."], "report": ["REPORT", "Email a report with log attached."], "openAudio": ["OPEN AUDIO", "Open audio file/s from Finder."], "advanced": ["ADVANCED", "Select to get the full Beat Key experience."], "autoTune": ["SEND TO AUTO-TUNE", "Set key in Auto-Tune"], "bars": ["BAR", "Bars per chord when dragged out as MIDI."], "borrowed": ["BORROWED", "Borrowed chords (modal interchange): parallel major/minor."], "bpm": ["BPM", "Click: normal, double or half time."], "chords": ["CHORDS", "Click to play and copy MIDI. Drag to drop a clip."], "download": ["DOWNLOAD", "Download audio from a pasted or copied link."], "exportMidi": ["EXPORT MIDI", "Export a MIDI file with tempo and key."], "findKey": ["ANALYZE", "Get BPM and key of the file. ← → page files."], "help": ["HELP", "Help on. Hover for tips. Click to turn off."], "keyDial": ["KEY", "The song's key. Ring and % show how sure Beat Key is."], "keyWheel": ["KEY WHEEL", "Circle of fifths. Click a key to pin it, song or no song."], "keyboard": ["KEYBOARD", "Play A W S E D F T G Y H U J K. Z X: octave."], "linkField": ["LINK", "Paste a link."], "listen": ["LISTEN", "Live BPM and key."], "manual": ["MANUAL", "Click to pin any of the 24 keys."], "matchShift": ["−6 … +6", "Semitones to pitch. The lit one fits."], "matchTo": ["MATCH TO", "Pick your project's key. See the pitch to fit."], "mini": ["MINI", "Small always-on-top chord pad. Plays over MIDI."], "openWindow": ["OPEN BEAT KEY", "Open the full window: links, MIDI export, chords."], "quality": ["TRIAD · 7TH · 9TH", "Chord size: 3 notes, add 7th, add 7th and 9th."], "recent": ["RECENT", "Past readings. Pick one to bring it back."], "scale": ["SCALE", "The key's seven notes."], "sendDAW": ["SEND TO DAW", "Send BPM and key to the open DAW."], "settings": ["SETTINGS", "Open Beat Key Settings."], "source": ["SOURCE", "System Audio, External Input, or App Input."], "status": ["STATUS", "READY, WORKING, FAILED or LIVE."], "tempoFactor": ["×0.5 · ×1 · ×2", "Halve or double the BPM."], "topKeys": ["TOP KEYS", "Three likeliest keys. Click to pin, again to unpin."], "tuning": ["TUNING", "Cents off standard pitch. Green = in tune."], "voicing": ["INVERSION", "Root position, 1st inversion, 2nd inversion. OPEN = spread."], "notesHeard": ["NOTES HEARD", "Note strength. Dotted = in the scale."], "color": ["COLOR", "Pick the display colour. Reset to Amber."], "downloadFormat": ["FORMAT", "File type DOWNLOAD saves: MP3, WAV, M4A or AIFF."], "hold": ["HOLD", "Keep this key and BPM. Click again to let go."], "reset": ["NEW SONG", "Clear listen history."]},
};
const places = {
  bar: { name: "MENU BAR" },
  app: { name: "APP", top: "<i></i><i></i><i></i>" },
  plugin: { name: "PLUG-IN", status: "LIVE · TRACK INPUT", live: true, file: "Track input", source: "Track input", top: "Audio 1 — Beat Key" },
  suite: { name: "AUDIOSUITE", file: "AudioSuite selection", source: "AudioSuite selection", top: "Audio Suite: Beat Key", end: "<b>ANALYZE</b><b>RENDER</b>" },
};
const show = (id) => {
  const p = places[id];
  Panel.show({ ...base, ...p, surface: id });
  $(".hostbar.top").innerHTML = p.top ?? "";
  $(".hostbar.end").innerHTML = p.end ?? "";
  $(".panel").classList.toggle("open", id === "app");
  document.querySelectorAll(".places button").forEach((b) => b.classList.toggle("on", b.dataset.place === id));
  location.hash = id;
  fit();
};
const fit = () => { const p = $(".stage"); p.style.zoom = 1; p.style.zoom = Math.min(1.5, (innerHeight - 76) / p.offsetHeight, (innerWidth - 24) / p.offsetWidth); };
document.body.insertAdjacentHTML("afterbegin", `<div class="places">${each(Object.entries(places), ([id, p]) => `<button data-place="${id}">${p.name}</button>`)}</div><style>
body { padding-top: 52px; place-items: center; } .places { position: fixed; top: 12px; left: 50%; translate: -50% 0; display: flex; gap: 6px; z-index: 5; } .places button { height: 28px; padding: 0 14px; border-radius: 14px; background: #33373d; font-size: 12px; font-weight: 600; } .places .on { background: #fff; color: #111; }</style>`);
$(".places").addEventListener("click", (e) => e.target.dataset.place && show(e.target.dataset.place));
addEventListener("resize", fit);
show(places[location.hash.slice(1)] ? location.hash.slice(1) : "bar");

document.body.insertAdjacentHTML("beforeend", `<div class="colors" hidden><header><i></i>Colors</header><div class="ball"><b></b></div><input type="range" min="0" max="100" value="100"><button>Reset to Amber</button></div><style>
.colors { position: fixed; z-index: 8; width: 230px; padding: 0 15px 14px; border-radius: 10px; background: #2b2b2d; box-shadow: 0 12px 40px #000a, 0 0 0 1px #000, inset 0 0 0 1px #ffffff20; display: grid; justify-items: center; gap: 13px; }
.colors header { position: static; width: 100%; height: 30px; margin: 0; display: flex; align-items: center; justify-content: center; font-size: 12px; font-weight: 600; cursor: move; } .colors header i { position: absolute; left: 11px; width: 12px; height: 12px; border-radius: 6px; background: #ff5f57; cursor: default; }
.ball { position: relative; width: 190px; height: 190px; border-radius: 50%; background: radial-gradient(closest-side, #fff, transparent), conic-gradient(from 90deg, #f00, #f0f, #00f, #0ff, #0f0, #ff0, #f00); touch-action: none; }
.ball b { position: absolute; width: 14px; height: 14px; margin: -7px; border-radius: 50%; border: 2px solid #fff; box-shadow: 0 0 0 1px #0008; pointer-events: none; }
.colors input { width: 100%; height: 14px; border-radius: 7px; appearance: none; background: linear-gradient(90deg, #000, var(--pure)); } .colors input::-webkit-slider-thumb { appearance: none; width: 18px; height: 18px; border-radius: 50%; background: #fff; box-shadow: 0 1px 4px #000a; }
.colors button { height: 26px; padding: 0 14px; border-radius: 6px; background: #4a4a4d; font-size: 12px; }</style>`);
const colors = $(".colors"), ball = $(".ball"), light = $(".colors input"), amber = { hue: 39, sat: 0.875, val: 1 };
let picked = { ...amber };
const rgb = ({ hue, sat, val }) => { const f = (n) => { const k = (n + hue / 60) % 6; return Math.round(255 * (val - val * sat * Math.max(0, Math.min(k, 4 - k, 1)))); }; return `rgb(${f(5)} ${f(3)} ${f(1)})`; };
const paint = (change) => {
  Object.assign(picked, change);
  const a = (picked.hue * Math.PI) / 180;
  ball.firstChild.style.cssText = `left:${95 + 95 * picked.sat * Math.cos(a)}px;top:${95 - 95 * picked.sat * Math.sin(a)}px;background:${rgb(picked)}`;
  ball.style.filter = `brightness(${0.35 + 0.65 * picked.val})`;
  light.value = picked.val * 100;
  light.style.setProperty("--pure", rgb({ ...picked, val: 1 }));
  document.documentElement.style.setProperty("--amber", rgb(picked));
};
const aim = (e) => {
  const r = ball.getBoundingClientRect(), x = (e.clientX - r.left) / r.width * 2 - 1, y = 1 - (e.clientY - r.top) / r.height * 2;
  paint({ hue: ((Math.atan2(y, x) * 180) / Math.PI + 360) % 360, sat: Math.min(1, Math.hypot(x, y)) });
};
ball.addEventListener("pointerdown", (e) => { ball.setPointerCapture(e.pointerId); aim(e); });
ball.addEventListener("pointermove", (e) => e.buttons && aim(e));
light.addEventListener("input", () => paint({ val: light.value / 100 }));
$(".colors button").addEventListener("click", () => paint(amber));
$(".colors header i").addEventListener("click", () => { colors.hidden = true; });
$(".colors header").addEventListener("pointermove", (e) => { if (e.buttons) { e.currentTarget.setPointerCapture(e.pointerId); colors.style.left = `${colors.offsetLeft + e.movementX}px`; colors.style.top = `${colors.offsetTop + e.movementY}px`; } });
$("[data-act=color]").addEventListener("click", () => {
  colors.hidden = !colors.hidden;
  const p = $(".panel").getBoundingClientRect();
  colors.style.left = `${Math.min(p.right + 16, innerWidth - 240)}px`;
  colors.style.top = `${Math.max(60, innerHeight - 370)}px`;
  paint({});
});
