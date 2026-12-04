// Run with the pinned unkernel npm package installed beside this file.
import { createKernel, nodeFs } from "unkernel/node";
import { resolve } from "node:path";
const [image, share, mode] = process.argv.slice(2);
if (!image || !share || !["on", "off"].includes(mode))
    throw new Error("usage: node run.mjs ALPINE_IMAGE DIRECTORY_WITH_CRYPTO on|off");
const vm = await createKernel({ distro: resolve(image), memoryMiB: 512, cpus: 1, jit: mode === "on" });
async function run(command, args) {
    const result = await vm.exec(command, args, { user: "root", timeout: 900000 });
    if (result.exitCode !== 0) throw new Error(JSON.stringify(result));
    return result.stdout;
}
try {
    await vm.mount("/mnt/host", nodeFs(resolve(share)));
    await run("sh", ["-c", "cp /mnt/host/crypto /tmp/crypto && chmod +x /tmp/crypto"]);
    for (const alg of ["gcm", "sha256"]) {
        const start = performance.now();
        const output = await run("/tmp/crypto", [alg]);
        console.log(alg, "host_elapsed_ms=" + (performance.now() - start).toFixed(1), output);
    }
} finally { await vm.stop(); }
