'use strict';
// Test Bench UI. Knows nothing about any one app: everything comes from the pack and the run state.

const S = { token: null, packs: [], pack: null, status: null, runs: [], caseId: null, run: null, log: [], stepId: null, poll: null, following: false };
const PHASES = { setup: 'Setup', act: 'Act', observe: 'Observe', verdict: 'Verdict' };
const WORD = { passed: 'Passed', failed: 'Failed', error: 'Test error', inconclusive: 'Inconclusive', cancelled: 'Cancelled', running: 'Running', skipped: 'Skipped', info: 'Recorded', pending: 'Waiting', none: 'Not run yet' };
const SERIES_COLORS = ['#2D6BD8', '#1E8657', '#5A49C2', '#C0392F', '#2A8C9A', '#7A8494'];

// ------------------------------------------------------------ tiny DOM helper
function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) el.append(k instanceof Node ? k : document.createTextNode(String(k)));
  return el;
}
const $ = (id) => document.getElementById(id);
const CHECK = '<svg viewBox="0 0 16 16"><path d="M3.5 8.5l3 3 6-7"/></svg>';
const CROSS = '<svg viewBox="0 0 16 16"><path d="M4 4l8 8M12 4l-8 8"/></svg>';
const DASH = '<svg viewBox="0 0 16 16"><path d="M4 8h8"/></svg>';

function toast(msg) { const t = $('toast'); t.textContent = msg; t.hidden = false; clearTimeout(toast.t); toast.t = setTimeout(() => { t.hidden = true; }, 6000); }

// ------------------------------------------------------------ server
async function api(path, opts = {}) {
  const r = await fetch(path, { ...opts, headers: { 'X-Bench-Token': S.token || '', 'Content-Type': 'application/json' } });
  let body = null; try { body = await r.json(); } catch { }
  if (!r.ok) throw new Error((body && body.error) || ('The bench answered ' + r.status));
  return body;
}

