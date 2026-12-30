// The /analytics page: what gets used on the site, for the people who run it. Counts of views,
// visits and clicks by day and page, from /v1/web/analytics, which answers only for a signed-in owner.
(function () {
  "use strict";
  var F = window.Flurry, el = F.el, make = F.make;
  var days = 14;

  function show(nodes) {
    var box = el("results");
    box.textContent = "";
    box.removeAttribute("aria-busy");
    nodes.forEach(function (n) { box.appendChild(n); });
  }
  function table(title, heads, rows) {
    var section = make("section", "stat-block");
    section.appendChild(make("h2", "", title));
    var wrap = make("div", "rank-wrap"), t = make("table", "rank-table"), head = make("tr");
    heads.forEach(function (h, i) { var th = make("th", i ? "num" : "", h); th.scope = "col"; head.appendChild(th); });
    t.appendChild(make("thead")).appendChild(head);
    var body = make("tbody");
    rows.forEach(function (row) {
      var tr = make("tr");
      row.forEach(function (cell, i) { tr.appendChild(make("td", i ? "num act" : "act", String(cell))); });
      body.appendChild(tr);
    });
    if (!rows.length) {
      var tr = make("tr"), td = make("td", "act", "Nothing yet.");
      td.colSpan = heads.length;
      tr.appendChild(td);
      body.appendChild(tr);
    }
    t.appendChild(body);
    wrap.appendChild(t);
    section.appendChild(wrap);
    return section;
  }
  // New sign-ups for each day, as bars: one measure, one colour. The day someone signed up is
  // kept from 30 Dec 2026 on; before that the first day they sent stands in, drawn paler.
  function signupChart(signups, until) {
    var section = make("section", "stat-block");
    section.appendChild(make("h2", "", "New sign-ups"));
    var byDay = {};
    signups.by_day.forEach(function (d) { byDay[d.day] = d; });
    var recent = 0, edge = new Date(until + "T00:00:00Z");
    edge.setUTCDate(edge.getUTCDate() - (days - 1));
    signups.by_day.forEach(function (d) { if (d.day >= edge.toISOString().slice(0, 10)) recent += d.n; });
    var hero = make("p", "su-hero");
    hero.appendChild(make("strong", "", String(signups.total)));
    hero.appendChild(make("span", "", " signed up in all · " + recent + " in the last " + days + " days"));
    section.appendChild(hero);
    if (!signups.by_day.length) {
      section.appendChild(make("p", "su-note", "Nobody has signed up yet."));
      return section;
    }
    // Every day from the first sign-up to today, at most the last 90, so quiet days show as gaps.
    var list = [], day = new Date(signups.by_day[0].day + "T00:00:00Z"), end = new Date(until + "T00:00:00Z");
    while (day <= end) { list.push(day.toISOString().slice(0, 10)); day.setUTCDate(day.getUTCDate() + 1); }
    list = list.slice(-90);
    var top = Math.max.apply(null, list.map(function (d) { return byDay[d] ? byDay[d].n : 0; }).concat([1]));
    var plot = make("div", "su-plot"), tip = make("div", "su-tip");
    plot.setAttribute("role", "img");
    plot.setAttribute("aria-label", "New sign-ups per day from " + list[0] + " to " + list[list.length - 1] + "; the most in one day is " + top + ". The table below has every day.");
    tip.hidden = true;
    plot.appendChild(make("span", "su-top", String(top)));
    var bars = make("div", "su-bars");
    list.forEach(function (d) {
      var entry = byDay[d], n = entry ? entry.n : 0;
      var col = make("div", "su-col"), bar = make("i", n ? (entry.guessed === n ? "su-bar guess" : "su-bar") : "su-bar zero");
      bar.style.height = n ? Math.max(4, Math.round(n / top * 100)) + "%" : "2px";
      col.appendChild(bar);
      col.tabIndex = 0;
      function show() {
        tip.textContent = d + " · " + n + (n === 1 ? " sign-up" : " sign-ups") + (entry && entry.guessed ? " (" + (entry.guessed === n ? "day estimated" : entry.guessed + " estimated") + ")" : "");
        tip.hidden = false;
        var box = plot.getBoundingClientRect(), at = col.getBoundingClientRect();
        tip.style.left = Math.min(Math.max(0, at.left - box.left + at.width / 2 - tip.offsetWidth / 2), box.width - tip.offsetWidth) + "px";
      }
      col.addEventListener("mouseenter", show);
      col.addEventListener("focus", show);
      col.addEventListener("mouseleave", function () { tip.hidden = true; });
      col.addEventListener("blur", function () { tip.hidden = true; });
      bars.appendChild(col);
    });
    plot.appendChild(bars);
    plot.appendChild(tip);
    section.appendChild(plot);
    var axis = make("div", "su-axis");
    axis.appendChild(make("span", "", list[0]));
    axis.appendChild(make("span", "", list[list.length - 1]));
    section.appendChild(axis);
    var guessed = signups.by_day.reduce(function (sum, d) { return sum + d.guessed; }, 0), notes = [];
    if (guessed) notes.push("Paler bars are estimates: " + guessed + " signed up before the day was recorded, and are placed on the first day they sent typing.");
    if (signups.unknown) notes.push(signups.unknown + " more signed up before then and never sent a day, so they are in the total and not on the chart.");
    if (notes.length) section.appendChild(make("p", "su-note", notes.join(" ")));
    return section;
  }
  function render(data) {
    el("range").textContent = "// " + data.since + " to " + data.until;
    var byDay = {}, byPage = {}, clicks = {}, copies = 0, copiesBy = {};
    // The install command copied, by the button or by hand. "copy:copy" is how the button was named at first.
    function isCopy(event) { return event === "click:copy-install" || event === "click:copy:copy"; }
    data.hits.forEach(function (h) {
      var d = byDay[h.day] = byDay[h.day] || { visit: 0, view: 0, click: 0, copy: 0 };
      if (isCopy(h.event)) { d.copy += h.n; copies += h.n; copiesBy[h.page] = (copiesBy[h.page] || 0) + h.n; }
      var p = byPage[h.page] = byPage[h.page] || { visit: 0, view: 0, click: 0 };
      var kind = h.event === "view" || h.event === "visit" ? h.event : "click";
      d[kind] += h.n;
      p[kind] += h.n;
      if (kind === "click") {
        var key = h.page + "  " + h.event.slice(6);
        clicks[key] = (clicks[key] || 0) + h.n;
      }
    });
    var total = { visit: 0, view: 0, click: 0 };
    Object.keys(byDay).forEach(function (d) { total.visit += byDay[d].visit; total.view += byDay[d].view; total.click += byDay[d].click; });
    var top = Object.keys(clicks).sort(function (a, b) { return clicks[b] - clicks[a] || (a < b ? -1 : 1); }).slice(0, 60);
    var signups = data.signups || { total: 0, unknown: 0, by_day: [] };
    show([
      signupChart(signups, data.until),
      table("Sign-ups by day", ["day", "sign-ups", "estimated"],
        signups.by_day.slice().reverse().map(function (d) { return [d.day, d.n, d.guessed]; })),
      table("In all", ["", "visits", "page views", "clicks", "install command copied"], [["last " + days + " days", total.visit, total.view, total.click, copies]]),
      table("Install command copied", ["from page", "times"], Object.keys(copiesBy).sort().map(function (p) { return [p, copiesBy[p]]; })),
      table("What gets pressed", ["page and thing", "clicks"], top.map(function (k) { return [k, clicks[k]]; })),
      table("By page", ["page", "visits", "page views", "clicks"],
        Object.keys(byPage).sort(function (a, b) { return byPage[b].view - byPage[a].view; }).map(function (p) { return [p, byPage[p].visit, byPage[p].view, byPage[p].click]; })),
      table("By day", ["day", "visits", "page views", "clicks", "install copied"],
        Object.keys(byDay).sort().reverse().map(function (d) { return [d, byDay[d].visit, byDay[d].view, byDay[d].click, byDay[d].copy]; }))
    ]);
  }
  function load() {
    el("results").setAttribute("aria-busy", "true");
    F.getJSON("/v1/web/analytics?days=" + days).then(function (result) {
      if (result.ok) return render(result.body);
      var link = make("a", "btn btn-ember", "Go to the Board page");
      link.href = "/board";
      show([F.notice(result.status === 401 ? "Sign in first" : "This page is for the people who run the site",
        result.status === 401 ? "Sign in on the Board page, then come back here." : (result.body && result.body.error) || "", link)]);
    }).catch(function () {
      show([F.notice("The counts could not be loaded", "Check your connection and try again.")]);
    });
  }
  el("days").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    days = Number(button.getAttribute("data-v"));
    Array.prototype.forEach.call(el("days").children, function (b) { b.setAttribute("aria-pressed", String(b === button)); });
    load();
  });
  load();
})();
