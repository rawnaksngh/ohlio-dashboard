/* Oli-Ohh report insights — reads a region report table and writes 3 key points plus a
   per-row trend (sparkline over the month columns + latest-vs-previous arrow). Recomputes whenever live-sync
   publishes new figures, so the analysis always matches the numbers on screen.

   Page sets window.REPORT_CFG = {
     channel: 'MT Standalone',
     cols: { cov: 1, billed: 2, cases: 3 },                  // cell index in each row
     months: [{ k: 2, m: 'Oct', b: 4, c: 5 }, { k: 1, m: 'Nov', b: 6, c: 7 }, { k: 0, m: 'Dec', b: 8, c: 9 }]   // oldest first
   }
   k = months back from the latest DCR month; when set, the label is read from the page's
   [data-live="dcr.m<k>"] element, so month names follow whichever DCR was published last.
   Markup: a <table class="report"> with body rows; total row has class "total-row";
   last cell of each row is <td class="trend">; insights go in #insights. */
(function () {
  var CFG = window.REPORT_CFG; if (!CFG) return;

  function num(td) {
    if (!td) return NaN;
    var t = (td.textContent || '').replace(/,/g, '').trim();
    if (!t || t === '–' || t === '-') return NaN;
    var m = t.match(/-?\d+(\.\d+)?/); return m ? parseFloat(m[0]) : NaN;
  }
  function f(n, d) { return (Math.round(n * Math.pow(10, d)) / Math.pow(10, d)).toLocaleString('en-IN', { minimumFractionDigits: d, maximumFractionDigits: d }); }
  function cs(n) { return f(n, Math.abs(n) >= 100 ? 0 : (Math.abs(n) >= 10 ? 1 : 2)); }
  function pct(a, b) { return b ? Math.round(a / b * 100) : 0; }
  function change(now, prev, pm) {
    if (prev <= 0 && now <= 0) return { txt: 'flat at nil', dir: 0 };
    if (prev <= 0) return { txt: 'up from nil', dir: 1 };
    var r = now / prev;
    if (r >= 3) return { txt: f(r, r >= 10 ? 0 : 1) + '× ' + pm, dir: 1 };
    var p = Math.round((now - prev) / prev * 100);
    return { txt: (p >= 0 ? '+' : '') + p + '% vs ' + pm, dir: p > 2 ? 1 : (p < -2 ? -1 : 0) };
  }
  function labels() {
    CFG.months.forEach(function (m) {
      if (m.k == null) return;
      var el = document.querySelector('[data-live="dcr.m' + m.k + '"]'), t = el && (el.textContent || '').trim();
      if (t) m.m = t;
    });
  }

  function read() {
    if (CFG.sumTotal) {   // total row = sum of the account rows (no single DCR row holds it)
      var trs = [].slice.call(document.querySelectorAll('table.report tbody tr')), tot = trs.filter(function (t) { return t.classList.contains('total-row'); })[0];
      if (tot) CFG.months.forEach(function (m) {
        var sum = 0; trs.forEach(function (t) { if (t !== tot) { var x = num(t.children[m.c]); if (isFinite(x)) sum += x; } });
        tot.children[m.c].textContent = f(sum, 2).replace(/,/g, '');
      });
    }
    var rows = [], total = null;
    document.querySelectorAll('table.report tbody tr').forEach(function (tr) {
      var c = tr.children, o = {
        tr: tr, name: (c[0].textContent || '').trim(),
        cov: CFG.cols.cov != null ? num(c[CFG.cols.cov]) : NaN, billed: CFG.cols.billed != null ? num(c[CFG.cols.billed]) : NaN, cases: CFG.cols.cases != null ? num(c[CFG.cols.cases]) : NaN,
        mb: CFG.months.map(function (m) { return num(c[m.b]); }),
        mc: CFG.months.map(function (m) { return num(c[m.c]); })
      };
      if (CFG.cols.cases == null) o.cases = o.mc.reduce(function (s, x) { return s + (isFinite(x) ? x : 0); }, 0);
      if (tr.classList.contains('total-row')) total = o; else if (isFinite(o.cov) || (CFG.cols.cov == null && o.mc.some(isFinite))) rows.push(o);
    });
    return { rows: rows, total: total };
  }

  function spark(vals, light) {
    var v = vals.map(function (x) { return isFinite(x) ? x : 0; });
    var max = Math.max.apply(null, v), min = Math.min.apply(null, v.concat(0)), span = (max - min) || 1;
    var W = 40, H = 16, step = W / (v.length - 1);
    var pts = v.map(function (x, i) { return (i * step).toFixed(1) + ',' + (H - 2 - (x - min) / span * (H - 4)).toFixed(1); });
    var col = (light || CFG.theme === 'dark') ? 'rgba(255,255,255,.75)' : '#6b7280';
    var last = pts[pts.length - 1].split(',');
    return '<svg class="spark" viewBox="-2 0 ' + (W + 4) + ' ' + H + '" width="' + (W + 4) + '" height="' + H + '" aria-hidden="true">' +
      '<polyline fill="none" stroke="' + col + '" stroke-width="1.6" stroke-linejoin="round" stroke-linecap="round" points="' + pts.join(' ') + '"/>' +
      '<circle cx="' + last[0] + '" cy="' + last[1] + '" r="2.2" fill="' + col + '"/></svg>';
  }

  function trends(d) {
    d.rows.concat(d.total ? [d.total] : []).forEach(function (o) {
      var t = o.tr.querySelector('td.trend'); if (!t) return;
      var n = o.mc.length, now = o.mc[n - 1], prev = o.mc[n - 2];
      if (!isFinite(now) || !isFinite(prev) || o.mc.every(function (x) { return !x; })) { t.className = 'trend dash'; t.textContent = '–'; return; }
      var up = now > prev + 0.004, down = now < prev - 0.004;
      t.className = 'trend';
      t.innerHTML = '<span class="trend-wrap">' + spark(o.mc, o === d.total) +
        (up ? '<span class="trend-up">&#9650;</span>' : down ? '<span class="trend-down">&#9660;</span>' : '<span class="trend-flat">&#9679;</span>') + '</span>';
      t.title = CFG.months.map(function (m, i) { return m.m + ' ' + cs(o.mc[i] || 0); }).join(' → ') + ' cases';
    });
  }

  function insights(d) {
    var box = document.getElementById('insights'); if (!box || !d.total) return;
    var T = d.total, n = CFG.months.length, M = CFG.months;
    var nowC = T.mc[n - 1], prevC = T.mc[n - 2], nowB = T.mb[n - 1], prevB = T.mb[n - 2];
    var window4 = T.mc.reduce(function (s, x) { return s + (x || 0); }, 0);
    var ch = change(nowC, prevC, M[n - 2].m), pts = [];

    // 1 — Momentum
    var bestI = 0; T.mc.forEach(function (x, i) { if (x > T.mc[bestI]) bestI = i; });
    var p1 = '<b>' + M[n - 1].m + ' so far (month-to-date): ' + cs(nowC) + ' cases</b> (' + ch.txt + ')' + (isFinite(nowB) ? ' from ' + nowB + ' billed store' + (nowB === 1 ? '' : 's') + ' (' + prevB + ' in ' + M[n - 2].m + ')' : '') + '. ';
    var acct = CFG.cols.cov == null;
    var share = acct ? 100 : pct(window4, T.cases);
    if (T.cases > 0 && share < 25) p1 += 'Only ' + cs(window4) + ' of ' + cs(T.cases) + ' all-time cases (' + share + '%) came in ' + M[0].m + '–' + M[n - 1].m + ' — most volume is from earlier months and the channel has stalled.';
    else if (acct) p1 += M[0].m + '→' + M[n - 1].m + ': ' + cs(T.mc[0] || 0) + ' → ' + cs(nowC) + ' cases; best month <b>' + M[bestI].m + '</b>.';
    else p1 += 'Best month in the window: <b>' + M[bestI].m + '</b> (' + cs(T.mc[bestI]) + ' cases); ' + M[0].m + '–' + M[n - 1].m + ' = ' + share + '% of all-time volume.';
    var stalled = T.cases > 0 && share < 25;
    pts.push({ dir: stalled ? -1 : ch.dir, tag: 'Momentum', html: p1 });

    // 2 — Where the volume is / who moved
    var rs = d.rows.filter(function (r) { return isFinite(r.cases); });
    var lead = rs.slice().sort(function (a, b) { return b.cases - a.cases; })[0];
    var mover = rs.map(function (r) { return { r: r, d: (r.mc[n - 1] || 0) - (r.mc[n - 2] || 0) }; })
      .sort(function (a, b) { return Math.abs(b.d) - Math.abs(a.d); })[0];
    if (lead) {
      var p2 = '<b>' + lead.name + ' drives ' + pct(lead.cases, T.cases) + '% of ' + (acct ? M[0].m + '–' + M[n - 1].m + ' ' : '') + 'volume</b> (' + cs(lead.cases) + ' cases)';
      if (mover && Math.abs(mover.d) >= 0.5) p2 += '. Biggest ' + M[n - 2].m + '→' + M[n - 1].m + ' swing: <b>' + mover.r.name + '</b> ' + (mover.d > 0 ? '+' : '') + cs(mover.d) + ' cases (' + cs(mover.r.mc[n - 2] || 0) + ' → ' + cs(mover.r.mc[n - 1] || 0) + ').';
      else p2 += '. No region moved by more than half a case month-on-month.';
      if (pct(lead.cases, T.cases) >= 90 && rs.length > 1) p2 += ' Heavy single-' + (acct ? 'account' : 'region') + ' dependence — the rest are near zero.';
      pts.push({ dir: mover && Math.abs(mover.d) >= 0.5 ? (mover.d > 0 ? 1 : -1) : 0, tag: 'Mix', html: p2 });
    }

    // 3 — Conversion headroom (regions) / account health (channels)
    if (acct) {
      var live = rs.filter(function (r) { return (r.mc[n - 1] || 0) > 0; }).map(function (r) { return r.name; });
      var dormant = rs.filter(function (r) { return !((r.mc[n - 1] || 0) > 0) && r.mc.slice(0, n - 1).some(function (x) { return x > 0; }); }).map(function (r) { return r.name; });
      var risers = rs.filter(function (r) { return (r.mc[n - 1] || 0) > (r.mc[n - 2] || 0) + 0.004; }).length;
      var p3a = '<b>' + live.length + ' of ' + rs.length + ' accounts sold in ' + M[n - 1].m + '</b>' + (live.length ? ' (' + live.join(', ') + ')' : '') + '; ' + risers + ' grew vs ' + M[n - 2].m + '.';
      if (dormant.length) p3a += ' Gone quiet in ' + M[n - 1].m + ': <b>' + dormant.join(', ') + '</b> — sold earlier, nil this month.';
      pts.push({ dir: dormant.length ? -1 : (live.length === rs.length ? 1 : 0), tag: 'Accounts', html: p3a });
      return finish();
    }
    var rate = pct(T.billed, T.cov);
    var gap = rs.filter(function (r) { return isFinite(r.cov) && isFinite(r.billed); })
      .map(function (r) { return { r: r, g: r.cov - r.billed }; }).sort(function (a, b) { return b.g - a.g; })[0];
    var p3 = '<b>' + rate + '% of ' + T.cov.toLocaleString('en-IN') + ' covered stores have ever billed</b>; only ' + pct(nowB, T.cov) + '% billed in ' + M[n - 1].m + '.';
    if (gap && gap.g > 0) p3 += ' Largest unbilled pool: <b>' + gap.r.name + '</b> — ' + gap.g.toLocaleString('en-IN') + ' of ' + gap.r.cov.toLocaleString('en-IN') + ' stores (' + pct(gap.r.billed, gap.r.cov) + '% billed).';
    pts.push({ dir: rate >= 60 ? 1 : (rate < 25 ? -1 : 0), tag: 'Coverage', html: p3 });

    return finish();
    function finish() {
    var verdict = ch.dir > 0 ? ['Growing', 'v-up'] : (ch.dir < 0 ? ['Slowing', 'v-down'] : ['Flat', 'v-flat']);
    if (T.cases > 0 && share < 25) verdict = ['Stalled', 'v-down'];
    box.innerHTML = '<div class="ins-head"><span class="ins-title">Key insights</span><span class="verdict ' + verdict[1] + '">' + CFG.channel + ' · ' + verdict[0] + '</span></div>' +
      '<ol class="ins-list">' + pts.map(function (p) {
        return '<li><span class="ins-tag ' + (p.dir > 0 ? 't-up' : p.dir < 0 ? 't-down' : 't-flat') + '">' + (p.dir > 0 ? '&#9650; ' : p.dir < 0 ? '&#9660; ' : '') + p.tag + '</span><p>' + p.html + '</p></li>';
      }).join('') + '</ol>';
    }
  }

  function css() {
    var s = document.createElement('style');
    s.textContent =
      '#insights{max-width:1080px;margin:0 auto 14px;background:var(--card,#fff);border:1px solid var(--line,#e0dbcf);border-radius:12px;padding:14px 18px 6px}' +
      '.ins-head{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;margin-bottom:6px}' +
      '.ins-title{font-weight:700;font-size:.95rem;letter-spacing:-.01em}' +
      '.verdict{font-size:.7rem;font-weight:700;padding:3px 10px;border-radius:999px;text-transform:uppercase;letter-spacing:.04em}' +
      '.v-up{background:#dcfce7;color:#15803d}.v-down{background:#fee2e2;color:#b91c1c}.v-flat{background:#f1f0eb;color:#6b7280}' +
      '.ins-list{list-style:none;margin:0;padding:0}' +
      '.ins-list li{display:grid;grid-template-columns:92px 1fr;gap:12px;align-items:baseline;padding:9px 0;border-top:1px solid #efece3;font-size:.84rem;line-height:1.45}' +
      '.ins-list li:first-child{border-top:none}' +
      '.ins-list p{margin:0}.ins-list b{font-weight:700}' +
      '.ins-tag{font-size:.68rem;font-weight:700;text-transform:uppercase;letter-spacing:.04em;white-space:nowrap}' +
      '.t-up{color:#15803d}.t-down{color:#c02626}.t-flat{color:#6b7280}' +
      'td.trend{padding-left:4px;padding-right:6px}.trend-wrap{display:inline-flex;align-items:center;gap:4px;justify-content:center}.spark{display:block}' +
      '.trend-flat{color:#9ca3af;font-size:.6rem}' +
      '@media(max-width:560px){.ins-list li{grid-template-columns:1fr;gap:2px}}';
    if (CFG.theme === 'dark') s.textContent +=
      '#insights{background:transparent;border:none;padding:0;margin:0;max-width:none;color:#fff}' +
      '.ins-title{color:inherit}.ins-list li{border-top-color:rgba(255,255,255,.08);color:rgba(255,255,255,.85)}.ins-list b{color:#fff}' +
      '.v-up{background:rgba(0,255,170,.12);color:#3dffb8}.v-down{background:rgba(255,94,94,.14);color:#ff8a8a}.v-flat{background:rgba(255,255,255,.08);color:#c9ced6}' +
      '.t-up,.trend-up{color:#3dffb8}.t-down,.trend-down{color:#ff6b6b}.t-flat{color:#9aa3ad}';
    document.head.appendChild(s);
  }

  function run() { labels(); var d = read(); trends(d); insights(d); }
  css();
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run); else run();
  document.addEventListener('oli-live-update', run);
})();
