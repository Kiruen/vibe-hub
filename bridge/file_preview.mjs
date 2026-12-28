import { closeSync, existsSync, openSync, readSync, realpathSync, statSync } from 'node:fs';
import { basename, extname } from 'node:path';
import { guessMime } from './presentation.mjs';

export const VIDEO_EXTS = new Set([
  '.mp4', '.m4v', '.mov', '.webm', '.mkv', '.avi', '.3gp', '.flv', '.ts',
  '.mts', '.m2ts', '.wmv', '.ogv', '.asf', '.rm', '.rmvb',
]);

export const AUDIO_EXTS = new Set([
  '.mp3', '.wav', '.m4a', '.aac', '.ogg', '.opus', '.flac', '.wma', '.amr',
  '.oga', '.aiff', '.aif', '.mid', '.midi', '.mka',
]);

export const IMAGE_EXTS = new Set([
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.ico', '.heic', '.heif',
  '.avif', '.tif', '.tiff',
]);

export const SVG_EXTS = new Set(['.svg']);
export const PDF_EXTS = new Set(['.pdf']);
export const HTML_EXTS = new Set(['.html', '.htm']);
export const MARKDOWN_EXTS = new Set(['.md', '.markdown', '.mdx']);

export const DATA_EXTS = new Set([
  '.json', '.jsonl', '.json5', '.yaml', '.yml', '.toml', '.xml', '.csv',
  '.tsv', '.ini', '.env', '.conf', '.cfg', '.properties', '.plist',
]);

export const CODE_EXTS = new Set([
  '.dart', '.js', '.mjs', '.cjs', '.jsx', '.ts', '.tsx', '.py', '.pyw',
  '.go', '.rs', '.java', '.kt', '.kts', '.c', '.h', '.cc', '.cpp', '.cxx',
  '.hpp', '.hh', '.cs', '.rb', '.php', '.sh', '.bash', '.zsh', '.fish',
  '.ps1', '.psm1', '.bat', '.cmd', '.sql', '.css', '.scss', '.sass', '.less',
  '.vue', '.svelte', '.astro', '.gradle', '.swift', '.m', '.mm', '.r',
  '.lua', '.pl', '.proto', '.graphql', '.gql', '.tf', '.hcl', '.dockerfile',
  '.makefile', '.cmake', '.diff', '.patch',
]);

export const TEXT_EXTS = new Set([
  '.txt', '.log', '.out', '.err', '.csv', '.tsv', '.rst', '.adoc', '.tex',
  '.gitignore', '.gitattributes', '.editorconfig', '.npmrc', '.license',
]);

export const BINARY_EXTS = new Set([
  '.zip', '.tar', '.gz', '.tgz', '.bz2', '.xz', '.7z', '.rar', '.zst',
  '.exe', '.dll', '.so', '.dylib', '.apk', '.aab', '.msi', '.dmg', '.deb',
  '.rpm', '.bin', '.wasm', '.pyc', '.pyo', '.class', '.o', '.a', '.lib',
  '.obj', '.pdb', '.iso', '.img', '.db', '.sqlite', '.sqlite3', '.wal',
  '.shm', '.parquet', '.feather', '.npy', '.npz', '.pkl', '.pickle',
  '.pt', '.pth', '.onnx', '.safetensors', '.gguf',
  '.ttf', '.otf', '.woff', '.woff2', '.eot',
  '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.odt', '.ods', '.odp',
  '.psd', '.ai', '.sketch', '.fig', '.blend', '.stl', '.3mf', '.step',
]);

// Extensions where `.ts` is ambiguous: TypeScript source vs MPEG-TS video.
// When sniffing content, we distinguish them accurately.
const AMBIGUOUS_TS_EXT = '.ts';

