import { execFileSync } from 'node:child_process';
import { isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const compiler = join(root, 'node_modules', 'typescript', 'bin', 'tsc');
const layers = new Set(['src', 'worker', 'shared']);
const graph = new Map();

function projectFile(file) {
  const path = relative(root, resolve(root, file));
  if (isAbsolute(path) || path === '..' || path.startsWith('..' + sep)) return undefined;
  if (path.split(sep).includes('node_modules')) return undefined;
  return path;
}

// TypeScript reports the importing file under each resolved module, including alias imports.
const explanation = execFileSync(process.execPath, [compiler, '--explainFiles', '--noCheck', '--pretty', 'false'], {
  cwd: root,
  encoding: 'utf8',
});
let importedFile;
for (const line of explanation.split(/\r?\n/)) {
  if (/^\S/.test(line)) {
    importedFile = projectFile(line);
    if (importedFile && !graph.has(importedFile)) graph.set(importedFile, new Set());
  } else if (importedFile) {
    const reason = line.match(/^\s+(?:Imported|Referenced) via .* from file '(.+)'(?: with packageId .*)?$/);
    if (!reason) continue;
    const importer = projectFile(reason[1]);
    if (importer) {
      if (!graph.has(importer)) graph.set(importer, new Set());
      graph.get(importer).add(importedFile);
    }
  }
}

const layerOf = (file) => file.split(sep)[0];
const violations = [];
for (const layer of layers) {
  const entryFiles = [...graph.keys()].filter((file) => layerOf(file) === layer);
  if (!entryFiles.length) throw new Error('TypeScript reported no source files for ' + layer);
  const reachable = new Set(entryFiles);
  for (const file of reachable) {
    for (const imported of graph.get(file)) reachable.add(imported);
  }
  for (const file of reachable) {
    const owner = layerOf(file);
    if (owner !== layer && owner !== 'shared' && layers.has(owner)) violations.push(layer + ' reaches ' + file);
  }
}

const complete = new Set();
const visiting = new Set();
function findCycle(file) {
  if (visiting.has(file)) {
    const stack = [...visiting];
    return [...stack.slice(stack.indexOf(file)), file];
  }
  if (complete.has(file)) return;
  visiting.add(file);
  for (const imported of graph.get(file)) {
    const cycle = findCycle(imported);
    if (cycle) return cycle;
  }
  visiting.delete(file);
  complete.add(file);
}
for (const file of graph.keys()) {
  const cycle = findCycle(file);
  if (cycle) {
    violations.push('Circular ClipNote dependency: ' + cycle.join(' -> '));
    break;
  }
}

if (violations.length) {
  console.error(violations.join('\n'));
  process.exitCode = 1;
} else {
  console.log('ClipNote dependency boundaries and cycle checks passed');
}
