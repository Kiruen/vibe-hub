import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  classifyFileKind,
  inspectFileForPreview,
  isBufferBinary,
  normalizeLocalFilePath,
  parseByteRange,
  readFileChunk,
} from '../file_preview.mjs';
import { guessMime } from '../presentation.mjs';

test('normalizeLocalFilePath handles file:// URLs, line anchors, and percent encoding', () => {
  assert.equal(normalizeLocalFilePath('file:///C:/tmp/a%20b.mp4#L10-L20'), 'C:/tmp/a b.mp4');
  assert.equal(normalizeLocalFilePath('file:///home/user/demo.py:42:7'), '/home/user/demo.py');
  assert.equal(normalizeLocalFilePath('C:\\Projects\\Capable\\wakeup_0341_summary.mp4'), 'C:\\Projects\\Capable\\wakeup_0341_summary.mp4');
  assert.equal(normalizeLocalFilePath('file://server/share/video.mov'), '//server/share/video.mov');
});

test('classifyFileKind recognizes multimedia, docs, code, data, and binary formats', () => {
  assert.equal(classifyFileKind('a.mp4'), 'video');
  assert.equal(classifyFileKind('b.MOV'), 'video');
  assert.equal(classifyFileKind('c.webm'), 'video');
  assert.equal(classifyFileKind('d.mp3'), 'audio');
  assert.equal(classifyFileKind('e.opus'), 'audio');
  assert.equal(classifyFileKind('f.flac'), 'audio');
  assert.equal(classifyFileKind('g.png'), 'image');
  assert.equal(classifyFileKind('h.webp'), 'image');
  assert.equal(classifyFileKind('i.svg'), 'svg');
  assert.equal(classifyFileKind('j.pdf'), 'pdf');
  assert.equal(classifyFileKind('k.html'), 'html');
  assert.equal(classifyFileKind('l.md'), 'markdown');
  assert.equal(classifyFileKind('m.json'), 'data');
  assert.equal(classifyFileKind('n.dart'), 'code');
  assert.equal(classifyFileKind('o.txt'), 'text');
  assert.equal(classifyFileKind('p.zip'), 'binary');
  assert.equal(classifyFileKind('q.apk'), 'binary');
});

test('guessMime returns accurate MIME types for media and text', () => {
  assert.equal(guessMime('clip.mp4'), 'video/mp4');
  assert.equal(guessMime('voice.mp3'), 'audio/mpeg');
  assert.equal(guessMime('voice.opus'), 'audio/opus');
  assert.equal(guessMime('vector.svg'), 'image/svg+xml');
  assert.equal(guessMime('doc.pdf'), 'application/pdf');
  assert.equal(guessMime('page.html'), 'text/html; charset=utf-8');
});

test('isBufferBinary detects NUL/control bytes while allowing UTF-8 CJK text', () => {
  assert.equal(isBufferBinary(Buffer.from('你好世界\nhello\tworld', 'utf8')), false);
  assert.equal(isBufferBinary(Buffer.from([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])), true);
});

test('inspectFileForPreview never leaks binary bytes for mp4 or unknown binary files', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vh-preview-'));
  try {
    const mp4 = join(dir, 'wakeup_0341_summary.mp4');
    writeFileSync(mp4, Buffer.from([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]));
    const mp4Meta = inspectFileForPreview(mp4);
    assert.equal(mp4Meta.kind, 'video');
    assert.equal(mp4Meta.mime, 'video/mp4');
    assert.equal(mp4Meta.isBinary, true);
    assert.equal(mp4Meta.content, '');

    const unknownBin = join(dir, 'mystery.dat');
    writeFileSync(unknownBin, Buffer.from([0xde, 0xad, 0xbe, 0xef, 0x00, 0x01, 0x02]));
    const binMeta = inspectFileForPreview(unknownBin);
    assert.equal(binMeta.kind, 'binary');
    assert.equal(binMeta.isBinary, true);
    assert.equal(binMeta.content, '');

    const md = join(dir, 'note.md');
    writeFileSync(md, '# 标题\n正文内容', 'utf8');
    const mdMeta = inspectFileForPreview(md);
    assert.equal(mdMeta.kind, 'markdown');
    assert.equal(mdMeta.isBinary, false);
    assert.equal(mdMeta.content, '# 标题\n正文内容');

    const chunk1 = readFileChunk(mp4, { offset: 0, length: 5 });
    assert.equal(chunk1.eof, false);
    assert.equal(chunk1.length, 5);
    assert.equal(Buffer.from(chunk1.dataBase64, 'base64').length, 5);

    const chunk2 = readFileChunk(mp4, { offset: 5, length: 50 });
    assert.equal(chunk2.eof, true);
    assert.equal(chunk2.length, 7);

    // Ambiguous .ts: TypeScript vs MPEG-TS
    const tsCode = join(dir, 'index.ts');
    writeFileSync(tsCode, 'export const hello: string = "world";\n', 'utf8');
    assert.equal(inspectFileForPreview(tsCode).kind, 'code');

    const mpegTs = join(dir, 'stream.ts');
    const packets = Buffer.alloc(188 * 3, 0xff);
    packets[0] = 0x47;
    packets[188] = 0x47;
    packets[376] = 0x47;
    writeFileSync(mpegTs, packets);
    assert.equal(inspectFileForPreview(mpegTs).kind, 'video');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('parseByteRange handles standard, open-ended, suffix, and invalid ranges', () => {
  assert.equal(parseByteRange(undefined, 100), null);
  assert.deepEqual(parseByteRange('bytes=0-9', 100), { start: 0, end: 9 });
  assert.deepEqual(parseByteRange('bytes=50-', 100), { start: 50, end: 99 });
  assert.deepEqual(parseByteRange('bytes=-10', 100), { start: 90, end: 99 });
  assert.deepEqual(parseByteRange('bytes=0-9999', 100), { start: 0, end: 99 });
  assert.equal(parseByteRange('bytes=100-120', 100), 'invalid');
  assert.equal(parseByteRange('bytes=20-10', 100), 'invalid');
  assert.equal(parseByteRange('bytes=-', 100), 'invalid');
});