export function normalizeLocalFilePath(rawPath) {
  let s = String(rawPath || '').trim();
  if (!s) return '';
  if (/^file:\/\/\//i.test(s)) {
    const rest = s.slice(8);
    // Windows drive path: file:///C:/foo -> C:/foo
    if (/^[A-Za-z]:/.test(rest)) {
      s = rest;
    } else {
      // POSIX absolute path: file:///home/user/foo -> /home/user/foo
      s = '/' + rest;
    }
  } else if (/^file:\/\//i.test(s)) {
    const rest = s.slice(7);
    if (rest.startsWith('/')) {
      s = rest;
    } else {
      // UNC path: file://server/share/... -> //server/share/...
      s = '//' + rest;
    }
  }
  s = s.replace(/#L\d+(?:-L?\d+)?$/i, '');
  s = s.replace(/:(\d+)(?::(\d+))?$/, '');
  try {
    s = decodeURIComponent(s);
  } catch {
    // Keep raw string if malformed percent-encoding
  }
  return s.trim();
}

export function classifyFileKind(filePath) {
  const name = basename(filePath || '').toLowerCase();
  const ext = extname(name).toLowerCase();

  // Special extensionless files that are plain text/code
  if (!ext) {
    if (/^(dockerfile|makefile|gemfile|rakefile|procfile|readme|license|changelog|authors|codeowners|\.gitignore|\.env|\.editorconfig)$/.test(name)) {
      return CODE_EXTS.has(`.${name}`) ? 'code' : 'text';
    }
  }

  if (ext === AMBIGUOUS_TS_EXT) return 'code'; // refined by sniffing in inspect/resolve
  if (VIDEO_EXTS.has(ext)) return 'video';
  if (AUDIO_EXTS.has(ext)) return 'audio';
  if (SVG_EXTS.has(ext)) return 'svg';
  if (IMAGE_EXTS.has(ext)) return 'image';
  if (PDF_EXTS.has(ext)) return 'pdf';
  if (HTML_EXTS.has(ext)) return 'html';
  if (MARKDOWN_EXTS.has(ext)) return 'markdown';
  if (DATA_EXTS.has(ext)) return 'data';
  if (CODE_EXTS.has(ext)) return 'code';
  if (TEXT_EXTS.has(ext)) return 'text';
  if (BINARY_EXTS.has(ext)) return 'binary';
  return 'unknown';
}

/**
 * Checks whether a buffer looks like binary data.
 * Allows UTF-8 text (including CJK/emoji) and standard whitespace controls.
 */
export function isBufferBinary(buf) {
  if (!buf || buf.length === 0) return false;
  const sampleLen = Math.min(buf.length, 8192);
  let controlCount = 0;
  for (let i = 0; i < sampleLen; i++) {
    const b = buf[i];
    if (b === 0) return true; // NUL byte is a definitive binary marker
    // Control chars except TAB(9), LF(10), VT(11), FF(12), CR(13), ESC(27)
    if (b < 0x20 && b !== 9 && b !== 10 && b !== 11 && b !== 12 && b !== 13 && b !== 27) {
      controlCount++;
    }
  }
  return controlCount / sampleLen > 0.15;
}

function readHeadBytes(filePath, count = 8192) {
  const fd = openSync(filePath, 'r');
  try {
    const buf = Buffer.allocUnsafe(count);
    const bytesRead = readSync(fd, buf, 0, count, 0);
    return buf.subarray(0, bytesRead);
  } finally {
    closeSync(fd);
  }
}

export function resolvePreviewFile(rawPath) {
  const normalized = normalizeLocalFilePath(rawPath);
  if (!normalized || !existsSync(normalized)) {
    throw new Error('主机上未找到该文件');
  }
  const realPath = realpathSync(normalized);
  const st = statSync(realPath);
  if (!st.isFile()) {
    throw new Error('目标不是文件');
  }
  const name = basename(normalized);
  const ext = extname(name).toLowerCase();
  let kind = classifyFileKind(normalized);
  let mime = guessMime(normalized);

  if (ext === AMBIGUOUS_TS_EXT) {
    try {
      const head = readHeadBytes(realPath, 564);
      // MPEG-TS sync byte 0x47 repeats every 188 bytes
      const isMpegTs = head.length >= 377 && head[0] === 0x47 && head[188] === 0x47 && head[376] === 0x47;
      if (isMpegTs) {
        kind = 'video';
        mime = 'video/mp2t';
      } else {
        kind = 'code';
        mime = 'text/typescript; charset=utf-8';
      }
    } catch {
      kind = 'code';
    }
  }

  return { realPath, normalized, name, ext, kind, mime, st };
}

export function inspectFileForPreview(rawPath, { maxTextBytes = 256 * 1024 } = {}) {
  const { realPath, normalized, name, ext, mime, st } = resolvePreviewFile(rawPath);
  let { kind } = resolvePreviewFileKindOnly(realPath, normalized);

  const meta = {
    name,
    path: normalized,
    ext,
    mime,
    kind,
    size: st.size,
    mtimeMs: Math.round(st.mtimeMs),
    isBinary: false,
    truncated: false,
    content: '',
  };

  // Never dump binary/media/document bytes as UTF-8 text.
  if (kind === 'video' || kind === 'audio' || kind === 'image' || kind === 'pdf' || kind === 'binary') {
    meta.isBinary = true;
    return meta;
  }

  // For text-like, svg, html, markdown, code, data, or unknown: sniff first bytes safely.
  const readLen = Math.min(st.size, maxTextBytes);
  const fd = openSync(realPath, 'r');
  let buf;
  try {
    buf = Buffer.allocUnsafe(readLen);
    let offset = 0;
    while (offset < readLen) {
      const n = readSync(fd, buf, offset, readLen - offset, offset);
      if (n <= 0) break;
      offset += n;
    }
    buf = buf.subarray(0, offset);
  } finally {
    closeSync(fd);
  }

  if (isBufferBinary(buf)) {
    meta.kind = 'binary';
    meta.isBinary = true;
    meta.content = '';
    return meta;
  }

  if (kind === 'unknown') {
    meta.kind = 'text';
  }
  meta.truncated = st.size > maxTextBytes;
  meta.content = buf.toString('utf8');
  return meta;
}

function resolvePreviewFileKindOnly(realPath, normalized) {
  const ext = extname(normalized).toLowerCase();
  let kind = classifyFileKind(normalized);
  if (ext === AMBIGUOUS_TS_EXT) {
    try {
      const head = readHeadBytes(realPath, 564);
      if (head.length >= 377 && head[0] === 0x47 && head[188] === 0x47 && head[376] === 0x47) {
        kind = 'video';
      }
    } catch {
      // ignore
    }
  }
  return { kind };
}

export function readFileChunk(rawPath, { offset = 0, length = 512 * 1024 } = {}) {
  const { realPath, normalized, name, ext, kind, mime, st } = resolvePreviewFile(rawPath);
  const safeOffset = Math.max(0, Math.min(st.size, Math.floor(Number(offset) || 0)));
  const maxChunk = 2 * 1024 * 1024;
  const safeLength = Math.max(1, Math.min(maxChunk, Math.floor(Number(length) || 512 * 1024)));
  const toRead = Math.max(0, Math.min(safeLength, st.size - safeOffset));

  let data = Buffer.alloc(0);
  if (toRead > 0) {
    const fd = openSync(realPath, 'r');
    try {
      const buf = Buffer.allocUnsafe(toRead);
      let readTotal = 0;
      while (readTotal < toRead) {
        const n = readSync(fd, buf, readTotal, toRead - readTotal, safeOffset + readTotal);
        if (n <= 0) break;
        readTotal += n;
      }
      data = buf.subarray(0, readTotal);
    } finally {
      closeSync(fd);
    }
  }

  return {
    name,
    path: normalized,
    ext,
    kind,
    mime,
    size: st.size,
    offset: safeOffset,
    length: data.length,
    eof: safeOffset + data.length >= st.size,
    dataBase64: data.toString('base64'),
  };
}

/**
 * Parses a single HTTP `Range: bytes=start-end` header.
 * Returns null if no Range header, 'invalid' if unsatisfiable/malformed,
 * or `{ start, end }` (inclusive) if valid.
 */
export function parseByteRange(rangeHeader, totalSize) {
  if (!rangeHeader || typeof rangeHeader !== 'string') return null;
  if (!Number.isFinite(totalSize) || totalSize <= 0) return 'invalid';
  const m = /^bytes=(\d*)-(\d*)$/i.exec(rangeHeader.trim());
  if (!m) return 'invalid';
  const startStr = m[1];
  const endStr = m[2];
  if (startStr === '' && endStr === '') return 'invalid';

  let start;
  let end;
  if (startStr === '') {
    // Suffix range: bytes=-500
    const suffix = Number(endStr);
    if (!Number.isFinite(suffix) || suffix <= 0) return 'invalid';
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number(startStr);
    if (!Number.isFinite(start) || start < 0 || start >= totalSize) return 'invalid';
    if (endStr === '') {
      end = totalSize - 1;
    } else {
      end = Number(endStr);
      if (!Number.isFinite(end) || end < start) return 'invalid';
      end = Math.min(end, totalSize - 1);
    }
  }
  return { start, end };
}
