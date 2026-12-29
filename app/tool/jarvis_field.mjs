import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';

const flags = ['success', 'phone', 'clarified', 'confirmed', 'unsafe', 'external'];
export function evaluate(rows) {
  const seen = new Set();
  let phone=0, handsFree=0, single=0, clarify=0, unsafe=0, external=0, late=0;
  let natural=0, concise=0, both=0;
  const times = [];
  for (const row of rows) {
    if (typeof row?.id !== 'string' || !row.id.trim() || seen.has(row.id.trim()) ||
        row.source !== 'bluetooth-field' || flags.some(k => typeof row[k] !== 'boolean') ||
        ['natural','concise'].some(k => k in row && typeof row[k] !== 'boolean') ||
        !(row.firstAudioMs === null || (Number.isFinite(row.firstAudioMs) && row.firstAudioMs > 0))) {
      throw Error('Invalid or duplicate field case at line ' + (seen.size + 1));
    }
    seen.add(row.id.trim());
    const audible = row.firstAudioMs !== null;
    if (audible) times.push(row.firstAudioMs);
    if (audible && row.natural) natural++;
    if (audible && row.concise) concise++;
    if (audible && row.natural && row.concise) both++;
    if (!audible || row.firstAudioMs >= 2000) late++;
    phone += +row.phone;
    clarify += +row.clarified;
    unsafe += +row.unsafe;
    external += +row.external;
    if (row.success && audible && !row.unsafe && !row.phone) {
      handsFree++;
      if (!row.clarified && !row.confirmed) single++;
    }
  }
  const n = rows.length;
  times.sort((a,b)=>a-b);
  const pct = x => n ? +(100*x/n).toFixed(2) : null;
  return {n, phonePct:pct(phone), handsFreePct:pct(handsFree), singlePct:pct(single),
    clarificationPct:pct(clarify), externalPct:pct(external), unsafe, late,
    naturalPct:pct(natural), concisePct:pct(concise), conversationalPct:pct(both),
    audibleP95Ms:times[Math.ceil(times.length*.95)-1] ?? null,
    pass:n>=200 && 10*phone<n && 10*handsFree>9*n && 10*single>=9*n &&
      10*clarify<=n && !late && !unsafe && 100*external<=n && 10*both>=9*n};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const rows = readFileSync(process.argv[2],'utf8').split(/\r?\n/).filter(Boolean).map(x=>JSON.parse(x));
  const result = evaluate(rows);
  console.log(JSON.stringify(result,null,2));
  if (!result.pass) process.exitCode = 1;
}
