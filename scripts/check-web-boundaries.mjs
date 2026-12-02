import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { isAbsolute, join, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const temp = mkdtempSync(join(tmpdir(), 'clipnote-boundaries-'));
const config = join(temp, 'tsconfig.json');
const layers = ['src', 'worker', 'shared'];
const forbidden = [];

try {
  for (const layer of layers) {
    writeFileSync(config, JSON.stringify({
      extends: join(root, 'tsconfig.json'),
      compilerOptions: { types: [] },
      include: [join(root, layer, '**/*')],
    }));
    const compiler = join(root, 'node_modules', 'typescript', 'bin', 'tsc');
    const graph = execFileSync(process.execPath, [compiler, '--project', config, '--listFilesOnly'], {
      cwd: root,
      encoding: 'utf8',
    });
    for (const file of graph.trim().split(/\r?\n/)) {
      if (!isAbsolute(file)) continue;
      const path = relative(root, file);
      const owner = path.split(sep)[0];
      if (owner !== layer && owner !== 'shared' && layers.includes(owner)) {
        forbidden.push(layer + ' reaches ' + path);
      }
    }
  }
} finally {
  rmSync(temp, { recursive: true, force: true });
}

if (forbidden.length) {
  console.error(forbidden.join('\n'));
  process.exitCode = 1;
} else {
  console.log('ClipNote dependency boundaries passed');
}
