/*
 * LittleBloodBoy — Model 74 Analog Studio Web App
 * Connects Blood's 75 KB SIMD128 WASM AudioWorklet to 60 fps Retina canvases
 * (incandescent cream VUs, curved P3 Amber CRT, fluted bakelite knobs, chrome bat toggle, chicken-head rotary).
 */

const PRESETS = [
  { name: "01 · CLEAN",    vals: [0.50, 0.50, 0.0, 0.0, 0.00, 1.00, 0.0] },
  { name: "02 · CHIPMUNK", vals: [1.00, 0.75, 0.0, 0.0, 0.15, 1.00, 0.0] },
  { name: "03 · MONSTER",  vals: [0.00, 0.20, 0.0, 0.0, 0.45, 1.00, 0.0] },
  { name: "04 · QUANTIZE", vals: [0.7916, 0.375, 0.0, 0.5, 0.45, 0.85, 0.0] }, // +7 st, -3 st, Quantize, 45% Drive, 85% Mix
  { name: "05 · ROBOT",    vals: [0.50, 0.42, 0.0, 1.0, 0.55, 1.00, 0.0] },
];

const DEFAULTS = [0.5, 0.5, 0.0, 0.0, 0.0, 1.0, 0.0];
const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
const KEY_TO_MIDI = {
  a: 60, w: 61, s: 62, e: 63, d: 64, f: 65, t: 66, g: 67, y: 68, h: 69, u: 70, j: 71, k: 72,
};

let presetIdx = 3;
const params = new Float32Array(PRESETS[presetIdx].vals);
let crtMode = 0; // 0=FORMANT, 1=PITCH, 2=SCOPE

// Audio graph state
let audioCtx = null;
let workletNode = null;
let sourceMode = "paused"; // "paused" | "synth" | "mic" | "file"
let micStream = null;
let micSource = null;
let fileSource = null;
let fileBuffer = null;

// Live telemetry state
let hasLiveAudio = false;
let tele = null;
let vuInSmooth = 0;
let vuOutSmooth = 0;
const PITCH_HIST = 64;
const pitchHistIn = new Float32Array(PITCH_HIST).fill(57);
const pitchHistOut = new Float32Array(PITCH_HIST).fill(64);
let pitchHistHead = 0;

// DOM refs
const btnSynth = document.getElementById("btnSynth");
const btnMic = document.getElementById("btnMic");
const btnFile = document.getElementById("btnFile");
const fileInput = document.getElementById("fileInput");
const statusBadge = document.getElementById("statusBadge");
const progBtn = document.getElementById("progBtn");
const progName = document.getElementById("progName");
const pilotBtn = document.getElementById("pilotBtn");
const pilotLbl = document.getElementById("pilotLbl");
const jewelCore = document.getElementById("jewelCore");
const crtReadout = document.getElementById("crtReadout");
const crtFoot = document.getElementById("crtFoot");
const unitWrap = document.getElementById("unitWrap");

const vuInCanvas = document.getElementById("vuIn");
const vuOutCanvas = document.getElementById("vuOut");
const crtCanvas = document.getElementById("crtCanvas");
const knobPitchC = document.getElementById("knobPitch");
const knobFormantC = document.getElementById("knobFormant");
const knobDriveC = document.getElementById("knobDrive");
const knobMixC = document.getElementById("knobMix");
const linkCanvas = document.getElementById("canvasLink");
const modeCanvas = document.getElementById("canvasMode");

const lblPitch = document.getElementById("lblPitch");
const lblFormant = document.getElementById("lblFormant");
const lblLink = document.getElementById("lblLink");
const lblDrive = document.getElementById("lblDrive");
const lblMix = document.getElementById("lblMix");

function hzToNote(hz) {
  if (!Number.isFinite(hz) || hz < 30 || hz > 4000) return "--";
  const midi = Math.max(0, Math.min(127, Math.round(69 + 12 * Math.log2(hz / 440))));
  return `${NOTE_NAMES[midi % 12]}${Math.floor(midi / 12) - 1}`;
}

function rmsToVu(rms) {
  if (rms <= 1e-5) return 0;
  const db = 20 * Math.log10(rms) + 3.0;
  return Math.max(0, Math.min(1, (db + 20) / 23));
}

