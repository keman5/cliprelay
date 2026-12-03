import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, mkdirSync, writeFileSync, existsSync, rmSync, copyFileSync } from 'node:fs';
import { tmpdir, homedir } from 'node:os';
import { join } from 'node:path';
import assert from 'node:assert/strict';

const simctl = (...args) => execFileSync('xcrun',['simctl', ...args],{encoding:'utf8'}).trim();
const devices = Object.values(JSON.parse(simctl('list','devices','available','-j')).devices).flat();
const sim = process.env.CLIPRELAY_SIM ?? devices.find(d=>d.name==='ClipRelay-QA')?.udid;
assert.ok(sim,'Build and install using cliprelay/build.sh first');
const id='cc.macseek.cliprelay';
const container=simctl('get_app_container',sim,id,'data');
const mac=mkdtempSync(join(tmpdir(),'cliprelay-qa-'));
const ios=join(container,'Documents','relay-qa');
let proc;
const wait=async(file,dir) => {
  for(let i=0; i<600; i++) {
    if(existsSync(join(dir,file))) return readFileSync(join(dir,file),'utf8');
    const terminal=join(dir,'result');
    if(existsSync(terminal)) throw Error(readFileSync(terminal,'utf8'));
    if (dir === mac && (proc.exitCode !== null || proc.signalCode !== null)) {
      throw new Error(`Mac QA exited with ${proc.signalCode ?? `status ${proc.exitCode}`} before writing ${file}`);
    }
    await new Promise(r=>setTimeout(r,250));
  }
  throw Error('Timeout waiting for '+file+' in '+dir);
};
const localOnly = process.argv.includes('--local-only');
const duplexOnly = process.argv.includes('--duplex-only');
const mode = localOnly ? '1' : '0';
try {
  try{execFileSync('xcrun',['simctl','terminate',sim,id],{stdio:'ignore'})}catch{}
  rmSync(ios,{recursive:true,force:true});
  mkdirSync(ios,{recursive:true,mode:0o700});
  if (!localOnly && !duplexOnly) {
    const conf=process.env.CLIPRELAY_CONFIG_DIR ?? join(homedir(),'.config','cliprelay-test');
    const { RELAY_TOKEN }=JSON.parse(readFileSync(join(conf,'worker-secrets.json'),'utf8'));
    assert.match(RELAY_TOKEN,/^[a-f0-9]{64}$/);
    for(const d of [mac,ios]) writeFileSync(join(d,'credential'),RELAY_TOKEN,{mode:0o600});
  }
  const duplex = duplexOnly ? '1' : '0';
  proc=spawn(process.env.CLIPRELAY_QA_MAC_BINARY ?? '/Applications/ClipRelay.app/Contents/MacOS/ClipRelay',['--relay-qa'],{env:{...process.env,CLIPRELAY_QA_DIR:mac,CLIPRELAY_QA_LOCAL_ONLY:mode,CLIPRELAY_QA_DUPLEX_ONLY:duplex},stdio:'ignore'});
  await new Promise((resolve, reject) => {
    proc.once('spawn', resolve);
    proc.once('error', error => reject(new Error('Unable to start the Mac QA process', { cause: error })));
  });
  process.env.SIMCTL_CHILD_CLIPRELAY_QA_LOCAL_ONLY = mode;
  process.env.SIMCTL_CHILD_CLIPRELAY_QA_DUPLEX_ONLY = duplex;
  simctl('launch',sim,id,'--relay-qa');
  for(const d of [mac,ios]) await wait('card',d);
  copyFileSync(join(mac,'card'),join(ios,'peer')); copyFileSync(join(ios,'card'),join(mac,'peer'));
  for(const d of [mac,ios]) await wait('ready',d);
  copyFileSync(join(ios,'phone.clipnote'),join(mac,'phone.clipnote'));
  for(const d of [mac,ios]) writeFileSync(join(d,'go'),'');
  if (localOnly) {
    for (const [file, source, target] of [
      ['hub-history', mac, ios], ['verified-first', ios, mac],
      ['hub-updated', mac, ios], ['verified-update', ios, mac],
    ]) {
      await wait(file, source);
      copyFileSync(join(source, file), join(target, file));
    }
  }
  for(const [name,d] of [['Mac',mac],['iOS Simulator',ios]]) {
    const result=await wait('result',d);
    console.log(name,result,'Discovery:',existsSync(join(d,'discovery'))?readFileSync(join(d,'discovery'),'utf8'):'unavailable');
    assert.match(result,/^PASS /);
  }
} finally {
  if (proc?.pid && proc.exitCode === null && proc.signalCode === null) proc.kill();
  try{simctl('terminate',sim,id)}catch{}
  rmSync(mac,{recursive:true,force:true});
  rmSync(ios,{recursive:true,force:true});
}
