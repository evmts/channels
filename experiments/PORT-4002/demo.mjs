// Independent check of the receipts written by `bench demo <dir>`, using only the
// WASM verifier. Usage: node demo.mjs <verify.wasm> <dir>
import { readFileSync } from "node:fs";
const [wasmPath, dir] = process.argv.slice(2);
const code = readFileSync(wasmPath);
const { exports: v } = (await WebAssembly.instantiate(code)).instance; // no imports: no IO possible
const log2Pages = 11;
const check = (bytes) => {
  const p = v.alloc(bytes.length);
  new Uint8Array(v.memory.buffer, p, bytes.length).set(bytes);
  return v.verify(p, bytes.length, log2Pages);
};
const honest = readFileSync(`${dir}/honest.receipt`);
const disputed = readFileSync(`${dir}/disputed.receipt`);
const corrupt = Uint8Array.from(honest);
corrupt[corrupt.length - 1] ^= 1;
const results = [
  ["honest turn", check(honest), 1],
  ["disputed turn", check(disputed), 0],
  ["corrupted receipt", check(corrupt), -1],
  ["empty receipt", check(new Uint8Array(0)), -1],
];
const t0 = performance.now();
for (let i = 0; i < 1000; i++) if (check(honest) !== 1) throw new Error("unstable verdict");
const us = performance.now() - t0; // 1000 runs: total ms equals us per run
console.log(`verifier ${code.length} bytes, receipt ${honest.length} bytes, ${us.toFixed(0)} us per check`);
for (const [name, got, want] of results) {
  console.log(`${got === want ? "ok  " : "FAIL"} ${name}: ${got}`);
  if (got !== want) process.exitCode = 1;
}