async function ensureAudioEngine() {
  // Create & resume synchronously inside the click gesture so Safari/iOS/Chrome never stay suspended
  if (!audioCtx) {
    audioCtx = new (window.AudioContext || window.webkitAudioContext)();
  }
  const resumePromise = audioCtx.state === "suspended" ? audioCtx.resume() : Promise.resolve();
  if (workletNode) {
    await resumePromise;
    return;
  }
  statusBadge.innerHTML = "LOADING <strong>little_blood_boy.wasm</strong>…";
  try {
    const resp = await fetch("./little_blood_boy.wasm");
    if (!resp.ok) throw new Error(`Failed to fetch WASM (${resp.status})`);
    const wasmBytes = await resp.arrayBuffer();

    await audioCtx.audioWorklet.addModule("./worklet.js");
    workletNode = new AudioWorkletNode(audioCtx, "little-blood-boy-processor", {
      numberOfInputs: 1,
      numberOfOutputs: 1,
      outputChannelCount: [2],
      processorOptions: { wasmBytes },
    });
    workletNode.connect(audioCtx.destination);
    await resumePromise;
    if (audioCtx.state === "suspended") await audioCtx.resume();
  } catch (err) {
    statusBadge.innerHTML = `AUDIO ERROR: <strong>${err.message || err}</strong>`;
    throw err;
  }

  workletNode.port.onmessage = (ev) => {
    const msg = ev.data;
    if (msg.type === "ready") {
      workletNode.port.postMessage({ type: "params", values: Array.from(params) });
      statusBadge.innerHTML = `BLOOD WASM LIVE · <strong>${Math.round(msg.sampleRate / 100) / 10} kHz</strong> · SIMD128`;
    } else if (msg.type === "tele") {
      tele = msg.data;
      if (tele[0] > 1e-4 || tele[1] > 1e-4) hasLiveAudio = true;
      if (tele[4] >= 0.5 && tele[2] > 40) {
        pitchHistIn[pitchHistHead] = 69 + 12 * Math.log2(tele[2] / 440);
        pitchHistOut[pitchHistHead] = 69 + 12 * Math.log2(Math.max(20, tele[3]) / 440);
        pitchHistHead = (pitchHistHead + 1) % PITCH_HIST;
      }
    } else if (msg.type === "error") {
      statusBadge.innerHTML = `WASM ERROR: <strong>${msg.message}</strong>`;
    }
  };
}

function stopExternalSources() {
  if (fileSource) {
    try { fileSource.stop(); fileSource.disconnect(); } catch (_) {}
    fileSource = null;
  }
  if (micSource) {
    try { micSource.disconnect(); } catch (_) {}
    micSource = null;
  }
  if (micStream) {
    micStream.getTracks().forEach((t) => t.stop());
    micStream = null;
  }
}

function updateDockButtons() {
  btnSynth.classList.toggle("active", sourceMode === "synth");
  btnSynth.textContent = sourceMode === "synth" ? "⏸ Pause Vocal Loop" : "▶ Play Vocal Loop";
  btnMic.classList.toggle("active", sourceMode === "mic");
  btnMic.textContent = sourceMode === "mic" ? "🎤 Mic Live (Stop)" : "🎤 Live Mic";
  btnFile.classList.toggle("active", sourceMode === "file");
}

btnSynth.addEventListener("click", async () => {
  await ensureAudioEngine();
  stopExternalSources();
  if (sourceMode === "synth") {
    sourceMode = "paused";
    workletNode.port.postMessage({ type: "source", mode: "paused" });
  } else {
    sourceMode = "synth";
    workletNode.port.postMessage({ type: "source", mode: "synth", reset: true });
  }
  updateDockButtons();
});

btnMic.addEventListener("click", async () => {
  await ensureAudioEngine();
  if (sourceMode === "mic") {
    stopExternalSources();
    sourceMode = "paused";
    workletNode.port.postMessage({ type: "source", mode: "paused" });
    updateDockButtons();
    return;
  }
  try {
    stopExternalSources();
    micStream = await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
    });
    micSource = audioCtx.createMediaStreamSource(micStream);
    micSource.connect(workletNode);
    sourceMode = "mic";
    workletNode.port.postMessage({ type: "source", mode: "external", reset: true });
    updateDockButtons();
  } catch (err) {
    statusBadge.innerHTML = `MIC DENIED: <strong>${err.message}</strong>`;
  }
});

async function loadAudioFile(file) {
  await ensureAudioEngine();
  stopExternalSources();
  const ab = await file.arrayBuffer();
  fileBuffer = await audioCtx.decodeAudioData(ab);
  fileSource = audioCtx.createBufferSource();
  fileSource.buffer = fileBuffer;
  fileSource.loop = true;
  fileSource.connect(workletNode);
  fileSource.start();
  sourceMode = "file";
  workletNode.port.postMessage({ type: "source", mode: "external", reset: true });
  statusBadge.innerHTML = `PLAYING <strong>${file.name}</strong> · BLOOD WASM`;
  updateDockButtons();
}

btnFile.addEventListener("click", () => fileInput.click());
fileInput.addEventListener("change", (e) => {
  if (e.target.files?.[0]) loadAudioFile(e.target.files[0]);
});
unitWrap.addEventListener("dragover", (e) => { e.preventDefault(); unitWrap.classList.add("dragover"); });
unitWrap.addEventListener("dragleave", () => unitWrap.classList.remove("dragover"));
unitWrap.addEventListener("drop", (e) => {
  e.preventDefault();
  unitWrap.classList.remove("dragover");
  if (e.dataTransfer.files?.[0]) loadAudioFile(e.dataTransfer.files[0]);
});

function setParam(id, val) {
  const v = Math.max(0, Math.min(1, val));
  params[id] = v;
  if (workletNode) workletNode.port.postMessage({ type: "param", id, value: v });
  if (id === 0 && params[2] >= 0.5) {
    params[1] = v;
    if (workletNode) workletNode.port.postMessage({ type: "param", id: 1, value: v });
  }
  syncStaticControls();
}

