import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, linkSync, symlinkSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { isSessionArtifact } from '../session_artifacts.mjs';
import { inspectFileForPreview, readFileChunk } from '../file_preview.mjs';

test('session artifacts: only ordinary output files under known user data layouts', t => {
  const root = mkdtempSync(join(tmpdir(), 'vh-preview-'));
  t.after(() => rmSync(root, {recursive:true, force:true}));
  const brain = join(root,'providers','antigravity','a'.repeat(64),'antigravity-acp','brain',randomUUID());
  const dir = join(brain,'scratch');
  const attachments = join(root,'attachments');
  for (const d of [dir,attachments,join(dir,'.ssh')]) mkdirSync(d,{recursive:true});
  function file(base,name) {
    const p = join(base,name);
    writeFileSync(p,'sample');
    return p;
  }
  for (const name of ['run_person2_16s.py','任务 1.ipynb','test.png','output.mp4','workflow.json']) {
    const p = file(dir,name);
    assert.ok(isSessionArtifact(p,root),name);
    assert.equal(inspectFileForPreview(p).size,6);
    assert.equal(readFileChunk(p,{offset:0,length:3}).size,6);
  }
  assert.ok(isSessionArtifact(file(attachments,randomUUID()+'-'+randomUUID()+'.png'),root));
  for (const name of ['.env','auth.json','cookies.json','client_secret.json','credentials.json','file.key','.ssh/test.txt','private.pem','file.exe']) {
    assert.equal(isSessionArtifact(file(dir,name),root),false,name);
  }
  assert.equal(isSessionArtifact(file(attachments,'other.json'),root),false);
  const other = file(brain,'outside.txt');
  assert.equal(isSessionArtifact(other,root),false);
  assert.equal(isSessionArtifact(join(dir,'missing.py'),root),false);
  linkSync(other,join(dir,'alias.txt'));
  assert.equal(isSessionArtifact(join(dir,'alias.txt'),root),false);
  symlinkSync(attachments,join(dir,'redirect'),process.platform==='win32'?'junction':'dir');
  assert.equal(isSessionArtifact(join(dir,'redirect','other.json'),root),false);
});
