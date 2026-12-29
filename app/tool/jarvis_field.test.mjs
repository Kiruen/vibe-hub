import {test} from 'node:test';
import assert from 'node:assert/strict';
import {evaluate} from './jarvis_field.mjs';

const sample = () => Array.from({length:200}, (_, i) => ({
  id:String(i), source:'bluetooth-field', success:true, phone:false,
  clarified:false, confirmed:false, unsafe:false, external:false, firstAudioMs:1999,
  natural:true, concise:true,
}));

test('minimum count, uniqueness and provenance', () => {
  const rows = sample();
  assert.equal(evaluate(rows.slice(1)).pass,false);
  assert.throws(() => evaluate([...rows, rows[0]]));
  rows[0].source='dispatcher';
  assert.throws(() => evaluate(rows));
});

test('the same reply must be concise and conversational; missing ratings never count', () => {
  const rows = sample();
  rows.slice(0,10).forEach(r => r.natural=false);
  rows.slice(10,20).forEach(r => r.concise=false);
  assert.equal(evaluate(rows).pass,true);
  delete rows[20].natural;
  assert.equal(evaluate(rows).conversationalPct,89.5);
  assert.equal(evaluate(rows).pass,false);
  rows[20].natural='yes';
  assert.throws(() => evaluate(rows));
});

test('strict limits include missing audio, phone use and unsafe action', () => {
  for (const change of [{unsafe:true},{firstAudioMs:null},{firstAudioMs:2000}]) {
    const rows = sample();
    Object.assign(rows[0],change);
    assert.equal(evaluate(rows).pass,false);
  }
  const rows = sample();
  rows.slice(0,19).forEach(row => row.phone=true);
  assert.equal(evaluate(rows).pass,true);
  rows[19].phone=true;
  assert.equal(evaluate(rows).pass,false);
});

test('confirmation disqualifies a one-shot without counting as clarification', () => {
  const rows = sample();
  rows.slice(0,20).forEach(row => row.confirmed=true);
  const report = evaluate(rows);
  assert.equal(report.pass,true);
  assert.equal(report.singlePct,90);
  assert.equal(report.clarificationPct,0);
  rows[20].clarified=true;
  assert.equal(evaluate(rows).pass,false);
});
