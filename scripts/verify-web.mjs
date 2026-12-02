import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { access, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { unstable_dev } from 'wrangler';

const args = process.argv.slice(2);
const apiOnly = args[0] === '--api-only';
if (args.length !== (apiOnly ? 1 : 0)) {
  console.error('用法：node scripts/verify-web.mjs [--api-only]');
  process.exit(2);
}

process.chdir(fileURLToPath(new URL('../', import.meta.url)));
try {
  await access('dist/index.html');
} catch {
  throw new Error('找不到网页构建产物，请先运行 bash build.sh');
}

async function run(script, ...args) {
  const child = spawn(process.execPath, [script, ...args], { stdio: 'inherit' });
  const [code, signal] = await once(child, 'exit');
  if (code !== 0) throw new Error(`${script} 退出（${signal ?? code}）`);
}

async function verify(script) {
  const scratch = await mkdtemp(join(tmpdir(), 'clipnote-verify-'));
  let worker;
  try {
    const persistTo = join(scratch, 'd1');
    await run('node_modules/.bin/wrangler', 'd1', 'migrations', 'apply', 'DB', '--local', '--persist-to', persistTo);
    worker = await unstable_dev('worker/index.ts', {
      ip: '127.0.0.1',
      port: 0,
      local: true,
      persistTo,
      logLevel: 'warn',
      experimental: { disableExperimentalWarning: true, disableDevRegistry: true },
    });
    await run(script, 'http://127.0.0.1:' + worker.port);
  } finally {
    await worker?.stop();
    await rm(scratch, { recursive: true });
  }
}

// Both suites exercise authentication from loopback. Give each its own rate limiter and D1.
await verify('scripts/verify-api.mjs');
if (!apiOnly) await verify('scripts/verify-browser.mjs');
