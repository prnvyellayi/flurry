// The /board page: the global board, live from /v1/public/global. Handles come from other people,
// so every piece of API text goes in with textContent.
(function () {
  "use strict";
  var F = window.Flurry, el = F.el, make = F.make, MS_DAY = F.MS_DAY;
  var state = { metric: "speed", mode: "all", monday: F.mondayOf(new Date()) };
  var thisMonday = state.monday;

  var explain = {
    speed: "Speed is the typical words per minute of your typing bursts over the week.",
    accuracy: "Accuracy is the share of keystrokes that did not need correcting, weighted by time typing.",
    consistency: "Consistency is the number of days in the week you met your own daily goal."
  };
  var units = { speed: "wpm", accuracy: "accurate", consistency: "met the daily goal" };
  var heads = { speed: "wpm", accuracy: "accuracy", consistency: "goal days" };

  function figure(metric, value) {
    if (metric === "accuracy") return (value * 100).toFixed(1) + "%";
    if (metric === "consistency") return value + (value === 1 ? " day" : " days");
    return value.toFixed(1);
  }
  function two(n) { return n < 10 ? "0" + n : String(n); }
  function mins(value) { return Number(value).toFixed(1); }

  function show(nodes) {
    var box = el("results");
    box.textContent = "";
    [].concat(nodes).forEach(function (n) { box.appendChild(n); });
    box.setAttribute("aria-busy", "false");
    box.classList.remove("stale");
    box.style.minHeight = "";
  }

  function podium(rows) {
    var section = make("section");
    section.setAttribute("aria-label", "Top three");
    var list = make("ol", "podium");
    rows.slice(0, 3).forEach(function (row) {
      var li = make("li");
      var top = make("div", "top");
      var no = make("span", "no");
      no.appendChild(make("span", "sr", "Rank "));
      no.appendChild(document.createTextNode(two(row.rank)));
      top.appendChild(no);
      var cap = make("span", "cap-i");
      cap.setAttribute("aria-hidden", "true");
      top.appendChild(cap);
      li.appendChild(top);
      var who = make("p", "who");
      who.textContent = row.handle;
      li.appendChild(who);
      var val = make("p", "val");
      val.appendChild(make("b", "", figure(state.metric, row.value)));
      val.appendChild(make("span", "", units[state.metric]));
      li.appendChild(val);
      li.appendChild(make("p", "meta", mins(row.active_minutes) + " active min"));
      list.appendChild(li);
    });
    section.appendChild(list);
    return section;
  }

  function table(rows) {
    var section = make("section");
    section.setAttribute("aria-label", "Ranks below third");
    var wrap = make("div", "rank-wrap");
    wrap.tabIndex = 0;
    wrap.setAttribute("role", "region");
    wrap.setAttribute("aria-label", "Ranks 4 and below, scrolls sideways on narrow screens");
    var t = make("table", "rank-table");
    var head = make("tr");
    [["rank", ""], ["handle name", ""], ["active", "num"], [heads[state.metric], "num"]].forEach(function (h) {
      var th = make("th", h[1], h[0]);
      th.scope = "col";
      head.appendChild(th);
    });
    t.appendChild(make("thead")).appendChild(head);
    var body = make("tbody");
    rows.forEach(function (row) {
      var tr = make("tr");
      tr.appendChild(make("td", "rk", two(row.rank)));
      var who = make("th", "", row.handle);
      who.scope = "row";
      tr.appendChild(who);
      tr.appendChild(make("td", "num act", mins(row.active_minutes) + " min"));
      var val = make("td", "num val", figure(state.metric, row.value));
      if (state.metric === "speed") val.appendChild(make("small", "", "wpm"));
      tr.appendChild(val);
      body.appendChild(tr);
    });
    t.appendChild(body);
    wrap.appendChild(t);
    section.appendChild(wrap);
    return section;
  }

  function waitingCard(waiting, minimum) {
    var card = make("section", "waitcard");
    card.setAttribute("aria-label", "Not ranked yet");
    card.appendChild(make("p", "eyebrow", "// not ranked yet · under " + minimum + " active minutes" +
      (state.mode === "all" ? "" : " in this kind of typing") + ", or no figure for this measure"));
    if (!waiting.length) {
      card.appendChild(make("p", "wait-note", "Nobody is waiting for a rank this week."));
      return card;
    }
    var list = make("div", "wait-list");
    waiting.forEach(function (row) {
      var item = make("div");
      var line = make("p");
      line.appendChild(make("span", "", row.handle));
      var active = Number(row.active_minutes);
      line.appendChild(make("span", "", active < minimum ? mins(active) + " / " + minimum + " min" : mins(active) + " min, no figure"));
      item.appendChild(line);
      var ticks = make("div", "ticks");
      ticks.setAttribute("aria-hidden", "true");
      for (var i = 0; i < 5; i++) ticks.appendChild(make("i", active >= i + 1 ? "on" : active > i ? "half" : ""));
      item.appendChild(ticks);
      list.appendChild(item);
    });
    card.appendChild(list);
    return card;
  }

  function title() {
    var node = el("boardTitle");
    if (state.monday === thisMonday) node.textContent = "This week's board. ";
    else if (state.monday === thisMonday - 7 * MS_DAY) node.textContent = "Last week's board. ";
    else node.textContent = "The board for " + F.isoWeek(state.monday) + ". ";
    node.appendChild(make("i", "", "Fun, not prizes."));
  }

  function render(body) {
    var rows = body.rows || [], waiting = body.waiting || [], minimum = body.minimum_active_minutes || 5;
    el("ranked").textContent = " · " + (body.ranked === undefined ? rows.length : body.ranked) + " ranked";
    if (!rows.length && !waiting.length) {
      var current = state.monday === thisMonday;
      var link = make("a", "btn btn-ember", "See how to get on the board");
      link.href = "/#join";
      var detail = "Ranks need " + minimum + " active minutes in the week" + (state.mode === "all" ? "." : ", in this kind of typing.");
      return show(F.notice(current ? "Nobody is on the board for this week yet." : "Nobody was on the board for that week.",
        detail + (current ? " Be the first." : ""), link));
    }
    var parts = [];
    if (rows.length) {
      parts.push(podium(rows));
      var rest = rows.slice(3);
      if (rest.length) parts.push(table(rest));
      else parts.push(make("p", "none", "// nobody below third yet this week" + (state.monday === thisMonday ? "" : " that week")));
    } else {
      parts.push(make("p", "none", "// nobody is ranked yet for this week and measure"));
    }
    parts.push(waitingCard(waiting, minimum));
    show(parts);
  }

  var request = 0;
  function load() {
    var mine = ++request;
    var week = F.isoWeek(state.monday);
    el("weekNo").textContent = "W" + week.split("-W")[1];
    el("weekFull").textContent = week;
    el("next").disabled = state.monday >= thisMonday;
    el("explain").textContent = explain[state.metric];
    el("ranked").textContent = "";
    title();
    var results = el("results");
    results.setAttribute("aria-busy", "true");
    if (results.firstChild && !results.querySelector(".waiting")) {
      // Something is on show: keep it, dimmed, at its height until the answer arrives, so the page
      // does not grow for a loader and then shrink again.
      results.style.minHeight = results.offsetHeight + "px";
      results.classList.add("stale");
    } else {
      results.textContent = "";
      results.appendChild(F.loader("Loading the board…"));
    }
    F.getJSON("/v1/public/global?week=" + week + "&mode=" + state.mode + "&metric=" + state.metric).then(function (result) {
      if (mine !== request) return;
      if (!result.ok) return failed(result.body && result.body.error);
      render(result.body);
    }).catch(function () {
      if (mine === request) failed("Check your connection and try again.");
    });
  }
  function failed(detail) {
    var retry = make("button", "btn btn-line", "Try again");
    retry.type = "button";
    retry.addEventListener("click", load);
    show(F.notice("The board could not be loaded", detail || "", retry));
  }

  el("metric").addEventListener("flurry:tab", function (event) {
    var key = event.detail.tab.getAttribute("data-v");
    if (key === state.metric) return;
    state.metric = key;
    el("results").setAttribute("aria-labelledby", event.detail.tab.id);
    load();
  });
  el("mode").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    state.mode = button.getAttribute("data-v");
    Array.prototype.forEach.call(el("mode").children, function (b) { b.setAttribute("aria-pressed", String(b === button)); });
    load();
  });
  el("prev").addEventListener("click", function () { state.monday -= 7 * MS_DAY; load(); });
  el("next").addEventListener("click", function () { if (state.monday < thisMonday) { state.monday += 7 * MS_DAY; load(); } });
  load();
})();
