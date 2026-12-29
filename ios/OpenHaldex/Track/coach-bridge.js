// Between the app and coach.js: takes the runs as JSON text, gives back only what
// the Track page shows, as JSON text. coach.js itself is the same file as in
// RaceChronoTelemetryComp/coach; change it there and copy it here.
globalThis.coachReport = function (runsJson, focusId) {
  const runs = JSON.parse(runsJson);
  for (const r of runs) r.canLag = Coach.alignCan(r);
  const res = Coach.analyze(runs, focusId);
  if (!res) return JSON.stringify({ error: 'This run has too few GPS samples to compare.' });
  if (res.error) return JSON.stringify({ error: res.error });
  const on = res.on.get(focusId), step = Math.max(1, Math.round(on.x.length / 300));
  const pick = a => a.filter((_, i) => i % step === 0).map(v => +v.toFixed(2));
  // Against the best other run, all along the course.
  const other = res.pool.filter(r => r.id !== focusId).sort((a, b) => a.time - b.time)[0], onOther = other && res.on.get(other.id);
  const r2 = v => v == null || !Number.isFinite(v) ? null : +v.toFixed(2);
  return JSON.stringify({
    time: res.focus.time, best: res.fastest.time, isBest: res.fastest.id === focusId, ideal: +res.ideal.toFixed(3),
    score: res.score, compared: res.pool.length, warnings: res.warnings, canLag: r2(res.focus.canLag),
    plan: res.plan.map(p => ({ corner: p.sec, loss: r2(p.loss), ...Coach.advice(p, res) })),
    sections: res.sections.map(s => ({
      n: s.n, turn: s.turn, loss: s.d ? r2(s.d.time) : null, slowest: s.me ? r2(s.me.vMin) : null, bestSlowest: r2(s.best.vMin),
      isBest: s.isBest, x: r2(on.x[s.me ? s.me.sMin : Math.round((s.a + s.b) / 2)]), y: r2(on.y[s.me ? s.me.sMin : Math.round((s.a + s.b) / 2)]),
      from: Math.floor(s.a / step), to: Math.ceil(s.b / step), at: r2(on.t[s.a]),
      // The best go at this section and when it began in that run, to show the two videos together.
      bestRun: s.bestRun, bestAt: r2(res.on.get(s.bestRun).t[s.a]),
      mid: s.me ? r2(on.t[s.me.sMin]) : null, end: r2(on.t[Math.min(s.b, on.t.length - 1)]),
      bestMid: r2(res.on.get(s.bestRun).t[s.best.sMin]), bestEnd: r2(res.on.get(s.bestRun).t[Math.min(s.b, on.t.length - 1)]),
    })),
    path: { x: pick(on.x), y: pick(on.y), lat: res.ref.o.lat, lon: res.ref.o.lon },
    delta: onOther ? { run: other.id, t: pick(on.t), d: pick(on.t.map((v, i) => v - onOther.t[i])) } : null,
    cuePlan: res.first ? null : {
      lat: res.ref.o.lat, lon: res.ref.o.lon, x: res.ref.x.map(r2), y: res.ref.y.map(r2),
      t: on.t.map(v => +v.toFixed(3)), v: on.v.map(r2), cues: cuesFor(res, focusId),
    },
  });
};

// At most three cues for the next run: where this run lost the most time to the
// best go at a section, if there is one thing to do with a pedal at one spot.
// Distances are metres along res.ref, which has a point every metre.
function cuesFor(res, focusId) {
  const on = res.on.get(focusId), found = new Map();
  if (res.first) return [];
  for (const s of res.sections) {
    if (!s.d || s.d.time < 0.1) continue;
    // A slow way in is made at the exit of the section before.
    const r = s.blame ? res.sections[s.blame - 1] : s, kind = s.blame ? 'exit' : s.d.kind;
    const c = r.me && cueOf(r, kind, res.on.get(r.bestRun));
    if (!c) continue;
    const old = found.get(r.n), loss = s.d.time + (old ? old.loss : 0);
    if (!old || s.d.time > old.own) found.set(r.n, { ...c, corner: r.n, loss, own: s.d.time, why: Coach.advice({ sec: s.blame ? s.n : r.n, kind: s.d.kind }, res).why });
    else old.loss = loss;
  }
  const out = [];
  for (const c of [...found.values()].sort((a, b) => b.loss - a.loss)) {
    // Two cues close together are one too many. In the first two seconds there is the launch.
    if (out.length < 3 && on.t[c.at] > 2 && out.every(o => Math.abs(on.t[o.at] - on.t[c.at]) > 2.5)) out.push(c);
  }
  return out.map(({ own, loss, ...c }) => ({ ...c, loss: +loss.toFixed(2) })).sort((a, b) => a.at - b.at);
}
function cueOf(r, kind, best) {
  const b = r.best, m = r.me;
  // Braked too late or came in too fast: where the best go braked.
  if (kind === 'hot' && b.brake != null) return { action: 'brake', at: b.brake };
  // Braked too early: from there until where the best go braked, but never more than 15 m.
  if (kind === 'early') return { action: 'wait', at: m.brake, until: Math.min(b.brake, m.brake + 15) };
  if (kind === 'slow' && m.brake != null) {
    let i = b.sMin;
    while (i > r.a && best.ax[i] > -0.2) i--;
    // The best go hardly braked: right after the brake went on.
    return { action: 'release', at: Math.max(i > r.a ? i : m.brake, m.brake) };
  }
  if (kind === 'exit' && b.power != null && m.power != null && m.power - b.power > 2) return { action: 'gas', at: b.power };
  return null;  // Nothing a tone could say: it stays on the page.
}
