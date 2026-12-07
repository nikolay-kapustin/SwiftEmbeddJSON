// Runs json-probe under Node.js.
//   node Scripts/run-wasm.mjs wasi <file.wasm>   — WASI Preview 1 (node:wasi)
//   node Scripts/run-wasm.mjs none <file.wasm>   -- freestanding: the only import is env.putchar
import { readFile } from "node:fs/promises";
import { WASI } from "node:wasi";

const [mode, file] = process.argv.slice(2);
const bytes = await readFile(file);

if (mode === "wasi") {
  const wasi = new WASI({ version: "preview1", args: [file], env: {}, returnOnExit: true });
  const { instance } = await WebAssembly.instantiate(bytes, wasi.getImportObject());
  process.exitCode = wasi.start(instance);
} else if (mode === "none") {
  const module = await WebAssembly.compile(bytes);
  const imports = WebAssembly.Module.imports(module).map((i) => `${i.module}.${i.name}`);
  console.error(`imports: ${imports.join(", ") || "(none)"}`);
  let out = [];
  const { exports } = await WebAssembly.instantiate(module, {
    env: { putchar: (c) => { out.push(c); if (c === 10) { process.stdout.write(Buffer.from(out)); out = []; } return c; } },
  });
  process.exitCode = exports.run();
  if (out.length) process.stdout.write(Buffer.from(out));
} else {
  console.error("usage: run-wasm.mjs wasi|none <file.wasm>");
  process.exitCode = 2;
}