// Preset & Pilot controls
progBtn.addEventListener("click", () => {
  presetIdx = (presetIdx + 1) % PRESETS.length;
  for (let i = 0; i < 7; i++) params[i] = PRESETS[presetIdx].vals[i];
  if (workletNode) workletNode.port.postMessage({ type: "params", values: Array.from(params) });
  syncStaticControls();
});

pilotBtn.addEventListener("click", () => {
  setParam(6, params[6] >= 0.5 ? 0 : 1);
});

document.getElementById("linkToggle").addEventListener("click", () => {
  const next = params[2] >= 0.5 ? 0 : 1;
  setParam(2, next);
  if (next >= 0.5) setParam(1, params[0]);
});

document.getElementById("modeWrap").addEventListener("click", (e) => {
  const rect = modeCanvas.getBoundingClientRect();
  const x = e.clientX - rect.left;
  const y = e.clientY - rect.top;
  let nextMode;
  if (y < 44 && x < 44) nextMode = 0;
  else if (y < 36 && x >= 44 && x <= 84) nextMode = 1;
  else if (y < 44 && x > 84) nextMode = 2;
  else nextMode = (Math.round(params[3] * 2) + 1) % 3;
  setParam(3, nextMode / 2);
});

document.querySelectorAll(".crt-tab").forEach((btn) => {
  btn.addEventListener("click", () => {
    crtMode = Number(btn.dataset.crt);
    document.querySelectorAll(".crt-tab").forEach((b) => b.classList.toggle("active", b === btn));
    if (crtMode === 0) {
      crtFoot.innerHTML = "<span>100 Hz</span><span>F1 · 400 Hz</span><span>F2 · 1.2 kHz</span><span>10 kHz</span>";
    } else if (crtMode === 1) {
      crtFoot.innerHTML = "<span>YIN PITCH TRACKER · CHROMATIC RIBBON</span><span>42.7 ms</span>";
    } else {
      crtFoot.innerHTML = "<span>TRIG: ZERO-CROSS · DRY (DASH) / WET (AMBER)</span><span>2× TUBE</span>";
    }
  });
});

// Knob vertical drag + wheel + double-click reset
document.querySelectorAll(".knob-col").forEach((el) => {
  const pid = Number(el.dataset.param);
  let dragging = false, startY = 0, startVal = 0;

  el.addEventListener("pointerdown", (e) => {
    el.setPointerCapture(e.pointerId);
    dragging = true;
    startY = e.clientY;
    startVal = params[pid];
  });
  el.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    const fine = e.shiftKey;
    const dy = startY - e.clientY;
    let next = Math.max(0, Math.min(1, startVal + dy * (fine ? 0.0012 : 0.0052)));
    if (!fine && (pid === 0 || pid === 1)) {
      const st = Math.round(-12 + next * 24);
      next = (st + 12) / 24;
    }
    setParam(pid, next);
  });
  el.addEventListener("pointerup", () => { dragging = false; });
  el.addEventListener("dblclick", () => setParam(pid, DEFAULTS[pid]));
  el.addEventListener("wheel", (e) => {
    e.preventDefault();
    const step = (pid === 0 || pid === 1) && !e.shiftKey ? (1 / 24) : 0.02;
    setParam(pid, params[pid] + (e.deltaY < 0 ? step : -step));
  }, { passive: false });
});

// Computer keyboard MIDI for ROBOT vocoder mode!
const heldKeys = new Set();
window.addEventListener("keydown", (e) => {
  const k = e.key.toLowerCase();
  if (KEY_TO_MIDI[k] !== undefined && !heldKeys.has(k)) {
    heldKeys.add(k);
    if (workletNode) workletNode.port.postMessage({ type: "midi", note: KEY_TO_MIDI[k], velocity: 0.9, on: true });
  }
});
window.addEventListener("keyup", (e) => {
  const k = e.key.toLowerCase();
  if (KEY_TO_MIDI[k] !== undefined && heldKeys.has(k)) {
    heldKeys.delete(k);
    if (workletNode) workletNode.port.postMessage({ type: "midi", note: KEY_TO_MIDI[k], velocity: 0.0, on: false });
  }
});

// ---------------------------------------------------------------------------
// High-DPI Retina Canvas Renderers (Model 74 Analog Studio — Finalist C)
// ---------------------------------------------------------------------------

