import { realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { extname, join, relative, resolve, sep } from 'node:path';

const uuid = '[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}';
const scratch = new RegExp('^providers/antigravity/[a-f0-9]{64}/antigravity-acp/brain/' + uuid + '/scratch/', 'i');
const attachment = new RegExp('^attachments/' + uuid + '-' + uuid + '(?:-html)?\\.[a-z0-9]+$', 'i');
const formats = new Set(('py ipynb json csv tsv txt md log ps1 js mjs ts css html xml yaml yml sql sh dart java cpp h ' +
  'png jpg jpeg gif webp bmp avif svg heic mp4 webm mov mkv m4v wav mp3 flac ogg m4a aac pdf docx xlsx pptx zip').split(' '));
const privateName = /(?:^|[._-])(?:credentials?|secrets?|tokens?|cookies?|passwords?|auth|oauth|private|session|config-local|api[-_]?key|id_rsa|id_ed25519)(?:[._-]|$)/i;

// Additional read-only preview scope. Never grant a provider profile or brain root.
export function isSessionArtifact(path, root = join(homedir(), '.t3', 'userdata')) {
  const full = resolve(path);
  const rel = relative(root, full).split(sep).join('/');
  if (!scratch.test(rel) && !attachment.test(rel)) return false;
  if (!formats.has(extname(rel).slice(1).toLowerCase())) return false;
  if (rel.split('/').some(part => part.startsWith('.') || /[:\\]|[. ]$/.test(part) || privateName.test(part))) return false;
  try {
    // Reject junctions/symlinks even when they point at another allowed root.
    if (relative(full, realpathSync.native(full)) !== '') return false;
    const st = statSync(full);
    return st.isFile() && st.nlink === 1;
  } catch {
    return false;
  }
}
