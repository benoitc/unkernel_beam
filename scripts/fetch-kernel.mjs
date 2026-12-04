// The npm release is pinned in the Makefile. Install only its verified kernel.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, renameSync, rmSync, utimesSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';

function digest(file) {
  return createHash('sha256').update(readFileSync(file)).digest('hex');
}

function fetchKernel(version, expected, target) {
  if (!/^[0-9a-f]{64}$/.test(expected)) throw new Error('Invalid kernel SHA-256 pin');
  try {
    if (digest(target) === expected) return;
    console.error(`Cached ${target} differs from the pin. Fetching unkernel@${version}.`);
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }

  const cwd = mkdtempSync(join(dirname(resolve(target)), '.fetch-'));
  try {
    execFileSync('npm', ['pack', '--silent', '--ignore-scripts', `unkernel@${version}`], { cwd });
    const member = 'package/dist/unkernel.wasm';
    execFileSync('tar', ['-xzf', `unkernel-${version}.tgz`, member], { cwd });
    const staged = join(cwd, member);
    const actual = digest(staged);
    if (actual !== expected) {
      throw new Error(`unkernel@${version}: expected SHA-256 ${expected}, got ${actual}`);
    }
    // npm archives use a fixed timestamp. Let make see the installed change.
    const now = new Date();
    utimesSync(staged, now, now);
    renameSync(staged, target);
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
}

fetchKernel(...process.argv.slice(2));
