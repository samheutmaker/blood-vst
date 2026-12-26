/*
 * LittleBloodBoy Real-Time Web Audio Worklet Processor
 * Executes Blood's 75 KB SIMD128 WebAssembly DSP module (`little_blood_boy.wasm`)
 * directly on the browser's dedicated audio rendering thread (zero GC per quantum).
 */

class LittleBloodBoyProcessor extends AudioWorkletProcessor {
  constructor(options) {
    super();
    this.ready = false;
    this.e = null;
    this.handle = 0n;
    this.inLPtr = 0;
    this.inRPtr = 0;
    this.outLPtr = 0;
    this.outRPtr = 0;
    this.telePtr = 0;
    this.teleFloats = 327;
    this.maxFrames = 128;

    // Normalized [0..1] parameters: Pitch, Formant, Link, Mode, Drive, Mix, Bypass
    this.params = new Float32Array([0.5, 0.5, 0.0, 0.0, 0.0, 1.0, 0.0]);
    this.sourceMode = "synth"; // "synth" | "external" | "paused"
    this.sampleIdx = 0;
    this.synthPhase = 0;
    this.teleCounter = 0;

    this.port.onmessage = (ev) => {
      const msg = ev.data;
      if (!msg) return;
      if (msg.type === "param") {
        if (msg.id >= 0 && msg.id < 7) {
          this.params[msg.id] = msg.value;
        }
      } else if (msg.type === "params") {
        for (let i = 0; i < 7; i++) this.params[i] = msg.values[i];
      } else if (msg.type === "source") {
        this.sourceMode = msg.mode;
        if (this.ready && this.handle !== 0n && msg.reset) {
          this.e.lbb_wasm_reset(this.handle);
        }
      } else if (msg.type === "midi") {
        if (this.ready && this.handle !== 0n) {
          this.e.lbb_wasm_midi_note(this.handle, msg.note | 0, msg.velocity || 0.9, msg.on ? 1 : 0);
        }
      }
    };

    const wasmBytes = options?.processorOptions?.wasmBytes;
    if (wasmBytes) {
      this._initWasm(wasmBytes);
    }
  }

  async _initWasm(wasmBytes) {
    try {
      const { instance } = await WebAssembly.instantiate(wasmBytes, {});
      const e = instance.exports;
      if (typeof e.__wasm_call_ctors === "function") e.__wasm_call_ctors();

      this.e = e;
      this.teleFloats = e.lbb_wasm_tele_floats() >>> 0;
      this.handle = e.lbb_wasm_create(sampleRate);
      e.lbb_wasm_prepare(this.handle, sampleRate, this.maxFrames);

      this.inLPtr  = e.blood_alloc(this.maxFrames * 4, 16) >>> 0;
      this.inRPtr  = e.blood_alloc(this.maxFrames * 4, 16) >>> 0;
      this.outLPtr = e.blood_alloc(this.maxFrames * 4, 16) >>> 0;
      this.outRPtr = e.blood_alloc(this.maxFrames * 4, 16) >>> 0;
      this.telePtr = e.blood_alloc(this.teleFloats * 4, 16) >>> 0;
      this.ready = true;
      this.port.postMessage({ type: "ready", sampleRate });
    } catch (err) {
      this.port.postMessage({ type: "error", message: String(err) });
    }
  }

  _fillSynthVocal(memF32, inLOff, inROff, n) {
    const notesHz = [220.0, 246.94, 261.63, 329.63, 293.66, 261.63, 246.94, 220.0];
    const sr = sampleRate;
    for (let i = 0; i < n; i++) {
      const sec = this.sampleIdx / sr;
      const step = Math.floor(sec / 0.72) % 8;
      const notePos = (sec % 0.72) / 0.72;
      let env = 1.0;
      if (notePos < 0.08) env = notePos / 0.08;
      else if (notePos > 0.85) env = (1.0 - notePos) / 0.15;
      env = Math.max(0.0, Math.min(1.0, env));

      const f0 = notesHz[step] * (1.0 + 0.012 * Math.sin(2.0 * Math.PI * 5.2 * sec));
      this.synthPhase += (2.0 * Math.PI * f0) / sr;
      if (this.synthPhase > 6283.185) this.synthPhase -= 6283.185;

      // Rich 3-formant sung vowel ("ah/oo") — great for showcasing Formant + Quantize + Robot!
      let s = 0.0;
      for (let h = 1; h <= 12; h++) {
        const fh = f0 * h;
        const d1 = (fh - 540.0) / 190.0;
        const d2 = (fh - 1350.0) / 310.0;
        const d3 = (fh - 2650.0) / 420.0;
        const fg = 0.22 + Math.exp(-0.5 * d1 * d1) + 0.72 * Math.exp(-0.5 * d2 * d2) + 0.30 * Math.exp(-0.5 * d3 * d3);
        s += (fg / Math.pow(h, 0.85)) * Math.sin(this.synthPhase * h);
      }
      const val = s * 0.17 * env;
      memF32[inLOff + i] = val;
      memF32[inROff + i] = val;
      this.sampleIdx++;
    }
  }

  process(inputs, outputs) {
    const out = outputs[0];
    if (!out || out.length === 0) return true;
    const outL = out[0];
    const outR = out[1] || out[0];
    const n = outL.length;

    if (!this.ready || this.handle === 0n || this.sourceMode === "paused") {
      outL.fill(0);
      if (out[1]) outR.fill(0);
      return true;
    }

    const e = this.e;
    let memF32 = new Float32Array(e.memory.buffer);
    const inLOff = this.inLPtr >>> 2;
    const inROff = this.inRPtr >>> 2;

    if (this.sourceMode === "synth") {
      this._fillSynthVocal(memF32, inLOff, inROff, n);
    } else {
      const inp = inputs[0];
      if (inp && inp.length > 0 && inp[0] && inp[0].length >= n) {
        const ch0 = inp[0];
        const ch1 = (inp.length > 1 && inp[1] && inp[1].length >= n) ? inp[1] : ch0;
        memF32.set(ch0.subarray(0, n), inLOff);
        memF32.set(ch1.subarray(0, n), inROff);
      } else {
        memF32.fill(0, inLOff, inLOff + n);
        memF32.fill(0, inROff, inROff + n);
      }
    }

    const p = this.params;
    e.lbb_wasm_process_stereo(
      this.handle,
      this.inLPtr, this.inRPtr, this.outLPtr, this.outRPtr,
      n,
      p[0], p[1], p[2], p[3], p[4], p[5], p[6],
      this.telePtr
    );

    // Refresh view after WASM call (safe if memory.grow ever occurs)
    memF32 = new Float32Array(e.memory.buffer);
    const outLOff = this.outLPtr >>> 2;
    const outROff = this.outRPtr >>> 2;
    outL.set(memF32.subarray(outLOff, outLOff + n));
    if (out[1]) {
      outR.set(memF32.subarray(outROff, outROff + n));
    }

    // Stream telemetry to main thread at ~60 Hz (every 6 blocks @ 48 kHz = 16 ms)
    this.teleCounter++;
    if (this.teleCounter >= 6) {
      this.teleCounter = 0;
      const tb = this.telePtr >>> 2;
      const copy = new Float32Array(this.teleFloats);
      copy.set(memF32.subarray(tb, tb + this.teleFloats));
      this.port.postMessage({ type: "tele", data: copy }, [copy.buffer]);
    }

    return true;
  }
}

registerProcessor("little-blood-boy-processor", LittleBloodBoyProcessor);