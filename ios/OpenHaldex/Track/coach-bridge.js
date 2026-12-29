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
  const r2 = v => v == null || !Number.isFinite(v) ? null : +v.toFixed(2);
  return JSON.stringify({
    time: res.focus.time, best: res.fastest.time, isBest: res.fastest.id === focusId, ideal: +res.ideal.toFixed(3),
    score: res.score, compared: res.pool.length, warnings: res.warnings, canLag: r2(res.focus.canLag),
    plan: res.plan.map(p => ({ corner: p.sec, loss: r2(p.loss), ...Coach.advice(p, res) })),
    sections: res.sections.map(s => ({
      n: s.n, turn: s.turn, loss: s.d ? r2(s.d.time) : null, slowest: s.me ? r2(s.me.vMin) : null, bestSlowest: r2(s.best.vMin),
      isBest: s.isBest, x: r2(on.x[s.me ? s.me.sMin : Math.round((s.a + s.b) / 2)]), y: r2(on.y[s.me ? s.me.sMin : Math.round((s.a + s.b) / 2)]),
      from: Math.floor(s.a / step), to: Math.ceil(s.b / step), at: r2(on.t[s.a]),
    })),
    path: { x: pick(on.x), y: pick(on.y), lat: res.ref.o.lat, lon: res.ref.o.lon },
  });
};
