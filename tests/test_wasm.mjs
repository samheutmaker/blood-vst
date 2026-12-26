import { readFileSync } from "node:fs";
import assert from "node:assert/strict";

const wasmPath = process.argv[2] || "web/little_blood_boy.wasm";
const wasmBytes = readFileSync(wasmPath);
const mod = await WebAssembly.compile(wasmBytes);
const importsDesc = WebAssembly.Module.imports(mod);
const exportsDesc = WebAssembly.Module.exports(mod);

console.log(`Loaded ${wasmPath} (${(wasmBytes.byteLength / 1024).toFixed(1)} KB)`);
console.log(`  WASM imports: ${importsDesc.length}`);
console.log(`  WASM exports: ${exportsDesc.map((e) => e.name).join(", ")}`);
assert.equal(importsDesc.length, 0, "Expected standalone 0-import WASM module");

const instance = await WebAssembly.instantiate(mod, {});
const e = instance.exports;
if (typeof e.__wasm_call_ctors === "function") e.__wasm_call_ctors();

const sr = 48000.0;
const handle = e.lbb_wasm_create(sr);
const latency = e.lbb_wasm_latency_samples() >>> 0;
const teleFloats = e.lbb_wasm_tele_floats() >>> 0;
assert.notEqual(handle, 0n);
assert.equal(latency, 2048);
assert.equal(teleFloats, 327);

const blk = 128;
const inLPtr  = e.blood_alloc(blk * 4, 16) >>> 0;
const inRPtr  = e.blood_alloc(blk * 4, 16) >>> 0;
const outLPtr = e.blood_alloc(blk * 4, 16) >>> 0;
const outRPtr = e.blood_alloc(blk * 4, 16) >>> 0;
const telePtr = e.blood_alloc(teleFloats * 4, 16) >>> 0;

const totalFrames = 16384;
const recorded = new Float32Array(totalFrames);

for (let pos = 0; pos < totalFrames; pos += blk) {
  let memF32 = new Float32Array(e.memory.buffer);
  for (let i = 0; i < blk; i++) {
    const s = 0.5 * Math.sin((2 * Math.PI * 220 * (pos + i)) / sr);
    memF32[(inLPtr >>> 2) + i] = s;
    memF32[(inRPtr >>> 2) + i] = s;
  }
  e.lbb_wasm_process_stereo(
    handle,
    inLPtr, inRPtr, outLPtr, outRPtr,
    blk,
    1.0, 0.5, 1.0, 0.0, 0.0, 1.0, 0.0,
    telePtr
  );
  memF32 = new Float32Array(e.memory.buffer);
  recorded.set(memF32.subarray(outLPtr >>> 2, (outLPtr >>> 2) + blk), pos);
}

let crossings = 0;
for (let i = 6145; i < totalFrames; i++) {
  if (recorded[i - 1] <= 0 && recorded[i] > 0) crossings++;
}
const measuredHz = (crossings * sr) / (totalFrames - 6144);
const memF32 = new Float32Array(e.memory.buffer);
const tb = telePtr >>> 2;
const inRms = memF32[tb + 0];
const outRms = memF32[tb + 1];
const detHz = memF32[tb + 2];
const tgtHz = memF32[tb + 3];
const voiced = memF32[tb + 4];

console.log(`  +12 st pitch shift of 220 Hz sine -> ${measuredHz.toFixed(1)} Hz`);
console.log(`  Telemetry: inRMS=${inRms.toFixed(3)}, outRMS=${outRms.toFixed(3)}, detected=${detHz.toFixed(1)}Hz, target=${tgtHz.toFixed(1)}Hz, voiced=${voiced}`);

assert.ok(measuredHz > 415 && measuredHz < 465, `Expected ~440Hz, got ${measuredHz}`);
assert.ok(inRms > 0.25 && outRms > 0.05, "Expected active RMS telemetry");
assert.ok(detHz > 210 && detHz < 230, `Expected YIN ~220Hz, got ${detHz}`);

e.lbb_wasm_destroy(handle);
e.blood_free(inLPtr, blk * 4);
e.blood_free(inRPtr, blk * 4);
e.blood_free(outLPtr, blk * 4);
e.blood_free(outRPtr, blk * 4);
e.blood_free(telePtr, teleFloats * 4);

console.log("ALL BLOOD WASM32 DSP & TELEMETRY CHECKS PASSED!");