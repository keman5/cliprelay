import { execFileSync, spawnSync } from 'node:child_process';
import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const project = fileURLToPath(new URL('..', import.meta.url));
const sources = readdirSync(new URL('../Shared/', import.meta.url), { recursive: true })
  .filter(file => file.endsWith('.swift'))
  .map(file => 'Shared/' + file);
const iosSdk = execFileSync('xcrun', ['--sdk', 'iphonesimulator', '--show-sdk-path'], { encoding: 'utf8' }).trim();
const checks = [
  ['macOS', []],
  ['iOS Simulator', ['-sdk', iosSdk, '-target', 'arm64-apple-ios17.0-simulator']],
];
const uiFrameworks = new Set(['AppKit', 'SwiftUI', 'UIKit']);

for (const [platform, options] of checks) {
  const scan = spawnSync('xcrun', [
    'swiftc', '-scan-dependencies', '-whole-module-optimization', '-module-name', 'ClipRelayShared', ...options, ...sources,
  ], { cwd: project, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  if (scan.error) throw scan.error;
  if (scan.status !== 0) {
    console.error(scan.stderr.slice(-4000));
    process.exit(1);
  }
  // Swift versions emit the dependency graph on either standard output or standard error.
  const graph = JSON.parse(scan.stdout.trim() || scan.stderr);
  const moduleIndex = graph.modules.findIndex(entry => entry.swift === graph.mainModuleName);
  const imports = graph.modules[moduleIndex + 1].directDependencies;
  const disallowed = imports.map(entry => entry.swift ?? entry.clang).filter(module => uiFrameworks.has(module));
  if (disallowed.length) {
    console.error(platform + ' Shared code imports UI frameworks: ' + [...new Set(disallowed)].join(', '));
    process.exitCode = 1;
  } else {
    console.log(platform + ' Shared dependency boundary passed');
  }
}