function drawCreamVu(canvas, level01, caption) {
  const ctx = canvas.getContext("2d");
  const W = 140, H = 135;
  ctx.save();
  ctx.scale(2, 2);
  ctx.clearRect(0, 0, W, H);

  const fx = 1, fy = 1, fw = 138, fh = 104;
  // Incandescent cream-parchment radial backlight
  const g = ctx.createRadialGradient(fx + fw * 0.5, fy + fh * 0.22, 6, fx + fw * 0.5, fy + fh * 0.22, 118);
  g.addColorStop(0, "#FFF2CC");
  g.addColorStop(0.54, "#EBC888");
  g.addColorStop(1, "#A8783C");

  ctx.beginPath();
  ctx.roundRect(fx, fy, fw, fh, 4);
  ctx.fillStyle = g;
  ctx.fill();
  ctx.lineWidth = 1.4;
  ctx.strokeStyle = "#2A1F14";
  ctx.stroke();

  // Top bezel shadow
  ctx.fillStyle = "rgba(74, 44, 10, 0.16)";
  ctx.fillRect(fx + 1, fy + 1, fw - 2, 12);

  const px = fx + fw * 0.5, py = fy + fh + 12, R = 84;
  const deg = (d) => (d * Math.PI) / 180;
  const startD = 228, zeroD = 291, endD = 312;

  ctx.lineCap = "round";
  ctx.beginPath();
  ctx.arc(px, py, R, deg(startD), deg(zeroD));
  ctx.strokeStyle = "#1E1710";
  ctx.lineWidth = 2.1;
  ctx.stroke();

  ctx.beginPath();
  ctx.arc(px, py, R, deg(zeroD), deg(endD));
  ctx.strokeStyle = "#B81D13";
  ctx.lineWidth = 3.1;
  ctx.stroke();

  const ticks = [228, 245, 262, 276, 291, 309];
  const labels = ["-20", "-10", "-5", "-2", "0", "+3"];
  ctx.font = '700 10px "Barlow Condensed", sans-serif';
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ticks.forEach((td, i) => {
    const a = deg(td), red = i >= 4;
    ctx.beginPath();
    ctx.moveTo(px + Math.cos(a) * (R - 7.5), py + Math.sin(a) * (R - 7.5));
    ctx.lineTo(px + Math.cos(a) * (R + 1), py + Math.sin(a) * (R + 1));
    ctx.strokeStyle = red ? "#B81D13" : "#1E1710";
    ctx.lineWidth = red ? 1.7 : 1.3;
    ctx.stroke();
    ctx.fillStyle = red ? "#B81D13" : "#1E1710";
    ctx.fillText(labels[i], px + Math.cos(a) * (R + 11.5), py + Math.sin(a) * (R + 11.5));
  });

  ctx.font = '800 15px "Fraunces", Georgia, serif';
  ctx.fillStyle = "#2A2016";
  ctx.fillText("VU", px, fy + 68);

  // Clip needle inside meter glass
  ctx.save();
  ctx.beginPath();
  ctx.roundRect(fx, fy, fw, fh, 4);
  ctx.clip();

  const nAng = deg(startD + Math.max(0, Math.min(1, level01)) * (endD - startD));
  const tx = px + Math.cos(nAng) * (R + 2), ty = py + Math.sin(nAng) * (R + 2);

  ctx.beginPath();
  ctx.moveTo(px + 2.5, py);
  ctx.lineTo(tx + 2.5, ty + 1);
  ctx.strokeStyle = "rgba(59, 37, 12, 0.30)";
  ctx.lineWidth = 2.6;
  ctx.stroke();

  ctx.beginPath();
  ctx.moveTo(px, py);
  ctx.lineTo(tx, ty);
  ctx.strokeStyle = "#18120C";
  ctx.lineWidth = 1.9;
  ctx.stroke();

  ctx.beginPath();
  ctx.ellipse(px, fy + fh, 22, 15, 0, Math.PI, 0);
  ctx.fillStyle = "#1C1712";
  ctx.fill();
  ctx.restore();

  // Caption below meter
  ctx.font = '700 11px "Barlow Condensed", sans-serif';
  ctx.fillStyle = "#E2CFAF";
  ctx.fillText(caption, W * 0.5, fh + 20);
  ctx.restore();
}

