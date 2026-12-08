import { spawn } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';

const app = resolve(process.argv[2]);
const script = join(dirname(app), 'wasm', 'scripts', 'wasm-units.escript');
const started = performance.now();
const elapsed = () => ((performance.now() - started) / 1000).toFixed(1);

console.log('[unit] Checking Linux and any fetched FreeBSD units. Rebuilding can take a few minutes.');
const build = spawn('escript', [script, app], {
  stdio: 'inherit',
  env: {
    ...process.env,
    ERL_COMPILER_OPTIONS: process.env.ERL_COMPILER_OPTIONS ?? '[time]',
  },
});

const progress = setInterval(() => {
  console.log(`[unit] Unit builder still running (${elapsed()} s elapsed).`);
}, 15_000);

build.once('error', (error) => console.error(`[unit] ${error.message}`));
build.once('close', (code, signal) => {
  clearInterval(progress);
  if (code === 0) {
    console.log(`[unit] Unit builder finished in ${elapsed()} s.`);
  } else {
    console.error(`[unit] Unit builder stopped after ${elapsed()} s (${signal ?? `exit ${code}`}).`);
    process.exitCode = code > 0 ? code : 1;
  }
});
