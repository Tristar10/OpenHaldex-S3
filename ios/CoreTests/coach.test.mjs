// The coach as the app runs it: coach.js and coach-bridge.js in a bare JavaScript
// context, fed with the example runs that `swift test` writes.
//   TRACK_OUT=/tmp/track swift test && TRACK_OUT=/tmp/track node --test coach.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

test('example runs give a report the app can show', () => {
  const js = vm.createContext({});
  for (const f of ['coach.js', 'coach-bridge.js']) vm.runInContext(fs.readFileSync(new URL('../OpenHaldex/Track/' + f, import.meta.url), 'utf8'), js);
  const text = fs.readFileSync(process.env.TRACK_OUT + '/example.json', 'utf8'), runs = JSON.parse(text);
  for (const run of runs) {
    const r = JSON.parse(js.coachReport(text, run.id));
    assert.equal(r.error, undefined);
    assert.equal(r.time, run.time);
    assert.equal(r.compared, 3);
    assert.ok(r.score > 0 && r.score <= 100);
    assert.ok(r.plan[0].title && r.plan[0].why && r.plan[0].how && r.plan[0].loss >= 0.06);
    assert.equal(r.path.x.length, r.path.y.length);
    for (const s of r.sections) assert.ok(s.from < s.to && s.to <= r.path.x.length && Number.isFinite(s.x) && s.at >= 0 && s.at < run.time && typeof s.isBest === 'boolean');
    for (const s of r.sections) assert.ok(runs.some(q => q.id === s.bestRun) && s.bestAt >= 0 && (!s.isBest || s.bestAt === s.at));
    for (const s of r.sections) assert.ok(s.at <= s.mid && s.mid <= s.end && s.bestAt <= s.bestMid && s.bestMid <= s.bestEnd);
    if (process.env.TRACK_OUT) fs.writeFileSync(`${process.env.TRACK_OUT}/${run.id}.report.json`, JSON.stringify(r));
    const d = r.delta, other = runs.find(q => q.id === d.run);
    assert.ok(d.run !== run.id && d.t.length === d.d.length && d.d.every(Number.isFinite));
    assert.ok(Math.abs(d.d.at(-1) - (run.time - other.time)) < 0.1, `${d.d.at(-1)} ${run.time - other.time}`);
  }
  assert.equal(runs.filter(run => JSON.parse(js.coachReport(text, run.id)).isBest).length, 1);
  assert.ok(JSON.parse(js.coachReport(text, 'nope')).error);
});

test('cues for the next run', () => {
  const js = vm.createContext({});
  for (const f of ['coach.js', 'coach-bridge.js']) vm.runInContext(fs.readFileSync(new URL('../OpenHaldex/Track/' + f, import.meta.url), 'utf8'), js);
  // CUE_RUNS: other runs in the same form, to print what they would give.
  const text = fs.readFileSync(process.env.CUE_RUNS || process.env.TRACK_OUT + '/example.json', 'utf8'), runs = JSON.parse(text);
  let any = 0;
  for (const run of runs) {
    const r = JSON.parse(js.coachReport(text, run.id)), p = r.cuePlan;
    assert.ok(p.x.length === p.y.length && p.x.length === p.t.length && p.x.length === p.v.length);
    assert.ok(p.cues.length <= 3);
    p.cues.forEach((c, i) => {
      assert.ok(['brake', 'wait', 'release', 'gas'].includes(c.action) && Number.isInteger(c.at) && c.at > 0 && c.at < p.x.length && c.loss >= 0.1 && c.why);
      assert.equal(c.action === 'wait', c.until > c.at && c.until <= c.at + 15);
      if (i) assert.ok(p.t[c.at] - p.t[p.cues[i - 1].at] > 2.5);
    });
    any += p.cues.length;
    if (process.env.CUE_RUNS) console.log(run.id, run.time, r.isBest, p.cues.map(c => `corner ${c.corner} ${c.action} ${c.at}m${c.until ? '-' + c.until : ''} -${c.loss}s: ${c.why}`), r.plan.map(q => `${q.corner} ${q.title} ${q.loss}`));
    if (process.env.CUE_OUT) fs.writeFileSync(`${process.env.CUE_OUT}/${run.id}.cues.json`, JSON.stringify(p));
  }
  assert.ok(any > 0);
  assert.equal(JSON.parse(js.coachReport(JSON.stringify([runs[0]]), runs[0].id)).cuePlan, null);
});

test('the CSV of a run reads back with every channel the coach uses', () => {
  const js = vm.createContext({});
  vm.runInContext(fs.readFileSync(new URL('../OpenHaldex/Track/coach.js', import.meta.url), 'utf8'), js);
  const { runs } = js.Coach.parseCsv(fs.readFileSync(process.env.TRACK_OUT + '/table.csv', 'utf8'));
  assert.equal(runs.length, 1);
  assert.equal(runs[0].time, 44.333);
  for (const k of ['lat', 'lon', 'v', 'ax', 'ay', ...Object.keys(js.Coach.CHANNELS)]) assert.ok(runs[0].ch[k] || k === 'brk', k);
});