function drawCrt() {
  const ctx = crtCanvas.getContext("2d");
  const W = 350, H = 88;
  ctx.save();
  ctx.scale(2, 2);
  ctx.clearRect(0, 0, W, H);

  // Subtle amber CRT phosphor center glow
  const bg = ctx.createRadialGradient(W * 0.5, H * 0.5, 4, W * 0.5, H * 0.5, W * 0.55);
  bg.addColorStop(0, "rgba(255, 184, 77, 0.10)");
  bg.addColorStop(1, "rgba(11, 8, 5, 0)");
  ctx.fillStyle = bg;
  ctx.fillRect(0, 0, W, H);

  // Etched graticule
  for (let i = 1; i <= 3; i++) {
    ctx.strokeStyle = i === 2 ? "#3B2C1B" : "#241B10";
    ctx.lineWidth = 1;
    ctx.beginPath(); ctx.moveTo(0, H * (i / 4)); ctx.lineTo(W, H * (i / 4)); ctx.stroke();
    ctx.beginPath(); ctx.moveTo(W * (i / 4), 0); ctx.lineTo(W * (i / 4), H); ctx.stroke();
  }

  const pitchSt = -12 + params[0] * 24;
  const formSt = params[2] >= 0.5 ? pitchSt : (-12 + params[1] * 24);

  if (hasLiveAudio && tele && tele[4] >= 0.5 && tele[2] > 40) {
    crtReadout.textContent = `${hzToNote(tele[2])} → ${hzToNote(tele[3])} (${pitchSt >= 0 ? "+" : ""}${pitchSt.toFixed(1)} ST)`;
  } else {
    crtReadout.textContent = `RATIO ${Math.pow(2, pitchSt / 12).toFixed(2)}× (${pitchSt >= 0 ? "+" : ""}${pitchSt.toFixed(1)} ST)`;
  }

  if (crtMode === 0) {
    const shiftFrac = (formSt / 12) * 0.14;
    const ptsIn = [], ptsOut = [];
    let p1 = 6, p2 = 16, v1 = -1, v2 = -1;
    for (let b = 0; b < 32; b++) {
      const u = b / 31;
      let vIn, vOut;
      if (hasLiveAudio && tele) {
        vIn = tele[7 + b];
        vOut = tele[39 + b];
      } else {
        vIn = Math.min(1, Math.exp(-(((u - 0.22) / 0.09) ** 2)) * 0.72 + Math.exp(-(((u - 0.52) / 0.11) ** 2)) * 0.85 + Math.exp(-(((u - 0.76) / 0.10) ** 2)) * 0.42);
        const us = u - shiftFrac;
        vOut = Math.min(1, Math.exp(-(((us - 0.22) / 0.09) ** 2)) * 0.72 + Math.exp(-(((us - 0.52) / 0.11) ** 2)) * 0.85 + Math.exp(-(((us - 0.76) / 0.10) ** 2)) * 0.42);
      }
      if (b >= 2 && b <= 12 && vOut > v1) { v1 = vOut; p1 = b; }
      if (b >= 13 && b <= 24 && vOut > v2) { v2 = vOut; p2 = b; }
      const x = u * W;
      ptsIn.push([x, H - 4 - vIn * (H - 12)]);
      ptsOut.push([x, H - 4 - vOut * (H - 12)]);
      const bh = H - ptsOut[b][1];
      if (bh > 4) {
        ctx.fillStyle = "rgba(184, 115, 36, 0.17)";
        ctx.fillRect(x - 1.5, ptsOut[b][1] + 3, 3, bh - 3);
      }
    }

    const traceSmooth = (pts) => {
      ctx.beginPath();
      ctx.moveTo(pts[0][0], pts[0][1]);
      for (let i = 1; i < pts.length - 1; i++) {
        const mx = (pts[i][0] + pts[i + 1][0]) * 0.5;
        const my = (pts[i][1] + pts[i + 1][1]) * 0.5;
        ctx.quadraticCurveTo(pts[i][0], pts[i][1], mx, my);
      }
      ctx.lineTo(pts[pts.length - 1][0], pts[pts.length - 1][1]);
    };

    // Warm gradient fill under shifted curve
    traceSmooth(ptsOut);
    ctx.lineTo(W, H); ctx.lineTo(0, H); ctx.closePath();
    const fg = ctx.createLinearGradient(0, 0, 0, H);
    fg.addColorStop(0, "rgba(255, 184, 77, 0.22)");
    fg.addColorStop(1, "rgba(11, 8, 5, 0)");
    ctx.fillStyle = fg;
    ctx.fill();

    // Dashed input curve
    ctx.save();
    ctx.setLineDash([3.5, 3.5]);
    traceSmooth(ptsIn);
    ctx.strokeStyle = "rgba(158, 118, 64, 0.55)";
    ctx.lineWidth = 1.3;
    ctx.stroke();
    ctx.restore();

    // Multi-pass amber glow + electron core
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    traceSmooth(ptsOut);
    ctx.strokeStyle = "rgba(255, 158, 44, 0.30)";
    ctx.lineWidth = 7.5;
    ctx.stroke();
    ctx.strokeStyle = "#FFD68A";
    ctx.lineWidth = 2.2;
    ctx.stroke();

    [p1, p2].forEach((idx) => {
      ctx.beginPath();
      ctx.arc(ptsOut[idx][0], ptsOut[idx][1], 3, 0, Math.PI * 2);
      ctx.fillStyle = "#FFF4D6";
      ctx.fill();
    });
  } else if (crtMode === 1) {
    const mode = Math.round(params[3] * 2);
    const drawRibbon = (isOut) => {
      ctx.beginPath();
      for (let i = 0; i < PITCH_HIST; i++) {
        const u = i / (PITCH_HIST - 1);
        let m;
        if (hasLiveAudio) {
          const idx = (pitchHistHead + i) % PITCH_HIST;
          m = isOut ? pitchHistOut[idx] : pitchHistIn[idx];
        } else {
          const mIn = 57 + 2.6 * Math.sin(u * 9) + 1.2 * Math.cos(u * 4);
          m = !isOut ? mIn : (mode === 0 ? mIn + pitchSt : mode === 1 ? Math.round(mIn) + pitchSt : 60 + pitchSt);
        }
        const yn = Math.max(0, Math.min(1, (m - 42) / 36));
        const x = u * W, y = H - 5 - yn * (H - 10);
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      }
    };
    ctx.save();
    ctx.setLineDash([3, 3]);
    drawRibbon(false);
    ctx.strokeStyle = "rgba(158, 118, 64, 0.55)";
    ctx.lineWidth = 1.3;
    ctx.stroke();
    ctx.restore();

    drawRibbon(true);
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    ctx.strokeStyle = "rgba(255, 158, 44, 0.30)";
    ctx.lineWidth = 7;
    ctx.stroke();
    ctx.strokeStyle = "#FFD68A";
    ctx.lineWidth = 2.2;
    ctx.stroke();
  } else {
    const drive = params[4], gain = 1 + drive * 4.5, ratio = Math.pow(2, pitchSt / 12);
    const drawWave = (isWet) => {
      ctx.beginPath();
      for (let i = 0; i < 128; i++) {
        const u = i / 127;
        let s;
        if (hasLiveAudio && tele) {
          s = tele[(isWet ? 199 : 71) + i];
        } else {
          const dry = 0.65 * Math.sin(u * Math.PI * 4);
          const shifted = 0.65 * Math.sin(u * Math.PI * 4 * Math.min(2.5, Math.max(0.5, ratio)));
          s = !isWet ? dry : (drive > 0.01 ? (Math.tanh(shifted * gain + 0.18 * drive) - Math.tanh(0.18 * drive)) * 0.85 : shifted);
        }
        const x = u * W, y = H * 0.5 - Math.max(-1, Math.min(1, s)) * (H * 0.43);
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      }
    };
    ctx.save();
    ctx.setLineDash([3, 3]);
    drawWave(false);
    ctx.strokeStyle = "rgba(158, 118, 64, 0.45)";
    ctx.lineWidth = 1.2;
    ctx.stroke();
    ctx.restore();

    drawWave(true);
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    ctx.strokeStyle = "rgba(255, 158, 44, 0.30)";
    ctx.lineWidth = 7;
    ctx.stroke();
    ctx.strokeStyle = "#FFD68A";
    ctx.lineWidth = 2.1;
    ctx.stroke();
  }

  ctx.restore();
}

