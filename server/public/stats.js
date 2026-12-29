// The /stats page: community totals for a week, from /v1/public/stats. Handles come from other
// people, so every piece of API text goes in with textContent.
(function () {
  "use strict";
  var F = window.Flurry, el = F.el, make = F.make, MS_DAY = F.MS_DAY;
  var DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
  var MODES = {
    coding: ["Coding", "#B44BD8"], prose: ["Prose", "#3B82F6"], chat: ["Chat", "#E8863A"], prompting: ["Prompting", "#6D5BE8"],
    browser: ["Browser", "#1FA6B8"], terminal: ["Terminal", "#3FA75B"], other: ["Other", "#7A869A"]
  };
  // Small marks, drawn in the card's own text colour. Static markup only.
  var MARKS = {
    marathoner: '<circle cx="12" cy="13" r="8"/><path d="M12 8.5V13l3 2M9.5 2.5h5"/>',
    wordsmith: '<path d="M4 7h16M4 12h11M4 17h14"/>',
    sharpshooter: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="5"/><circle cx="12" cy="12" r="1" fill="currentColor"/>',
    sprinter: '<path d="M13 2.5 5 13.5h6L10 21.5l9-12h-6z"/>',
    metronome: '<path d="M8 21 10 4h4l2 17zM12 17 16.5 7"/>',
    regular: '<rect x="3.5" y="5" width="17" height="15.5" rx="2.5"/><path d="M3.5 10h17M8 3v4M16 3v4M8.5 15l2.5 2.5 4.5-5"/>',
    polyglot: '<rect x="4" y="4" width="7" height="7" rx="1.5"/><rect x="13" y="4" width="7" height="7" rx="1.5"/><rect x="4" y="13" width="7" height="7" rx="1.5"/><rect x="13" y="13" width="7" height="7" rx="1.5"/>'
  };

  var state = { all: false, monday: F.mondayOf(new Date()), board: "global" };
  // "on the global board", or "at Flam" when a board of one's own is open.
  function where() {
    var name = "";
    ((me && me.boards) || []).forEach(function (b) { if (b.code === state.board && b.code !== "global") name = b.name; });
    return name ? "at " + name : "on the global board";
  }
  var thisMonday = state.monday;

  function label(monday) {
    if (state.all) return "All time · every week so far";
    var range = F.range(monday);
    return monday === thisMonday ? "This week · " + range : "Week of " + range;
  }
  function num(n) { return Math.round(n).toLocaleString(); }
  function duration(minutes) {
    var m = Math.round(minutes);
    return m >= 60 ? Math.floor(m / 60).toLocaleString() + "h " + (m % 60) + "m" : m + "m";
  }
  // A short label for the top of a bar: 45m, 3.4h, 128h.
  function compact(minutes) {
    if (minutes < 60) return Math.round(minutes) + "m";
    var h = minutes / 60;
    return (h >= 100 ? Math.round(h) : h.toFixed(1).replace(/\.0$/, "")) + "h";
  }
  function percent(share) {
    var p = share * 100;
    return (p > 0 && p < 1 ? "<1" : String(Math.round(p))) + "%";
  }
  function svg(inner, size) {
    var s = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    s.setAttribute("width", size); s.setAttribute("height", size);
    s.setAttribute("viewBox", "0 0 24 24"); s.setAttribute("aria-hidden", "true");
    s.setAttribute("fill", "none"); s.setAttribute("stroke", "currentColor");
    s.setAttribute("stroke-width", "2"); s.setAttribute("stroke-linecap", "round"); s.setAttribute("stroke-linejoin", "round");
    s.innerHTML = inner; // fixed strings from MARKS above, never data
    return s;
  }
  function show(nodes, joinCard) {
    var box = el("results");
    box.textContent = "";
    [].concat(nodes).forEach(function (n) { box.appendChild(n); });
    box.setAttribute("aria-busy", "false");
    box.classList.remove("stale");
    box.style.minHeight = "";
    el("join-card").hidden = !joinCard;
  }
  function block(title, sub) {
    var section = make("section", "blk");
    section.appendChild(make("h2", "", title));
    if (sub) section.appendChild(make("p", "sub", sub));
    return section;
  }

  // -- states
  function empty() {
    var link = make("a", "btn btn-ember", "See how to get on the board");
    link.href = "/#join";
    var current = !state.all && state.monday === thisMonday;
    show(F.notice(state.all ? "No stats yet" : current ? "No stats for this week yet" : "No stats for that week",
      current ? "Nobody " + where() + " has sent a day this week. Once someone has, the totals, awards and the week's rhythm appear here. Be the first."
              : "Nobody " + where() + " sent a day in this period.", link), false);
  }
  function failed(detail) {
    var retry = make("button", "btn btn-line", "Try again");
    retry.type = "button";
    retry.addEventListener("click", load);
    show(F.notice("The stats could not be loaded", detail || "", retry), false);
  }

  // -- the stats
  function tiles(data) {
    var t = data.totals;
    var items = [
      ["Typists", num(data.typists), "sharing their totals"],
      ["Words typed", num(t.clean_words), "clean words only"],
      ["Hours of typing", duration(t.active_minutes), "active typing time"],
      ["Typing bursts", num(t.bursts), "runs of steady typing"],
      ["Days on goal", num(t.days_on_goal), "member-days that met a goal"]
    ];
    var grid = make("div", "tiles");
    items.forEach(function (item, i) {
      var tile = make("div", "tile" + (i === 0 ? " hot" : ""));
      tile.appendChild(make("div", "k", "// " + item[0].toLowerCase()));
      tile.appendChild(make("div", "v" + (item[1].length > 6 ? " long" : ""), item[1]));
      tile.appendChild(make("div", "h", item[2]));
      grid.appendChild(tile);
    });
    return grid;
  }
  function figure(award) {
    var v = award.value, unit = award.unit;
    if (award.key === "marathoner") return [duration(v), ""];
    if (unit === "%") return [v.toFixed(1) + "%", ""];
    if (unit === "% variation") return [v.toFixed(1) + "%", " variation"];
    if (unit === "wpm") return [v.toFixed(1), " wpm"];
    if (v === 1) unit = unit.replace(/s$/, "");
    return [num(v), " " + unit];
  }
  function awards(list) {
    if (!list.length) return null;
    var section = block("Awards", "Winners among members with at least 1 active minute.");
    var grid = make("ol", "awards");
    list.forEach(function (award, i) {
      var card = make("li", "award " + (i === 0 ? "a-ember" : i % 2 ? "a-fg" : "a-line"));
      var top = make("div", "top");
      top.appendChild(svg(MARKS[award.key] || "", 24));
      top.appendChild(make("span", "", award.title));
      var f = figure(award);
      var val = make("div", "val", f[0]);
      if (f[1]) val.appendChild(make("small", "", f[1]));
      card.appendChild(top);
      card.appendChild(make("div", "who", award.handle));
      card.appendChild(val);
      card.appendChild(make("p", "blurb", award.blurb + "."));
      grid.appendChild(card);
    });
    section.appendChild(grid);
    return section;
  }
  function modes(list) {
    if (!list.length) return null;
    var section = block("Where the typing went");
    var card = make("div", "card");
    var bar = make("div", "mixbar");
    bar.setAttribute("aria-hidden", "true");
    var legend = make("ul", "legend");
    list.forEach(function (m) {
      var known = MODES[m.mode] || MODES.other;
      var seg = make("i");
      seg.style.flex = m.share + " 1 0";
      seg.style.background = known[1];
      bar.appendChild(seg);
      var li = make("li");
      var sw = make("span", "sw");
      sw.style.background = known[1];
      sw.setAttribute("aria-hidden", "true");
      li.appendChild(sw);
      li.appendChild(make("span", "n", known[0]));
      var parts = [percent(m.share), duration(m.active_minutes)];
      if (typeof m.net_wpm === "number") parts.push(Math.round(m.net_wpm) + " wpm");
      li.appendChild(make("span", "d", parts.join(" · ")));
      legend.appendChild(li);
    });
    card.appendChild(bar);
    card.appendChild(legend);
    section.appendChild(card);
    return section;
  }
  function rhythm(values) {
    var section = block(state.all ? "The weekly rhythm" : "The week's rhythm",
      state.all ? "Active minutes by day of the week, across every week." : "Active minutes on each day, Monday to Sunday.");
    var card = make("div", "card");
    var max = Math.max.apply(null, values), topIndex = values.indexOf(max);
    var chart = make("div", "chart");
    chart.setAttribute("role", "img");
    chart.setAttribute("aria-label", "Active typing by day of the week: " + values.map(function (v, i) {
      return DAYS[i] + " " + duration(v);
    }).join(", ") + ".");
    var days = make("div", "days");
    days.setAttribute("aria-hidden", "true");
    values.forEach(function (v, i) {
      var col = make("div", "col" + (max > 0 && i === topIndex ? " top" : ""));
      col.setAttribute("aria-hidden", "true");
      col.appendChild(make("div", "n", compact(v)));
      var b = make("div", "b");
      b.style.height = Math.max(4, Math.round(max > 0 ? v / max * 150 : 0)) + "px";
      col.appendChild(b);
      chart.appendChild(col);
      days.appendChild(make("div", "", DAYS[i].slice(0, 3)));
    });
    card.appendChild(chart);
    card.appendChild(days);
    section.appendChild(card);
    return section;
  }
  function render(data) {
    el("notice").textContent = data.notice || "";
    if (!data.typists) return empty();
    var parts = [tiles(data), awards(data.awards), modes(data.modes), rhythm(data.weekdays)];
    show(parts.filter(Boolean), true);
  }

  // -- loading. A slow answer to an old request must not replace a newer one.
  var request = 0;
  function load() {
    var mine = ++request;
    el("weekLabel").textContent = label(state.monday);
    el("prev").disabled = state.all;
    el("next").disabled = state.all || state.monday >= thisMonday;
    var box = el("results");
    box.setAttribute("aria-busy", "true");
    if (box.firstChild && !box.querySelector(".waiting")) {
      // Keep what is on show, dimmed, at its height until the answer arrives.
      box.style.minHeight = box.offsetHeight + "px";
      box.classList.add("stale");
    } else {
      box.textContent = "";
      box.appendChild(F.loader("Loading the stats…"));
    }
    el("join-card").hidden = true;
    var source = state.board === "global" ? "/v1/public/stats" : "/v1/web/stats/" + encodeURIComponent(state.board);
    F.getJSON(source + "?week=" + (state.all ? "all" : F.isoWeek(state.monday))).then(function (result) {
      if (mine !== request) return;
      if (!result.ok && state.board !== "global" && (result.status === 401 || result.status === 403)) {
        // Signed out elsewhere, or no longer on that board: back to everyone's stats, and say so.
        pick("global");
        return note(result.status === 401 ? "You were signed out" : "Those stats are closed to you now", "Here are the global stats.");
      }
      if (!result.ok) return failed(result.body && result.body.error);
      render(result.body);
    }).catch(function () {
      if (mine === request) failed("Check your connection and try again.");
    });
  }

  el("span").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    state.all = button.getAttribute("data-v") === "all";
    if (!state.all) state.monday = thisMonday;
    Array.prototype.forEach.call(el("span").children, function (b) { b.setAttribute("aria-pressed", String(b === button)); });
    load();
  });
  el("prev").addEventListener("click", function () { if (!state.all) { state.monday -= 7 * MS_DAY; load(); } });
  el("next").addEventListener("click", function () { if (!state.all && state.monday < thisMonday) { state.monday += 7 * MS_DAY; load(); } });

  // -- whose stats: everyone's, or those of a board you are on. Signing in is on the Board page; this
  // page asks who is looking and offers the same switch. The choice is shared with the Board page.
  var me = null;
  function remembered() { try { return localStorage.getItem("flurry-board") || ""; } catch (e) { return ""; } }
  function note(title, detail, actions) {
    var box = el("acctNote");
    box.textContent = "";
    if (!title) return;
    var card = make("div", "note-card");
    card.appendChild(make("h2", "", title));
    if (detail) card.appendChild(make("p", "", detail));
    if (actions && actions.length) {
      var row = make("div", "acts");
      actions.forEach(function (a) { row.appendChild(a); });
      card.appendChild(row);
    }
    var x = make("button", "x", "×");
    x.type = "button";
    x.setAttribute("aria-label", "Dismiss");
    x.addEventListener("click", function () { box.textContent = ""; });
    card.appendChild(x);
    box.appendChild(card);
  }
  function pick(code) {
    state.board = code;
    try { localStorage.setItem("flurry-board", code); } catch (e) { /* private window */ }
    var name = "";
    ((me && me.boards) || []).forEach(function (b) { if (b.code === code && code !== "global") name = b.name; });
    el("statsName").textContent = name ? name + " stats." : "Stats.";
    Array.prototype.forEach.call(el("boards").children, function (b) { b.setAttribute("aria-pressed", String(b.getAttribute("data-v") === code)); });
    load();
  }
  function chip(label, value, locked) {
    var b = make("button", locked ? "locked" : "", label);
    b.type = "button";
    b.setAttribute("data-v", value);
    b.setAttribute("aria-pressed", "false");
    el("boards").appendChild(b);
  }
  el("boards").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    var value = button.getAttribute("data-v");
    if (value === "?signin") {
      var titles = { github: "Continue with GitHub", google: "Continue with Google" };
      return note("Sign in to see your organisation's stats", "Use the account you chose in Flurry's setup. You come back by way of the Board page.",
        ((me && me.providers) || []).map(function (name, index) {
          var a = make("a", "btn " + (index === 0 ? "btn-ember" : "btn-line"), titles[name]);
          a.href = "/v1/auth/web/" + name;
          return a;
        }));
    }
    if (value === "?none") return note("You're not in an organisation yet", "Pick one, or start yours, with flurry board org in Terminal.");
    if (value.indexOf("?pending:") === 0) return note("Waiting to be let in", "An admin of " + value.slice(9) + " has not let you in yet.");
    if (value === state.board) return;
    note("");
    pick(value);
  });
  var waitsForAccount = remembered() !== "" && remembered() !== "global";
  fetch("/v1/web/me", { credentials: "same-origin" }).then(function (r) { return r.json(); }).then(function (body) {
    me = body && typeof body === "object" ? body : null;
    if (!me || !me.signed_in) {
      chip("your organisation", "?signin", true);
      if (waitsForAccount) load();
      return;
    }
    var mine = (me.boards || []).filter(function (b) { return b.code !== "global"; });
    mine.sort(function (a, b) { return (b.org ? 1 : 0) - (a.org ? 1 : 0); });
    // Up to five organisations, then private boards while there is room.
    mine = mine.slice(0, 6);
    mine.forEach(function (b) { chip(b.name, b.role === "pending" ? "?pending:" + b.name : b.code, b.role === "pending"); });
    if (!mine.some(function (b) { return b.org; })) chip("your organisation", "?none", true);
    el("who").appendChild(document.createTextNode("signed in as "));
    el("who").appendChild(make("b", "", me.handle));
    var last = remembered();
    var open = mine.filter(function (b) { return b.role !== "pending" && b.code === last; })[0];
    if (open) pick(open.code); else if (waitsForAccount) load();
  }).catch(function (error) {
    if (window.console) console.error("Flurry: could not read who is signed in", error);
    if (waitsForAccount) load();
  });
  if (waitsForAccount) {
    el("results").textContent = "";
    el("results").appendChild(F.loader("Loading the stats…"));
  } else {
    load();
  }
})();
