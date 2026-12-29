// Autocross run analysis: RaceChrono CSV v3 in, ranked "what to change next run" out.
// Plain script, no dependencies: the page loads it with <script>, node tests import it.
{
const HZ = 20, R_EARTH = 6371000;
const rad = d => d * Math.PI / 180;
const mean = a => a.length ? a.reduce((x, y) => x + y, 0) / a.length : NaN;
const median = a => quantile(a, 0.5);
function quantile(a, q) {
  const s = a.filter(Number.isFinite).sort((x, y) => x - y);
  if (!s.length) return NaN;
  const i = (s.length - 1) * q, lo = Math.floor(i);
  return s[lo] + (s[Math.min(lo + 1, s.length - 1)] - s[lo]) * (i - lo);
}
function smooth(a, half) {
  return a.map((_, i) => mean(a.slice(Math.max(0, i - half), i + half + 1)));
}
// Linear interpolation of y(x) at each q; x must be non-decreasing.
function interp(q, x, y) {
  let j = 0;
  return q.map(v => {
    while (j < x.length - 2 && x[j + 1] < v) j++;
    while (j > 0 && x[j] > v) j--;
    if (v <= x[0]) return y[0];
    if (v >= x[x.length - 1]) return y[y.length - 1];
    const d = x[j + 1] - x[j];
    return d > 0 ? y[j] + (y[j + 1] - y[j]) * (v - x[j]) / d : y[j + 1];
  });
}

// ---------- CSV ----------

const CHANNELS = {
  thr:   { label: 'Accelerator', re: /accel(erator)?[ _]?(pos|pedal)|accelerator|throttle|pedal/ },
  brk:   { label: 'Brake', re: /brake(?!.*temp)/ },
  steer: { label: 'Steering angle', re: /steer/ },
  can_v: { label: 'Vehicle speed (CAN)', re: /^(vehicle_|obd_|can_)?speed$|vehicle.?speed/ },
  rpm:   { label: 'Engine speed', re: /rpm|engine.?speed/ },
  abs:   { label: 'ABS active', re: /(^|_| )abs/ },
  lock:  { label: 'Haldex lock', re: /lock/ },
  wfl:   { label: 'Wheel speed FL', re: /wheel.*(fl|front.?left)/ },
  wfr:   { label: 'Wheel speed FR', re: /wheel.*(fr$|fr\b|front.?right)/ },
  wrl:   { label: 'Wheel speed RL', re: /wheel.*(rl|rear.?left)/ },
  wrr:   { label: 'Wheel speed RR', re: /wheel.*(rr|rear.?right)/ },
  cool:  { label: 'Coolant temp', re: /coolant/ },
  oil:   { label: 'Oil temp', re: /oil.*temp|temp.*oil/ },
};

function splitCsv(line) {
  const out = []; let cur = '', q = false;
  for (const c of line) {
    if (c === '"') q = !q;
    else if (c === ',' && !q) { out.push(cur); cur = ''; }
    else cur += c;
  }
  out.push(cur);
  return out;
}

/** Parse one RaceChrono CSV v3 export (one lap or a whole session) into runs.
 *  `mapping` is {channelKey: columnId}, for columns the name match misses. */
function parseCsv(text, fileName = '', mapping = {}) {
  const lines = text.replace(/^\uFEFF/, '').split(/\r?\n/);
  const h = lines.findIndex(l => l.startsWith('timestamp,') && l.includes('elapsed_time'));
  if (h < 0) throw new Error('Not a RaceChrono CSV v3 export. In RaceChrono pick Export, CSV, format 3.');
  const meta = {};
  for (const l of lines.slice(0, h)) { const c = splitCsv(l); if (c.length > 1) meta[c[0].toLowerCase()] = c.slice(1).join(','); }
  const names = splitCsv(lines[h]), units = splitCsv(lines[h + 1]), src = splitCsv(lines[h + 2]);
  const columns = names.map((n, i) => ({ i, name: n, unit: units[i] || '', src: src[i] || '', id: n + '|' + (src[i] || '') }));
  const pick = (n, kind) => columns.find(c => c.name === n && c.src.includes(kind));
  const cT = columns.find(c => c.name === 'timestamp'), cE = columns.find(c => c.name === 'elapsed_time');
  const cL = columns.find(c => c.name === 'lap_number');
  const base = {
    lat: pick('latitude', 'gps') || pick('latitude', ''), lon: pick('longitude', 'gps') || pick('longitude', ''),
    v: pick('speed', 'gps') || pick('speed', 'calc'), ax: pick('longitudinal_acc', 'calc'), ay: pick('lateral_acc', 'calc'),
    rate: pick('device_update_rate', 'gps'),
  };
  if (!base.lat || !base.lon || !base.v || !base.ax || !base.ay) throw new Error('This export has no GPS position, speed or acceleration columns.');
  const other = columns.filter(c => c.src && !/gps|calc/.test(c.src) && c.name !== 'device_update_rate');
  const can = {};
  for (const [k, d] of Object.entries(CHANNELS)) {
    const forced = other.find(c => c.id === mapping[k]);
    const hit = forced || other.find(c => d.re.test(c.name.toLowerCase()) && !Object.values(can).includes(c));
    if (hit) can[k] = hit;
  }
  const all = { ...base, ...can };

  // Rows of one lap share a lap_number; the lead-in and cool-down rows have none.
  const laps = new Map();
  for (const line of lines.slice(h + 3)) {
    if (!line) continue;
    const c = line.split(',');
    const lap = c[cL.i];
    if (lap === '' || lap === undefined) continue;
    if (!laps.has(lap)) laps.set(lap, []);
    laps.get(lap).push(c);
  }
  if (!laps.size) throw new Error('No timed laps in this file. Set start and finish lines on the track in RaceChrono, then export again.');

  const runs = [];
  for (const [lap, rows] of laps) {
    const t = [], keep = [];
    for (const r of rows) {
      const e = parseFloat(r[cE.i]);
      if (Number.isFinite(e) && (!t.length || e > t[t.length - 1])) { t.push(e); keep.push(r); }
    }
    const time = +(t[t.length - 1] - t[0]).toFixed(3);
    if (!(time > 10)) continue;
    const grid = Array.from({ length: Math.floor(time * HZ) + 1 }, (_, i) => t[0] + i / HZ);
    const ch = {};
    for (const [k, col] of Object.entries(all)) {
      const x = [], y = [];
      keep.forEach((r, i) => { const v = parseFloat(r[col.i]); if (Number.isFinite(v)) { x.push(t[i]); y.push(v); } });
      if (y.length > 1) ch[k] = interp(grid, x, y);
    }
    if (!ch.lat || !ch.v) continue;
    const rate = median(ch.rate || []);
    delete ch.rate;
    // A CAN channel that never moves is a message that isn't on this bus, not a reading.
    // ABS is the exception: all zeros is a real answer.
    for (const k of Object.keys(can)) if (ch[k] && k !== 'abs' && Math.max(...ch[k]) === Math.min(...ch[k])) delete ch[k];
    const run = {
      id: '', name: '', lap: +lap, time, rate, startMs: Math.round(parseFloat(keep[0][cT.i]) * 1000),
      track: meta['track name'] || '', file: fileName, cones: 0, skip: false, ch,
    };
    run.id = 'r' + run.startMs;
    run.gaps = findGaps(ch.v);
    run.canLag = alignCan(run);
    for (const k of Object.keys(ch)) {
      const digits = k === 'lat' || k === 'lon' ? 7 : 3;
      ch[k] = ch[k].map(v => +v.toFixed(digits));
    }
    runs.push(run);
  }
  if (!runs.length) throw new Error('No timed run longer than 10 seconds in this file.');
  return { runs, other: other.map(({ id, name, unit, src }) => ({ id, name, unit, src })), used: Object.fromEntries(Object.entries(can).map(([k, c]) => [k, c.id])) };
}

// When the GPS link drops, RaceChrono fills the hole with a straight line: the speed
// changes at a perfectly constant rate, which real 20 Hz speed never does.
function findGaps(v) {
  const out = []; let a = null;
  for (let i = 1; i < v.length; i++) {
    const straight = i < v.length - 1 && v[i] > 2 && Math.abs(v[i + 1] - 2 * v[i] + v[i - 1]) < 0.0025;
    if (straight && a === null) a = i - 1;
    if (!straight && a !== null) { if (i - a >= 0.5 * HZ) out.push([a, i]); a = null; }
  }
  return out;
}

// GPS speed arrives later than CAN. Find the shift that lines the two speeds up
// and move every CAN channel onto GPS time, so "throttle at 120 m" means 120 m.
function alignCan(run) {
  const { ch } = run;
  if (!ch.can_v) return null;
  const da = diff(smooth(ch.v, 4)), db = diff(smooth(ch.can_v, 4)), n = HZ;
  let best = [-2, 0];
  for (let s = -n; s <= n; s++) {
    const a = [], b = [];
    for (let i = n; i < da.length - n; i++) { a.push(da[i]); b.push(db[i - s]); }
    const r = corr(a, b);
    if (r > best[0]) best = [r, s];
  }
  if (best[0] < 0.6) return null;
  for (const k of Object.keys(CHANNELS)) if (ch[k]) {
    const src = ch[k];
    ch[k] = src.map((_, i) => src[Math.min(src.length - 1, Math.max(0, i - best[1]))]);
  }
  return best[1] / HZ;
}
const diff = a => a.map((v, i) => i ? v - a[i - 1] : 0);
function corr(a, b) {
  const ma = mean(a), mb = mean(b); let ab = 0, aa = 0, bb = 0;
  for (let i = 0; i < a.length; i++) { const x = a[i] - ma, y = b[i] - mb; ab += x * y; aa += x * x; bb += y * y; }
  return aa && bb ? ab / Math.sqrt(aa * bb) : 0;
}

// ---------- Lining runs up on the course ----------

function toXY(run, o) {
  const k = Math.cos(rad(o.lat));
  return { x: run.ch.lon.map(l => rad(l - o.lon) * k * R_EARTH), y: run.ch.lat.map(l => rad(l - o.lat) * R_EARTH) };
}
const cum = (x, y) => { let d = 0; return x.map((_, i) => i ? d += Math.hypot(x[i] - x[i - 1], y[i] - y[i - 1]) : 0); };

/** Runs on the same course: same day, same start, same length, same path. */
function groupCourses(runs) {
  const groups = [];
  for (const r of [...runs].sort((a, b) => a.startMs - b.startMs)) {
    const g = groups.find(g => sameCourse(g[0], r));
    if (g) g.push(r); else groups.push([r]);
  }
  return groups;
}
function sameCourse(a, b) {
  if (Math.abs(a.startMs - b.startMs) > 16 * 3600e3) return false;
  const o = { lat: a.ch.lat[0], lon: a.ch.lon[0] }, A = toXY(a, o), B = toXY(b, o);
  if (Math.hypot(B.x[0], B.y[0]) > 25) return false;
  const da = cum(A.x, A.y), db = cum(B.x, B.y), la = da[da.length - 1], lb = db[db.length - 1];
  if (Math.abs(la - lb) / la > 0.12) return false;
  const q = Array.from({ length: 30 }, (_, i) => i / 29);
  const at = (P, d, l) => [interp(q.map(v => v * l), d, P.x), interp(q.map(v => v * l), d, P.y)];
  const [ax, ay] = at(A, da, la), [bx, by] = at(B, db, lb);
  return median(q.map((_, i) => Math.hypot(ax[i] - bx[i], ay[i] - by[i]))) < 15;
}

/** Put a run on the reference line: for each metre of course, when was the car there? */
function onCourse(run, ref) {
  const P = toXY(run, ref.o), n = P.x.length, sAt = new Array(n), off = new Array(n);
  const gapEnd = i => run.gaps.find(g => i > g[0] && i < g[1]);
  let s = 0, reach = 15;
  for (let i = 0; i < n; i++) {
    const g = gapEnd(i);
    // Nothing to match inside a GPS hole; look further ahead for where the car came back.
    if (g) { sAt[i] = s; off[i] = 0; reach = Math.max(15, (g[1] - g[0]) / HZ * 45); continue; }
    let best = Infinity, bs = s, bo = 0;
    // Search only just ahead of the last match, so a course that crosses itself cannot jump.
    for (let j = Math.max(0, Math.floor(s) - 3); j < Math.min(ref.x.length - 1, s + reach); j++) {
      const dx = ref.x[j + 1] - ref.x[j], dy = ref.y[j + 1] - ref.y[j], l2 = dx * dx + dy * dy || 1e-9;
      const u = Math.max(0, Math.min(1, ((P.x[i] - ref.x[j]) * dx + (P.y[i] - ref.y[j]) * dy) / l2));
      const ex = P.x[i] - ref.x[j] - u * dx, ey = P.y[i] - ref.y[j] - u * dy, d = ex * ex + ey * ey;
      if (d < best) { best = d; bs = j + u; bo = (dx * ey - dy * ex) / Math.sqrt(l2); }
    }
    s = Math.max(s, bs); sAt[i] = s; off[i] = bo; reach = 15;
  }
  const L = ref.x.length - 1, t = run.ch.v.map((_, i) => i / HZ);
  // Keep strictly increasing samples; pin both ends to the timing lines.
  const S = [0], T = [0], I = [0];
  for (let i = 1; i < n - 1; i++) if (sAt[i] > S[S.length - 1] + 0.01 && sAt[i] < L - 0.01) { S.push(sAt[i]); T.push(t[i]); I.push(i); }
  S.push(L); T.push(run.time); I.push(n - 1);
  const grid = ref.x.map((_, i) => i), time = interp(grid, S, T), idx = interp(grid, S, I);
  const at = a => idx.map(i => { const k = Math.floor(i), f = i - k; return a[k] + ((a[Math.min(k + 1, n - 1)]) - a[k]) * f; });
  const out = { t: time, off: at(off), dist: at(cum(P.x, P.y)), x: at(P.x), y: at(P.y) };
  for (const k of Object.keys(run.ch)) if (k !== 'lat' && k !== 'lon') out[k] = at(run.ch[k]);
  out.bad = run.gaps.map(g => [sAt[g[0]] - 1, sAt[Math.min(n - 1, g[1])] + 1]);
  out.farOff = quantile(off.map(Math.abs), 0.95);
  return out;
}

function buildRef(run) {
  const o = { lat: run.ch.lat[0], lon: run.ch.lon[0] }, P = toXY(run, o), d = cum(P.x, P.y);
  const grid = Array.from({ length: Math.floor(d[d.length - 1]) + 1 }, (_, i) => i);
  return { o, id: run.id, x: smooth(interp(grid, d, P.x), 2), y: smooth(interp(grid, d, P.y), 2) };
}

// One section per slow point, split at the fastest point between them.
function findSections(speeds) {
  const n = speeds[0].length;
  const v = smooth(speeds[0].map((_, i) => median(speeds.map(s => s[i]))), 4);
  const ext = [];                       // alternating extremes with at least 1.3 m/s between them
  let lo = 0, hi = 0, dir = 0;
  for (let i = 1; i < n; i++) {
    if (v[i] > v[hi]) hi = i;
    if (v[i] < v[lo]) lo = i;
    if (dir >= 0 && v[hi] - v[i] > 1.3) { ext.push({ i: hi, max: true }); dir = -1; lo = i; }
    else if (dir <= 0 && v[i] - v[lo] > 1.3) { ext.push({ i: lo, max: false }); dir = 1; hi = i; }
  }
  const cuts = [0];
  for (const [k, e] of ext.entries()) if (e.max && e.i > 20 && e.i < n - 20 && ext.slice(0, k).some(m => !m.max && m.i > cuts[cuts.length - 1])) cuts.push(e.i);
  cuts.push(n - 1);
  return cuts.slice(1).map((b, k) => ({ n: k + 1, a: cuts[k], b }));
}

// ---------- What happened in each section ----------

function measure(r, sec, cap) {
  const { a, b } = sec, idx = Array.from({ length: b - a + 1 }, (_, i) => a + i);
  let m = a;
  for (const i of idx) if (r.v[i] < r.v[m]) m = i;
  const dt = i => i > a ? r.t[i] - r.t[i - 1] : 0;
  const run3 = (from, to, test) => { for (let i = from; i <= to - 2; i++) if (test(i) && test(i + 1) && test(i + 2)) return i; return null; };
  const brake = run3(a, m, i => r.ax[i] < -0.2);
  const power = run3(m, b, i => r.thr ? r.thr[i] > 30 : r.ax[i] > 0.1);
  const g = i => Math.hypot(r.ax[i], r.ay[i]);
  let coast = 0, abs = 0, both = 0;
  for (const i of idx) {
    if (r.thr && r.brk ? r.thr[i] < 5 && r.brk[i] < 0.03 * r.brkMax && g(i) < 0.6 * cap : g(i) < 0.3 * cap) coast += dt(i);
    if (r.abs && r.abs[i] > 0.5) abs += dt(i);
    if (r.thr && r.brk && r.thr[i] > 10 && r.brk[i] > 0.08 * r.brkMax) both += dt(i);
  }
  const near = idx.filter(i => Math.abs(i - m) <= 8);
  return {
    time: r.t[b] - r.t[a], vIn: r.v[a], vMin: r.v[m], sMin: m, vOut: r.v[b], len: r.dist[b] - r.dist[a],
    brake, power, coast, abs, both, peakBrake: -Math.min(...idx.map(i => r.ax[i])),
    grip: mean(near.map(g)) / cap, off: r.off[m],
    steer: r.steer ? Math.max(...near.map(i => Math.abs(r.steer[i]))) : null,
    latG: mean(near.map(i => Math.abs(r.ay[i]))),
  };
}

// Compare a section with the same driver's best go at it. `d` = this run minus the best.
function diagnose(me, best, first) {
  const d = {
    time: me.time - best.time, vIn: me.vIn - best.vIn, vMin: me.vMin - best.vMin, vOut: me.vOut - best.vOut, len: me.len - best.len,
    brakeEarly: me.brake != null && best.brake != null ? best.brake - me.brake : null,
    powerLate: me.power != null && best.power != null ? me.power - best.power : null,
    grip: me.grip - best.grip, coast: me.coast - best.coast,
  };
  const V = 0.6;                         // m/s, about 1.3 mph: smaller is noise
  const more = me.steer != null && best.steer != null && me.steer > best.steer * 1.12 && me.latG < best.latG + 0.03;
  let kind = 'small';
  if (d.time >= 0.06) {
    if (first && d.vIn < -V) kind = 'launch';
    else if ((d.vIn > V || ((d.brakeEarly ?? 0) < -3 && d.vIn > -V)) && (d.vOut < -V || d.vMin < -V)) kind = 'hot';
    else if (more && d.vMin <= 0.3) kind = 'push';
    else if (d.vIn < -V && d.vMin > -V && d.vOut > -V) kind = 'entry';
    else if ((d.brakeEarly ?? 0) >= 4 && d.vMin < 0.3) kind = 'early';
    else if (d.vMin < -V) kind = 'slow';
    else if (d.vOut < -V) kind = 'exit';
    else if (d.len > 1) kind = 'wide';
    else if (d.coast > 0.15) kind = 'coast';
    else kind = 'mixed';
  }
  return { ...d, kind };
}

/** Everything the page shows. `runs` are on one course; `focusId` is the run being rated. */
function analyze(runs, focusId) {
  const usable = runs.filter(r => !(r.rate < 5));
  const focus = usable.find(r => r.id === focusId);
  if (!focus) return null;
  const pool = usable.filter(r => !r.skip || r === focus);
  const quickest = a => a.reduce((x, y) => y.time < x.time ? y : x);
  const fastest = quickest(pool), whole = pool.filter(r => !r.gaps.length);
  if (!whole.length) return { focus, error: 'Every run on this course has a hole in its GPS track, so corners cannot be compared. Check the GPS receiver connection.' };
  const ref = buildRef(quickest(whole));
  const on = new Map(usable.map(r => [r.id, onCourse(r, ref)]));
  for (const r of on.values()) if (r.brk) r.brkMax = Math.max(...r.brk);
  const poolOn = pool.map(r => on.get(r.id));
  const wholeOn = whole.map(r => on.get(r.id));
  const cap = quantile(wholeOn.flatMap(r => r.ax.map((v, i) => Math.hypot(v, r.ay[i]))), 0.97);
  const sections = findSections(wholeOn.map(r => r.v));
  // A section that overlaps a GPS hole has no measurement for that run (null).
  const table = new Map(usable.map(r => {
    const c = on.get(r.id);
    return [r.id, sections.map(s => c.bad.some(([a, b]) => a < s.b && b > s.a) ? null : measure(c, s, cap))];
  }));

  const mineT = table.get(focus.id);
  const rows = sections.map((s, k) => {
    const timed = pool.filter(r => table.get(r.id)[k]);
    const bestRun = timed.reduce((a, b) => table.get(b.id)[k].time < table.get(a.id)[k].time ? b : a);
    const me = mineT[k], best = table.get(bestRun.id)[k];
    const second = Math.min(Infinity, ...timed.filter(r => r.id !== focus.id).map(r => table.get(r.id)[k].time));
    return {
      ...s, me, best, bestRun: bestRun.id, turn: turnOf(on.get(ref.id), s),
      isBest: bestRun.id === focus.id, gain: me ? second - me.time : 0, d: me ? diagnose(me, best, k === 0) : null,
    };
  });
  // A slow entry is made in the corner before, so the time belongs there.
  rows.forEach((r, k) => { if (r.d?.kind === 'entry' && k && rows[k - 1].me) r.blame = k; });

  const ideal = rows.reduce((t, r) => t + r.best.time, 0);
  const f = on.get(focus.id);
  let atLimit = 0;
  for (let i = 1; i < f.t.length; i++) {
    const dt = f.t[i] - f.t[i - 1], g = Math.hypot(f.ax[i], f.ay[i]) / cap;
    if (g >= 0.7) atLimit += dt;
  }
  const coast = mineT.reduce((t, m) => t + (m ? m.coast : 0), 0);
  const gapPct = (focus.time - ideal) / ideal * 100;
  const res = {
    focus, fastest, ref, on, cap, sections: rows, ideal, pool, table,
    gap: focus.time - ideal, gapPct, coast, atLimit: atLimit / focus.time, first: pool.length < 2,
    warnings: [],
  };
  res.score = res.first ? null : Math.max(0, Math.min(100, Math.round(100 - 10 * (gapPct + 200 * (focus.cones || 0) / ideal))));
  if (pool.length > 1 && f.farOff > 8) res.warnings.push('This run is more than 8 m from your fastest line in places. If you were off course, leave it out.');
  if (focus.gaps.length) res.warnings.push(`GPS dropped out for ${(focus.gaps.reduce((t, g) => t + g[1] - g[0], 0) / HZ).toFixed(1)} s in this run. The total time is right, but the sections it covers can't be rated.`);
  if (runs.length > usable.length) res.warnings.push(`${runs.length - usable.length} run(s) skipped: recorded with 1 Hz phone GPS, too coarse to compare corners.`);
  res.plan = makePlan(res);
  return res;
}

function turnOf(r, s) {
  const h = i => Math.atan2(r.y[Math.min(i + 3, r.y.length - 1)] - r.y[Math.max(0, i - 3)], r.x[Math.min(i + 3, r.x.length - 1)] - r.x[Math.max(0, i - 3)]);
  let sum = 0, abs = 0;
  for (let i = s.a + 1; i <= s.b; i++) { let d = h(i) - h(i - 1); d = Math.atan2(Math.sin(d), Math.cos(d)); sum += d; abs += Math.abs(d); }
  const deg = sum * 180 / Math.PI, tot = abs * 180 / Math.PI;
  if (tot > 60 && Math.abs(deg) < tot * 0.5) return 'left-right combo';
  if (Math.abs(deg) < 20) return 'kink';
  return (Math.abs(deg) > 120 ? 'long ' : '') + (deg > 0 ? 'left' : 'right');
}

/** At most three changes, biggest time first; the first one is the focus for the next run. */
function makePlan(res) {
  if (res.first) {
    // Nothing to compare with yet: point at the sections with the least grip used and the most coasting.
    return res.sections.filter(r => r.me).map(r => ({ sec: r.n, kind: r.me.coast > 0.25 ? 'coast' : 'grip', loss: null, w: r.me.coast + (1 - r.me.grip) }))
      .sort((a, b) => b.w - a.w).slice(0, 2);
  }
  const byBlame = new Map();
  for (const r of res.sections) {
    if (!r.d || r.d.time < 0.06) continue;
    const n = r.blame || r.n, p = byBlame.get(n) || { sec: n, kind: null, loss: 0, next: false };
    p.loss += r.d.time;
    if (r.blame) p.next = true; else p.kind = r.d.kind;
    byBlame.set(n, p);
  }
  return [...byBlame.values()].map(p => ({ ...p, kind: p.kind || 'exit' })).sort((a, b) => b.loss - a.loss).slice(0, 3);
}

// ---------- Words ----------

const mph = v => (v * 2.23694).toFixed(0), dMph = v => Math.max(1, Math.round(Math.abs(v) * 2.23694)) + ' mph', ft = m => Math.round(Math.abs(m) * 3.28084) + ' ft';

/** {title, why, how} for one item of the plan. */
function advice(item, res) {
  const r = res.sections[item.sec - 1], d = r.d || {}, m = r.me, b = r.best;
  const T = {
    launch: ['Cleaner start', () => `You crossed the start line ${dMph(d.vIn)} slower than on your best try.`, 'Use the whole run-up. Launch straight and get to full throttle before the line.'],
    hot: ['Slow down sooner', () => (d.vIn > 0.6 ? `You arrived ${dMph(d.vIn)} faster` : `You braked ${ft(d.brakeEarly)} later`) + `, then ` + (d.vMin < -0.6 ? `had to slow to ${mph(m.vMin)} mph instead of ${mph(b.vMin)}.` : `left ${dMph(d.vOut)} slower.`), 'Give up a little on the way in. Get the slowing done early, then go back to power once.'],
    early: ['Brake later', () => `You braked ${ft(d.brakeEarly)} earlier than on your best try` + (d.vMin < -0.6 ? ` and still went ${dMph(d.vMin)} slower at the slowest point.` : ' and gained nothing at the slowest point.'), 'Pick a cone one car length deeper as the brake point. Same pressure, shorter.'],
    slow: ['Carry more speed', () => `Your slowest point was ${mph(m.vMin)} mph. Your best try was ${mph(b.vMin)}.`, 'Come off the brake sooner and let the car roll to the slow point.'],
    exit: ['Get to power earlier', () => d.vOut < 0 ? `You left ${dMph(d.vOut)} slower than on your best try.` : `The speed you left with cost you time in the next section.`, 'Finish turning first, then squeeze the throttle once and keep it.'],
    wide: ['Tighten the line', () => `You drove ${ft(d.len)} further than on your best try.`, 'Get closer to the inside cones. Look at the next cone before you reach this one.'],
    push: ['Less steering', () => `You turned the wheel ${Math.round(Math.abs(m.steer) - Math.abs(b.steer))}° more for the same cornering grip. The front was sliding.`, 'Unwind until the front bites, wait, then add power.'],
    coast: ['Close the gap between pedals', () => `You spent ${m.coast.toFixed(1)} s with the tires doing almost nothing.`, 'Stay on power until you brake, and brake until you turn.'],
    grip: ['Lean on the tires more', () => `You used about ${Math.round(Math.min(1, m.grip) * 100)}% of the grip the car showed elsewhere on this run.`, 'Add a little speed here next run and see if the car still makes the line.'],
    mixed: ['Repeat your best try', () => `No single cause stands out. It is a bit slower all the way through.`, 'Drive it the way you did on your fastest pass here.'],
    entry: ['Fix the way in', () => `You arrived ${dMph(d.vIn)} slower than on your best try.`, 'Carry more speed out of the section before.'],
  }[item.kind];
  return { title: T[0], why: T[1](), how: T[2] };
}

/** The facts Claude gets: small, in mph and feet, nothing it has to guess at. */
function facts(res) {
  const R = (v, k = 1, p = 1) => v == null ? null : +(v * k).toFixed(p), S = 2.23694, F = 3.28084;
  return {
    run_time_s: R(res.focus.time, 1, 3), cones: res.focus.cones || 0, fastest_run_s: R(res.fastest.time, 1, 3), runs_compared: res.pool.length,
    sum_of_my_best_sections_s: R(res.ideal, 1, 3), score: res.score, grip_limit_g: R(res.cap, 1, 2), share_of_run_above_70pct_grip: R(res.atLimit, 1, 2),
    can_channels: Object.keys(res.focus.ch).filter(k => CHANNELS[k]),
    sections: res.sections.map(r => !r.me ? { corner: r.n, shape: r.turn, note: 'GPS dropout, not measured' } : {
      corner: r.n, shape: r.turn, time_s: R(r.me.time, 1, 2), lost_to_my_best_s: R(r.d.time, 1, 2), cause: r.d.kind,
      mph: { in: R(r.me.vIn, S), slowest: R(r.me.vMin, S), out: R(r.me.vOut, S) },
      mph_vs_best: { in: R(r.d.vIn, S), slowest: R(r.d.vMin, S), out: R(r.d.vOut, S) },
      braked_earlier_ft: R(r.d.brakeEarly, F, 0), power_later_ft: R(r.d.powerLate, F, 0), extra_distance_ft: R(r.d.len, F, 0),
      grip_used: R(r.me.grip, 1, 2), coasting_s: R(r.me.coast, 1, 2),
      ...(r.me.steer != null && { max_steering_deg: R(r.me.steer, 1, 0), steering_vs_best_deg: R(r.me.steer - r.best.steer, 1, 0) }),
      ...(r.me.abs > 0 && { abs_active_s: R(r.me.abs, 1, 2) }), ...(r.me.both > 0.1 && { throttle_and_brake_overlap_s: R(r.me.both, 1, 2) }),
    }),
  };
}

/** Highest temperatures in a run, when the car logged them. */
function temps(run) {
  const hi = k => run.ch[k] ? Math.max(...run.ch[k]) : null;
  return { cool: hi('cool'), oil: hi('oil') };
}

// ---------- Storage: channels as small integers, each the change from the one before ----------

const scaleOf = k => k === 'lat' || k === 'lon' ? 1e7 : k === 'v' || k === 'ax' || k === 'ay' ? 1e3 : 10;
function pack(run) {
  const ch = {};
  for (const [k, a] of Object.entries(run.ch)) { let p = 0; ch[k] = a.map(v => { const q = Math.round(v * scaleOf(k)), d = q - p; p = q; return d; }).join(' '); }
  return { ...run, ch };
}
function unpack(doc) {
  const ch = {};
  for (const [k, a] of Object.entries(doc.ch)) { let p = 0; ch[k] = a.split(' ').map(d => (p += +d) / scaleOf(k)); }
  return { ...doc, gaps: doc.gaps.map(g => Array.isArray(g) ? [...g] : g), ch };
}

globalThis.Coach = { advice, alignCan, facts, temps, pack, unpack, parseCsv, groupCourses, analyze, CHANNELS, HZ, quantile };
}