function drawBakeliteKnob(canvas, norm, opts) {
  const ctx = canvas.getContext("2d");
  const W = canvas.width / 2, H = canvas.height / 2;
  ctx.save();
  ctx.scale(2, 2);
  ctx.clearRect(0, 0, W, H);

  const cx = W * 0.5, cy = H * 0.52;
  const outerR = opts.large ? 32 : 22;
  const tickR = opts.large ? 41 : 30;
  const capR = opts.large ? 19.5 : 13.5;
  const deg = (d) => (d * Math.PI) / 180;
  const startD = 135, sweepD = 270;

  // Radial silkscreen ticks
  for (let i = 0; i <= 12; i++) {
    const a = deg(startD + sweepD * (i / 12));
    const maj = i % 3 === 0;
    const len = maj ? 5 : 2.8;
    ctx.beginPath();
    ctx.moveTo(cx + Math.cos(a) * (tickR - 1.5), cy + Math.sin(a) * (tickR - 1.5));
    ctx.lineTo(cx + Math.cos(a) * (tickR + len), cy + Math.sin(a) * (tickR + len));
    ctx.strokeStyle = maj ? "rgba(201, 183, 154, 0.75)" : "rgba(201, 183, 154, 0.38)";
    ctx.lineWidth = maj ? 1.4 : 1.0;
    ctx.stroke();
  }

  ctx.font = `700 ${opts.large ? 9 : 8}px "Courier Prime", monospace`;
  ctx.textBaseline = "middle";
  ctx.fillStyle = "#C9B79A";
  ctx.textAlign = "center";
  ctx.fillText(opts.mid, cx, cy - tickR - 8);
  ctx.textAlign = "left";
  ctx.fillText(opts.min, cx - tickR - (opts.large ? 12 : 8), cy + tickR * 0.84);
  ctx.textAlign = "right";
  ctx.fillStyle = opts.hot ? "#E84A27" : "#C9B79A";
  ctx.fillText(opts.max, cx + tickR + (opts.large ? 12 : 8), cy + tickR * 0.84);
  if (opts.large) {
    ctx.fillStyle = "#9E8B70";
    ctx.font = '700 8px "Courier Prime", monospace';
    ctx.textAlign = "right"; ctx.fillText("-6", cx - tickR - 5, cy - 10);
    ctx.textAlign = "left";  ctx.fillText("+6", cx + tickR + 5, cy - 10);
  }

  // Cast shadow
  ctx.beginPath();
  ctx.arc(cx + 3.5, cy + 5.5, outerR, 0, Math.PI * 2);
  ctx.fillStyle = "rgba(0,0,0,0.68)";
  ctx.fill();

  // Scalloped fluted dark bakelite skirt
  ctx.save();
  ctx.beginPath();
  ctx.arc(cx, cy, outerR, 0, Math.PI * 2);
  ctx.fillStyle = "#181411";
  ctx.fill();
  ctx.setLineDash(opts.large ? [5.8, 3.8] : [4.6, 3.0]);
  ctx.strokeStyle = "#362D24";
  ctx.lineWidth = opts.large ? 4.8 : 3.8;
  ctx.stroke();
  ctx.restore();

  ctx.beginPath();
  ctx.arc(cx, cy, outerR - 2, 0, Math.PI * 2);
  ctx.fillStyle = "#1A1612";
  ctx.fill();
  ctx.strokeStyle = "#453A2E";
  ctx.lineWidth = 1;
  ctx.stroke();

  // Directional-lit brushed silver top cap
  const sg = ctx.createRadialGradient(cx - capR * 0.3, cy - capR * 0.3, 2, cx, cy, capR * 1.1);
  sg.addColorStop(0, opts.dimmed ? "#9C9283" : "#F5EFE2");
  sg.addColorStop(0.56, opts.dimmed ? "#70675B" : "#C4B69F");
  sg.addColorStop(1, opts.dimmed ? "#453F37" : "#7D705E");
  ctx.beginPath();
  ctx.arc(cx, cy, capR, 0, Math.PI * 2);
  ctx.fillStyle = sg;
  ctx.fill();
  ctx.strokeStyle = "#3D3329";
  ctx.lineWidth = 1;
  ctx.stroke();

  // High-contrast pointer stripe
  const a = deg(startD + sweepD * norm);
  ctx.beginPath();
  ctx.moveTo(cx + Math.cos(a) * (capR * 0.35), cy + Math.sin(a) * (capR * 0.35));
  ctx.lineTo(cx + Math.cos(a) * (outerR - 1.5), cy + Math.sin(a) * (outerR - 1.5));
  ctx.strokeStyle = opts.hot ? "#E84A27" : (opts.dimmed ? "#B8AA96" : "#FFF4DC");
  ctx.lineWidth = opts.large ? 3.3 : 2.7;
  ctx.lineCap = "round";
  ctx.stroke();
  ctx.restore();
}

