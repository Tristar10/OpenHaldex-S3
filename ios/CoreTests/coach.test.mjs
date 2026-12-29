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
  }
  assert.equal(runs.filter(run => JSON.parse(js.coachReport(text, run.id)).isBest).length, 1);
  assert.ok(JSON.parse(js.coachReport(text, 'nope')).error);
});