// ------------------------------------------------------------ formatting
function fmtTime(iso) { if (!iso) return ''; const d = new Date(iso); return d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' }); }
function fmtWhen(iso) {
  const d = new Date(iso), now = new Date();
  const day = d.toDateString() === now.toDateString() ? 'Today' : d.toLocaleDateString([], { month: 'short', day: 'numeric' });
  return day + ', ' + d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
}
function fmtDur(a, b) {
  if (!a) return ''; const s = Math.max(0, Math.round(((b ? new Date(b) : new Date()) - new Date(a)) / 1000));
  if (s < 60) return s + ' s'; const m = Math.floor(s / 60); if (m < 60) return m + ' min ' + (s % 60) + ' s'; return Math.floor(m / 60) + ' h ' + (m % 60) + ' min';
}
const arr = (x) => (Array.isArray(x) ? x : x == null ? [] : [x]);

// ------------------------------------------------------------ data
function allCases() { const out = []; for (const g of S.pack.groups) for (const c of g.cases) out.push({ ...c, group: g }); return out; }
function caseById(id) { return allCases().find((c) => c.id === id); }
function runsFor(caseId) { return S.runs.filter((r) => r.packId === S.pack.id && r.caseId === caseId); }
function outcomeOf(r) { if (!r) return 'none'; if (r.status === 'running') return 'running'; if (r.status === 'cancelled') return 'cancelled'; return (r.verdict && r.verdict.status) || r.status; }
function packStatus() { return (S.status && S.status.packs && S.status.packs[S.pack.id]) || { blocked: false }; }

// ------------------------------------------------------------ left: the list of tests
function renderNav() {
  $('packName').textContent = S.pack.name + ': ' + S.pack.subject;
  const root = $('groups'); root.replaceChildren();
  for (const g of S.pack.groups) {
    const sec = h('section', { class: 'group' }, h('h2', {}, g.title), h('p', {}, g.question));
    for (const c of g.cases) {
      const last = runsFor(c.id)[0]; const o = outcomeOf(last);
      sec.append(h('button', { class: 'case-btn', type: 'button', 'aria-current': S.caseId === c.id ? 'true' : null, onclick: () => selectCase(c.id) },
        h('span', { class: 'case-id' }, c.id), h('span', { class: 'case-title' }, c.title), h('span', { class: 'dot ' + o, title: WORD[o] })));
    }
    root.append(sec);
  }
  renderSys();
}
function renderSys() {
  const el = $('sysStatus'); el.replaceChildren();
  if (!S.status) return;
  const ps = packStatus();
  if (S.status.busy) el.append(h('div', {}, 'A test is running now.'));
  if (ps.blocked) el.append(h('div', { class: 'blocked' }, ps.message));
  if (S.status.defender) el.append(h('div', {}, 'Defender real-time protection is ' + (S.status.defender.realtime ? 'on.' : 'off.')));
}

// ------------------------------------------------------------ centre: one test
function selectCase(id, runId) {
  S.caseId = id; S.stepId = null;
  const runs = runsFor(id);
  const pick = runId ? runs.find((r) => r.runId === runId) : runs[0];
  S.following = !runId || (pick && pick.status === 'running');
  loadRun(pick ? pick.runId : null);
  renderNav(); renderHistory();
}

async function loadRun(runId) {
  clearTimeout(S.poll);
  if (!runId) { S.run = null; S.log = []; renderCase(); renderEvidence(); return; }
  try {
    const d = await api('/api/runs/' + encodeURIComponent(runId));
    if (!d || !d.run) throw new Error('The run state was being written; trying again.');
    if (S.caseId !== d.run.caseId) return;
    S.run = d.run; S.log = arr(d.log);
    if (!S.stepId) { const steps = arr(S.run.steps); const cur = steps.find((s) => s.status === 'running') || steps.filter((s) => s.status !== 'pending').slice(-1)[0]; S.stepId = cur ? cur.id : null; }
    else if (S.following && S.run.status === 'running') { const cur = arr(S.run.steps).find((s) => s.status === 'running'); if (cur) S.stepId = cur.id; }
    renderCase(); renderEvidence();
    if (S.run.status === 'running') S.poll = setTimeout(() => loadRun(runId), 1000);
    else { await refreshRuns(); }
  } catch (e) {
    // a live run keeps being followed through a missed poll; only a finished view reports the error
    if (S.run && S.run.runId === runId && S.run.status === 'running') S.poll = setTimeout(() => loadRun(runId), 1500);
    else if (!S.run && S.following) S.poll = setTimeout(() => loadRun(runId), 1500);
    else toast(e.message);
  }
}

function renderCase() {
  const c = caseById(S.caseId); const run = S.run;
  const stage = $('stage'); stage.replaceChildren();
  const ps = packStatus(); const busy = S.status && S.status.busy;
  const running = run && run.status === 'running';
  const latest = runsFor(c.id)[0];
  const viewingOld = run && latest && run.runId !== latest.runId;

  const head = h('header', { class: 'case-head' },
    h('div', { class: 'case-meta' }, h('span', {}, c.group.title + ' ' + c.id), h('span', {}, c.duration), h('span', { class: 'chip ' + outcomeOf(run) }, WORD[outcomeOf(run)])),
    h('h1', {}, c.title),
    h('p', { class: 'question' }, c.question),
    h('p', { class: 'method' }, c.method),
    c.touches ? h('div', { class: 'touches' }, h('strong', {}, 'Changes things:'), h('span', {}, c.touches)) : null);

  const actions = h('div', { class: 'actions' });
  if (running) actions.append(h('button', { class: 'danger', type: 'button', onclick: () => cancelRun(run.runId) }, 'Cancel test'));
  else {
    const blocked = (c.mutating && ps.blocked) || !!busy;
    actions.append(h('button', { class: 'primary', type: 'button', disabled: blocked, onclick: () => startRun(c.id) }, run ? 'Run again' : 'Run test'));
    if (busy) actions.append(h('span', { class: 'act-note' }, 'Another test is running.'));
    else if (c.mutating && ps.blocked) actions.append(h('span', { class: 'act-note' }, ps.message));
    else if (!c.mutating) actions.append(h('span', { class: 'act-note' }, 'Read-only: safe to run at any time.'));
  }
  if (run && !running) actions.append(h('button', { class: 'ghost', type: 'button', onclick: exportRun }, 'Export this run'));
  head.append(actions);
  if (run) head.append(h('div', { class: 'viewing' }, (viewingOld ? 'Showing an earlier run from ' : 'Run started ') + fmtWhen(run.started) + (run.ended ? ', took ' + fmtDur(run.started, run.ended) + '.' : '.'),
    viewingOld ? h('span', {}, ' ', h('button', { type: 'button', onclick: () => selectCase(c.id) }, 'Show the latest')) : null));
  stage.append(head);

  const trace = renderTrace(run); if (trace) stage.append(trace);

  // trajectory: steps from the run if there is one, else the planned path from the pack
  const steps = run && arr(run.steps).length ? arr(run.steps) : arr(c.trajectory).map((t) => ({ ...t, status: 'pending', evidence: [] }));
  const ol = h('ol', { class: 'trajectory', 'aria-label': 'Trajectory' });
  let phase = null;
  for (const st of steps) {
    if (st.phase !== phase) { phase = st.phase; ol.append(h('li', { class: 'phase-label', 'aria-hidden': 'true' }, PHASES[phase] || phase)); }
    ol.append(renderStep(st));
  }
  stage.append(ol);
  if (run && run.verdict) stage.append(h('div', { class: 'verdict ' + run.verdict.status }, h('h2', {}, WORD[run.verdict.status] || run.verdict.status), h('p', {}, run.verdict.summary)));
  else if (run && run.status === 'cancelled') stage.append(h('div', { class: 'verdict cancelled' }, h('h2', {}, 'Cancelled'), h('p', {}, 'The test was cancelled before it reached a verdict. Anything it planted or changed was put back.')));

  if (run) {
    const pre = h('pre', {}, S.log.join('\n') || 'Nothing logged yet.');
    const det = h('details', { class: 'log', open: running ? true : null }, h('summary', {}, 'Live log'), pre);
    stage.append(det);
    requestAnimationFrame(() => { pre.scrollTop = pre.scrollHeight; });
  }
}

function renderStep(st) {
  const s = st.status || 'pending';
  const node = h('span', { class: 'node', 'aria-hidden': 'true' });
  if (s === 'passed') node.innerHTML = CHECK; else if (s === 'failed') node.innerHTML = CROSS; else if (s === 'inconclusive' || s === 'skipped') node.innerHTML = DASH;
  const ev = arr(st.evidence);
  const time = st.started ? (st.ended ? fmtDur(st.started, st.ended) : fmtDur(st.started) + ' so far') : '';
  const card = h('button', { class: 'step-card', type: 'button', onclick: () => { S.stepId = st.id; S.following = false; renderCase(); renderEvidence(); } },
    h('div', { class: 'step-title' }, h('strong', {}, st.title), h('span', { class: 'step-time' }, s === 'pending' ? '' : WORD[s] + (time ? ', ' + time : ''))),
    st.detail ? h('div', { class: 'step-detail' }, st.detail) : null,
    st.summary ? h('div', { class: 'step-summary' }, st.summary) : null,
    ev.length ? h('div', { class: 'step-ev' }, ev.length === 1 ? '1 piece of evidence' : ev.length + ' pieces of evidence') : null);
  return h('li', { class: 'step ' + s, 'aria-selected': S.stepId === st.id ? 'true' : 'false' }, node, card);
}

// ------------------------------------------------------------ temperature trace
function renderTrace(run) {
  if (!run || !run.series) return null;
  const names = Object.keys(run.series).filter((k) => arr(run.series[k].points).length);
  if (!names.length) return null;
  const W = 720, H = 170, L = 34, R = 8, T = 8, B = 22;
  let tMax = 10, vMin = 30, vMax = 105;
  for (const n of names) for (const [t, v] of arr(run.series[n].points)) { tMax = Math.max(tMax, t); vMax = Math.max(vMax, v + 2); vMin = Math.min(vMin, v - 5); }
  const x = (t) => L + (t / tMax) * (W - L - R), y = (v) => T + (1 - (v - vMin) / (vMax - vMin)) * (H - T - B);
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg'); svg.setAttribute('viewBox', `0 0 ${W} ${H}`); svg.setAttribute('preserveAspectRatio', 'none'); svg.setAttribute('role', 'img');
  const add = (tag, a, text) => { const e = document.createElementNS(ns, tag); for (const k in a) e.setAttribute(k, a[k]); if (text != null) e.textContent = text; svg.append(e); return e; };
  for (let v = Math.ceil(vMin / 10) * 10; v <= vMax; v += 10) { add('line', { x1: L, x2: W - R, y1: y(v), y2: y(v), stroke: '#E6EAEF', 'stroke-width': 1 }); add('text', { x: L - 6, y: y(v) + 4, 'text-anchor': 'end' }, v); }
  add('text', { x: W - R, y: H - 4, 'text-anchor': 'end' }, Math.round(tMax) + ' s');
  const limits = new Set();
  names.forEach((n, i) => { const th = run.series[n].threshold; if (th && !limits.has(th)) { limits.add(th); add('line', { x1: L, x2: W - R, y1: y(th), y2: y(th), stroke: '#C0392F', 'stroke-width': 1.2, 'stroke-dasharray': '5 4' }); add('text', { x: L + 4, y: y(th) - 4, fill: '#C0392F' }, 'stop at ' + th + ' C'); } });
  const legend = h('div', { class: 'legend' });
  names.forEach((n, i) => {
    const col = SERIES_COLORS[i % SERIES_COLORS.length];
    const pts = arr(run.series[n].points); let d = '';
    pts.forEach(([t, v], j) => { d += (j ? (' H' + x(t).toFixed(1) + ' V' + y(v).toFixed(1)) : ('M' + x(t).toFixed(1) + ' ' + y(v).toFixed(1))); });
    add('path', { d, fill: 'none', stroke: col, 'stroke-width': 2, 'vector-effect': 'non-scaling-stroke' });
    const last = pts[pts.length - 1];
    legend.append(h('span', {}, h('i', { style: 'background:' + col }), n + ' ' + (+last[1]).toFixed(1) + ' C'));
  });
  svg.setAttribute('aria-label', 'Temperatures during the run: ' + names.join(', '));
  const note = names.map((n) => run.series[n].note).find(Boolean);
  const box = h('div', { class: 'trace' }, h('div', { class: 'trace-head' }, h('h3', {}, 'Temperatures' + (note ? ' (' + note + ')' : '')), legend));
  box.append(svg); return box;
}

// ------------------------------------------------------------ right: evidence and history
function renderEvidence() {
  const box = $('evidence'); box.replaceChildren(h('h2', {}, 'Evidence'));
  const steps = S.run ? arr(S.run.steps) : [];
  const st = steps.find((s) => s.id === S.stepId);
  if (!S.run) { box.append(h('p', { class: 'hint' }, 'Run the test to collect evidence. The trajectory shows the path it will take.')); return; }
  if (!st) { box.append(h('p', { class: 'hint' }, 'Select a step in the trajectory to see what it recorded.')); return; }
  box.append(h('p', { class: 'ev-step' }, st.title));
  const ev = arr(st.evidence);
  if (!ev.length) { box.append(h('p', { class: 'hint' }, st.status === 'pending' ? 'This step has not run yet.' : st.status === 'running' ? 'Still working. Evidence appears here as it is collected.' : 'This step recorded no evidence beyond its summary.')); return; }
  for (const e of ev) box.append(renderEvidenceBlock(e));
}
function renderEvidenceBlock(e) {
  const b = h('div', { class: 'ev-block' }, h('h3', {}, e.label));
  if (e.kind === 'kv') { const dl = h('dl', { class: 'kv' }); for (const [k, v] of Object.entries(e.data || {})) dl.append(h('dt', {}, k), h('dd', {}, v == null || v === '' ? '-' : typeof v === 'boolean' ? (v ? 'yes' : 'no') : String(v))); b.append(dl); }
  else if (e.kind === 'table') {
    const t = h('table', { class: 'ev' }, h('thead', {}, h('tr', {}, arr(e.data.columns).map((c) => h('th', {}, c)))));
    const tb = h('tbody'); for (const r of arr(e.data.rows)) tb.append(h('tr', {}, arr(r).map((c) => h('td', {}, c == null ? '' : String(c))))); t.append(tb);
    b.append(h('div', { class: 'ev-table-wrap' }, t));
  }
  else if (e.kind === 'lines') b.append(h('pre', { class: 'ev-lines' }, arr(e.data).join('\n') || '(none)'));
  else b.append(h('p', {}, String(e.data)));
  return b;
}
function renderHistory() {
  const ol = $('history'); ol.replaceChildren();
  if (!S.caseId) return;
  const runs = runsFor(S.caseId);
  if (!runs.length) { ol.append(h('li', { class: 'hint' }, 'No runs of this test yet.')); return; }
  for (const r of runs.slice(0, 30)) {
    const o = outcomeOf(r);
    ol.append(h('li', {}, h('button', { type: 'button', 'aria-current': S.run && S.run.runId === r.runId ? 'true' : null, onclick: () => { selectCase(S.caseId, r.runId); } },
      h('span', { class: 'when' }, fmtWhen(r.started)), h('span', { class: 'chip ' + o }, WORD[o]),
      r.verdict ? h('span', { class: 'sum' }, r.verdict.summary) : null)));
  }
}

// ------------------------------------------------------------ actions
async function startRun(caseId) {
  const c = caseById(caseId);
  if (c.touches && !confirm(c.title + '\n\n' + c.touches + '\n\nRun it now?')) return;
  try {
    const r = await api('/api/runs', { method: 'POST', body: JSON.stringify({ packId: S.pack.id, caseId }) });
    await refreshRuns(); S.stepId = null; S.following = true; await refreshStatus();
    loadRun(r.runId); renderNav(); renderHistory();
  } catch (e) { toast(e.message); }
}
async function cancelRun(runId) {
  try { await api('/api/runs/' + encodeURIComponent(runId) + '/cancel', { method: 'POST' }); toast('Cancelling. The test puts back anything it changed before it stops.'); }
  catch (e) { toast(e.message); }
}
async function refreshRuns() {
  const d = await api('/api/runs'); const runs = arr(d.runs);
  if (JSON.stringify(runs) === JSON.stringify(S.runs)) return; // unchanged: keep focus and scroll
  S.runs = runs; renderNav(); renderHistory();
}
async function refreshStatus() {
  try {
    const st = await api('/api/status');
    const changed = JSON.stringify(st) !== JSON.stringify(S.status);
    S.status = st;
    if (!changed) return; // rebuilding unchanged content would steal focus and scroll
    renderSys(); if (S.caseId && (!S.run || S.run.status !== 'running')) renderCase();
  } catch { }
}

function exportRun() {
  const run = S.run, c = caseById(run.caseId);
  const esc = (s) => String(s == null ? '' : s).replace(/[&<>"]/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[ch]));
  let body = `<h1>${esc(S.pack.name)} ${esc(c.id)}: ${esc(c.title)}</h1><p><b>${esc(c.question)}</b></p><p>${esc(c.method)}</p>`;
  body += `<p>Run ${esc(run.runId)}, started ${esc(new Date(run.started).toLocaleString())}${run.ended ? ', took ' + esc(fmtDur(run.started, run.ended)) : ''}.</p>`;
  if (run.verdict) body += `<h2>Verdict: ${esc(WORD[run.verdict.status] || run.verdict.status)}</h2><p>${esc(run.verdict.summary)}</p>`;
  body += '<h2>Trajectory</h2>';
  for (const st of arr(run.steps)) {
    body += `<h3>${esc(PHASES[st.phase] || st.phase)}: ${esc(st.title)} (${esc(WORD[st.status] || st.status)})</h3><p>${esc(st.summary)}</p>`;
    for (const e of arr(st.evidence)) {
      body += `<h4>${esc(e.label)}</h4>`;
      if (e.kind === 'kv') body += '<table>' + Object.entries(e.data || {}).map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join('') + '</table>';
      else if (e.kind === 'table') body += '<table><tr>' + arr(e.data.columns).map((x) => `<th>${esc(x)}</th>`).join('') + '</tr>' + arr(e.data.rows).map((r) => '<tr>' + arr(r).map((x) => `<td>${esc(x)}</td>`).join('') + '</tr>').join('') + '</table>';
      else if (e.kind === 'lines') body += `<pre>${esc(arr(e.data).join('\n'))}</pre>`;
      else body += `<p>${esc(e.data)}</p>`;
    }
  }
  body += `<h2>Log</h2><pre>${esc(S.log.join('\n'))}</pre>`;
  const html = `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>${esc(c.id)} ${esc(c.title)}</title><style>body{font:15px/1.5 "Segoe UI",sans-serif;max-width:900px;margin:40px auto;padding:0 20px;color:#18212E}h1,h2,h3,h4{font-family:Bahnschrift,"Segoe UI",sans-serif}table{border-collapse:collapse;font-size:13px;margin:6px 0}td,th{border-bottom:1px solid #D8DEE6;padding:3px 10px 3px 0;text-align:left;vertical-align:top}pre{background:#EDF0F3;padding:10px;font-size:12px;white-space:pre-wrap}</style></head><body>${body}</body></html>`;
  const a = h('a', { href: URL.createObjectURL(new Blob([html], { type: 'text/html' })), download: `testbench-${run.runId}.html` });
  document.body.append(a); a.click(); a.remove();
}

// ------------------------------------------------------------ start
async function boot() {
  const q = new URLSearchParams(location.search);
  if (q.get('t')) { sessionStorage.setItem('benchToken', q.get('t')); history.replaceState(null, '', location.pathname); }
  S.token = sessionStorage.getItem('benchToken');
  try {
    const d = await api('/api/packs');
    S.packs = arr(d.packs); S.status = d.status; S.pack = S.packs[0];
    if (!S.pack) { $('welcome').replaceChildren(h('h1', {}, 'No test packs found.'), h('p', {}, 'Add a pack folder with a pack.json under packs, then reopen the bench.')); return; }
    await refreshRuns();
    const active = S.runs.find((r) => r.status === 'running' && r.packId === S.pack.id);
    if (active) selectCase(active.caseId, active.runId);
  } catch (e) {
    $('welcome').replaceChildren(h('h1', {}, 'The bench is not reachable.'), h('p', {}, e.message + ' Open Test Bench from the Start menu to start it again.'));
  }
  setInterval(refreshStatus, 5000);
  setInterval(() => { if (!S.run || S.run.status !== 'running') refreshRuns().catch(() => { }); }, 15000);
}
$('quitBtn').addEventListener('click', async () => {
  if (S.status && S.status.busy) { toast('A test is running. Cancel it before closing the bench.'); return; }
  try { await api('/api/quit', { method: 'POST' }); } catch { }
  document.body.replaceChildren(h('main', { class: 'stage' }, h('div', { class: 'empty' }, h('h1', {}, 'The bench is closed.'), h('p', {}, 'Open Test Bench from the Start menu to start it again. Your runs are kept.'))));
});
boot();