function drawChromeToggle(isOn) {
  const ctx = linkCanvas.getContext("2d");
  ctx.save();
  ctx.scale(2, 2);
  ctx.clearRect(0, 0, 46, 68);
  const cx = 23, cy = 34;

  ctx.beginPath(); ctx.arc(cx, cy, 15, 0, Math.PI * 2);
  ctx.fillStyle = "#3B332B"; ctx.fill();
  ctx.strokeStyle = "#786A59"; ctx.lineWidth = 1.5; ctx.stroke();

  ctx.beginPath();
  for (let i = 0; i < 6; i++) {
    const a = ((i * 60 - 90) * Math.PI) / 180;
    const x = cx + Math.cos(a) * 12.5, y = cy + Math.sin(a) * 12.5;
    if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
  }
  ctx.closePath();
  const ng = ctx.createLinearGradient(cx - 12, cy - 12, cx + 12, cy + 12);
  ng.addColorStop(0, "#B8ADA0"); ng.addColorStop(1, "#6E6458");
  ctx.fillStyle = ng; ctx.fill();
  ctx.strokeStyle = "#29221B"; ctx.lineWidth = 1.2; ctx.stroke();

  ctx.beginPath(); ctx.arc(cx, cy, 7.5, 0, Math.PI * 2);
  ctx.fillStyle = "#181411"; ctx.fill();

  const d = isOn ? -1 : 1;
  ctx.beginPath();
  ctx.moveTo(cx - 2.5, cy + d * 2);
  ctx.lineTo(cx - 5, cy + d * 27);
  ctx.bezierCurveTo(cx - 5, cy + d * 32, cx + 8, cy + d * 32, cx + 8, cy + d * 27);
  ctx.lineTo(cx + 5, cy + d * 2);
  ctx.closePath();
  ctx.fillStyle = "rgba(0,0,0,0.55)"; ctx.fill();

  ctx.beginPath();
  ctx.moveTo(cx - 3.5, cy);
  ctx.lineTo(cx - 6, cy + d * 23);
  ctx.bezierCurveTo(cx - 6, cy + d * 29, cx + 6, cy + d * 29, cx + 6, cy + d * 23);
  ctx.lineTo(cx + 3.5, cy);
  ctx.closePath();
  const cg = ctx.createLinearGradient(cx - 6, 0, cx + 6, 0);
  cg.addColorStop(0, "#6B655D"); cg.addColorStop(0.35, "#F7F2E8");
  cg.addColorStop(0.65, "#B8AEA0"); cg.addColorStop(1, "#4A443C");
  ctx.fillStyle = cg; ctx.fill();
  ctx.strokeStyle = "#3D362E"; ctx.lineWidth = 0.8; ctx.stroke();
  ctx.restore();
}

