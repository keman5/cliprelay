import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const projectFile = process.argv[2] ??
  fileURLToPath(new URL('../ClipRelay.xcodeproj/project.pbxproj', import.meta.url));
const { rootObject, objects } = JSON.parse(
  execFileSync('plutil', ['-convert', 'json', '-o', '-', projectFile], { encoding: 'utf8' }),
);
const project = objects[rootObject];
const filePaths = new Map();

function readGroup(reference, parent) {
  const item = objects[reference];
  const path = join(parent, item.path ?? '');
  if (item.isa === 'PBXGroup') {
    for (const child of item.children) readGroup(child, path);
  } else {
    filePaths.set(reference, path);
  }
}

readGroup(project.mainGroup, '');
const boundaries = {
  ClipRelayMac: { sources: ['App', 'Shared'], dependencies: [] },
  ClipRelayPhone: { sources: ['App', 'Shared'], dependencies: ['ClipRelayKeyboard', 'ClipRelayShare'] },
  ClipRelayKeyboard: { sources: ['Keyboard', 'Shared'], dependencies: [] },
  ClipRelayShare: { sources: ['Share', 'Shared'], dependencies: [] },
  ClipRelayHistoryUITests: { sources: ['UITests'], dependencies: ['ClipRelayPhone'] },
};

const targets = project.targets.map((reference) => objects[reference]);
assert.deepEqual(targets.map((target) => target.name).sort(), Object.keys(boundaries).sort());
for (const target of targets) {
  const { sources, dependencies } = boundaries[target.name];
  const roots = new Set();
  for (const phase of target.buildPhases.map((reference) => objects[reference])) {
    if (phase.isa !== 'PBXSourcesBuildPhase') continue;
    for (const reference of phase.files) {
      const path = filePaths.get(objects[reference].fileRef);
      const root = path?.split('/')[0];
      assert.ok(sources.includes(root), target.name + ' compiles a source outside its boundary: ' + (path ?? reference));
      roots.add(root);
    }
  }
  assert.deepEqual([...roots].sort(), sources, target.name + ' is missing a source directory');
  const actualDependencies = target.dependencies.map((reference) => objects[objects[reference].target]?.name).sort();
  assert.deepEqual(actualDependencies, dependencies, target.name + ' has unexpected target dependencies');
}

console.log('ClipRelay generated target boundaries passed');