function drawChickenHead(mode) {
  const ctx = modeCanvas.getContext("2d");
  ctx.save();
  ctx.scale(2, 2);
  ctx.clearRect(0, 0, 126, 112);

  const cx = 63, cy = 68;
  const labels = ["TRANS", "QUANTIZE", "ROBOT"];
  const lx = [20, 63, 106], ly = [34, 14, 34];
  const dx = [31, 63, 95], dy = [43, 24, 43];
  const angs = [-48, 0, 48];

  ctx.font = '700 10.5px "Barlow Condensed", sans-serif';
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  for (let i = 0; i < 3; i++) {
    const sel = i === mode;
    ctx.fillStyle = sel ? "#FFB84D" : "#9E8B70";
    ctx.fillText(labels[i], lx[i], ly[i]);
    ctx.beginPath();
    ctx.arc(dx[i], dy[i], sel ? 3.2 : 2.3, 0, Math.PI * 2);
    ctx.fillStyle = sel ? "#FFB84D" : "#7D6B54";
    ctx.fill();
  }

  ctx.beginPath(); ctx.arc(cx + 3, cy + 5, 22, 0, Math.PI * 2);
  ctx.fillStyle = "rgba(0,0,0,0.65)"; ctx.fill();

  ctx.beginPath(); ctx.arc(cx, cy, 22, 0, Math.PI * 2);
  ctx.fillStyle = "#2A231C"; ctx.fill();
  ctx.strokeStyle = "#5E4E3D"; ctx.lineWidth = 1.5; ctx.stroke();

  ctx.save();
  ctx.translate(cx, cy);
  ctx.rotate((angs[mode] * Math.PI) / 180);
  ctx.beginPath();
  ctx.moveTo(0, -35);
  ctx.lineTo(10, -8);
  ctx.lineTo(15, 14);
  ctx.bezierCurveTo(15, 22, -15, 22, -15, 14);
  ctx.lineTo(-10, -8);
  ctx.closePath();
  const cg = ctx.createLinearGradient(-15, -30, 15, 20);
  cg.addColorStop(0, "#FFF5DF"); cg.addColorStop(0.55, "#DFC89E"); cg.addColorStop(1, "#967E59");
  ctx.fillStyle = cg; ctx.fill();
  ctx.strokeStyle = "#4A3A26"; ctx.lineWidth = 1.2; ctx.stroke();

  ctx.beginPath(); ctx.moveTo(0, -31); ctx.lineTo(0, 15);
  ctx.strokeStyle = "#5C4A32"; ctx.lineWidth = 2; ctx.lineCap = "round"; ctx.stroke();
  ctx.beginPath(); ctx.arc(0, 0, 5, 0, Math.PI * 2);
  ctx.fillStyle = "#2B2219"; ctx.fill();
  ctx.restore();
  ctx.restore();
}

function syncStaticControls() {
  const pitchSt = -12 + params[0] * 24;
  const linkOn = params[2] >= 0.5;
  const formNorm = linkOn ? params[0] : params[1];
  const formSt = -12 + formNorm * 24;
  const mode = Math.round(params[3] * 2);
  const active = params[6] < 0.5;

  progName.textContent = PRESETS[presetIdx].name;
  pilotLbl.textContent = active ? "PILOT" : "BYPASS";
  pilotBtn.classList.toggle("bypassed", !active);
  jewelCore.setAttribute("fill", active ? "url(#jewelOn)" : "url(#jewelOff)");

  lblPitch.textContent = `PITCH (${pitchSt >= 0 ? "+" : ""}${pitchSt.toFixed(1)})`;
  lblFormant.textContent = `FORMANT (${formSt >= 0 ? "+" : ""}${formSt.toFixed(1)})`;
  lblLink.textContent = linkOn ? "ON" : "OFF";
  lblLink.classList.toggle("on", linkOn);
  lblDrive.textContent = `DRIVE ${Math.round(params[4] * 100)}%`;
  lblMix.textContent = `MIX ${Math.round(params[5] * 100)}%`;

  drawBakeliteKnob(knobPitchC, params[0], { large: true, min: "-12", mid: "0", max: "+12", hot: false, dimmed: false });
  drawChromeToggle(linkOn);
  drawBakeliteKnob(knobFormantC, formNorm, { large: true, min: "-12", mid: "0", max: "+12", hot: false, dimmed: linkOn });
  drawChickenHead(mode);
  drawBakeliteKnob(knobDriveC, params[4], { large: false, min: "0", mid: "5", max: "10", hot: true, dimmed: false });
  drawBakeliteKnob(knobMixC, params[5], { large: false, min: "DRY", mid: "50", max: "WET", hot: false, dimmed: false });
}

function animate() {
  const targetIn = (sourceMode !== "paused" && tele) ? rmsToVu(tele[0]) : 0;
  const targetOut = (sourceMode !== "paused" && tele) ? rmsToVu(tele[1]) : 0;
  vuInSmooth += (targetIn > vuInSmooth ? 0.28 : 0.10) * (targetIn - vuInSmooth);
  vuOutSmooth += (targetOut > vuOutSmooth ? 0.28 : 0.10) * (targetOut - vuOutSmooth);

  const inCap = (sourceMode !== "paused" && tele && tele[4] >= 0.5 && tele[2] > 40)
    ? `INPUT · ${hzToNote(tele[2])} ${Math.round(tele[2])}Hz`
    : "INPUT · READY";
  const driveDb = params[4] * 12;
  const outCap = driveDb > 0.2 ? `OUTPUT · TUBE +${Math.round(driveDb)}dB` : "OUTPUT · CLEAN";

  drawCreamVu(vuInCanvas, vuInSmooth, inCap);
  drawCreamVu(vuOutCanvas, vuOutSmooth, outCap);
  drawCrt();
  requestAnimationFrame(animate);
}

syncStaticControls();
animate();