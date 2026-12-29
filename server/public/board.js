// The /board page: the global board, live from /v1/public/global, and, for someone signed in on the
// website, the boards they are on, from /v1/web. Handles and board names come from other people, so
// every piece of API text goes in with textContent.
(function () {
  "use strict";
  var F = window.Flurry, el = F.el, make = F.make, MS_DAY = F.MS_DAY;
  // The board is ranked over a day, a week or a month. `at` is the UTC midnight the period starts on.
  function startOf(period, time) {
    var d = new Date(time);
    if (period === "week") return F.mondayOf(d);
    if (period === "month") return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1);
    return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate());
  }
  function step(period, at, by) {
    if (period === "week") return at + by * 7 * MS_DAY;
    if (period === "day") return at + by * MS_DAY;
    var d = new Date(at);
    return Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + by, 1);
  }
  function pad2(n) { return n < 10 ? "0" + n : String(n); }
  // The period as the service names it: 2026-W52, 2026-12-21 or 2026-12.
  function keyOf(period, at) {
    if (period === "week") return F.isoWeek(at);
    var d = new Date(at), month = d.getUTCFullYear() + "-" + pad2(d.getUTCMonth() + 1);
    return period === "month" ? month : month + "-" + pad2(d.getUTCDate());
  }
  function shortLabel(period, at) {
    if (period === "week") return "W" + F.isoWeek(at).split("-W")[1];
    var options = period === "month" ? { month: "short", year: "numeric", timeZone: "UTC" } : { day: "numeric", month: "short", timeZone: "UTC" };
    return new Intl.DateTimeFormat(undefined, options).format(new Date(at));
  }
  var now = Date.now();
  // The month is the board people land on; the day and the week are a click away.
  // Two boards share the page: typing, and voice. `metric` is the measure on show; each board
  // remembers its own, so going back to one finds it as it was left.
  var state = { metric: "speed", mode: "all", period: "month", at: startOf("month", now), board: "global",
                kind: "typing", typingMetric: "speed", voiceMetric: "voice_saved" };
  function current() { return startOf(state.period, now); }
  var words = {
    day: { noun: "day", here: "today", this_: "Today's board. ", last: "Yesterday's board. ", that: "that day" },
    week: { noun: "week", here: "this week", this_: "This week's board. ", last: "Last week's board. ", that: "that week" },
    month: { noun: "month", here: "this month", this_: "This month's board. ", last: "Last month's board. ", that: "that month" }
  };
  // Who is looking, when the link says so (`flurry board` prints it with ?you=): their row is marked.
  var you = "";
  try { you = (new URLSearchParams(location.search).get("you") || "").toLowerCase(); } catch (e) { you = ""; }

  function explain(metric) {
    var noun = words[state.period].noun;
    if (metric === "speed") return "Speed is the typical words per minute of your typing bursts over the " + noun + ".";
    if (metric === "accuracy") return "Accuracy is the share of keystrokes that did not need correcting, weighted by time typing.";
    if (metric === "voice") return "Minutes spoken is the time you spent dictating over the " + noun + ": how long a dictation app's microphone was on before it typed for you. Flurry never hears it.";
    if (metric === "voice_count") return "Dictations is how many times a dictation app typed for you over the " + noun + ".";
    if (metric === "voice_avg") return "Average length is the seconds one dictation lasted, over the " + noun + ".";
    if (metric === "voice_days") return state.period === "day" ? "Days is whether you dictated that day." : "Days is how many days in the " + noun + " you dictated.";
    if (metric === "voice_saved") return "Time saved is the main voice ranking: how much longer typing your dictated words would have taken at your own speed over the last 30 days, less the time you spent speaking and fixing. Words are counted for people who turned that on; for everyone else they are reckoned at 150 a minute and the figure is marked ≈.";
    if (metric === "voice_faster") return "Faster by voice is your words a minute by voice, after fixes, over your typing speed in the last 30 days. Marked ≈ where the words are reckoned, not counted.";
    if (metric === "voice_speed") return "Voice speed is words a minute while speaking. It lists only people who turned on word counting, so every figure here is measured.";
    if (metric === "voice_fix") return "Fix rate is the delete keys pressed within 30 seconds of a dictation, for each 100 words dictated. Fewest first.";
    if (metric === "voice_share") return "Voice share is how much of your time speaking or typing over the " + noun + " was speaking.";
    return state.period === "day" ? "Consistency is whether you typed that day."
      : "Consistency is the number of days in the " + noun + " you typed on. The squares show which.";
  }
  var units = { speed: "wpm", accuracy: "accurate", consistency: "typed on", voice: "min spoken",
                voice_count: "dictations", voice_avg: "sec each", voice_days: "days dictated", voice_saved: "min saved",
                voice_faster: "faster than typing", voice_speed: "wpm by voice", voice_fix: "fixes per 100 words", voice_share: "by voice" };
  var heads = { speed: "wpm", accuracy: "accuracy", consistency: "days typed", voice: "min spoken",
                voice_count: "dictations", voice_avg: "sec each", voice_days: "days", voice_saved: "min saved",
                voice_faster: "× faster", voice_speed: "wpm", voice_fix: "fixes / 100 words", voice_share: "by voice" };
  // Figures built on words carry ≈ unless every word behind them was counted on that person's Mac.
  var wordBuilt = { voice_saved: true, voice_faster: true, voice_fix: true };
  function approx(row) { return wordBuilt[state.metric] && row && row.measured === false ? "≈ " : ""; }
  // The voice board has no kinds of typing, no second figure and no minimum of typing.
  function isVoice() { return state.kind === "voice"; }
  // Beside a voice figure: how many dictations it comes from, or on the dictations measure the minutes.
  function besideVoice(row) {
    return state.metric === "voice_count" ? (Number(row.minutes) || 0).toFixed(1) + " min" : dictations(row);
  }
  function dictations(row) { var n = Number(row.dictations) || 0; return n + (n === 1 ? " dictation" : " dictations"); }

  function figure(metric, value) {
    if (metric === "accuracy") return (value * 100).toFixed(1) + "%";
    if (metric === "consistency") return value + (value === 1 ? " day" : " days");
    if (metric === "voice_count" || metric === "voice_days") return String(value);
    if (metric === "voice_faster") return value.toFixed(1) + "×";
    if (metric === "voice_share") return (value * 100).toFixed(1) + "%";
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

  // The profile picture beside a name: the person's GitHub or Google picture, passed on by this site,
  // over a tile with their initial in one of the site's own colours, which shows until the picture
  // loads and stays when there is none.
  function avatar(row, size) {
    var name = String(row.handle), sum = 0;
    for (var i = 0; i < name.length; i++) sum = (sum * 31 + name.charCodeAt(i)) % 997;
    var box = make("span", "av t" + (sum % 5) + (size ? " " + size : ""));
    box.setAttribute("aria-hidden", "true");
    box.appendChild(make("b", "", name.charAt(0).toUpperCase()));
    if (row.picture) {
      var img = document.createElement("img");
      img.alt = "";
      img.decoding = "async";
      img.loading = "lazy";
      img.addEventListener("load", function () { box.classList.add("has"); });
      img.addEventListener("error", function () { if (img.parentNode) img.parentNode.removeChild(img); });
      img.src = "/v1/public/avatar/" + encodeURIComponent(name);
      box.appendChild(img);
    }
    return box;
  }

  function isYou(row) { return you !== "" && String(row.handle).toLowerCase() === you; }
  // The figure shown beside the one the board is ranked by: accuracy, or speed when accuracy ranks it.
  function second(row) {
    if (state.metric === "accuracy") {
      return typeof row.speed === "number" ? { head: "wpm", text: row.speed.toFixed(1) + " wpm" } : null;
    }
    return typeof row.accuracy === "number" ? { head: "accuracy", text: (row.accuracy * 100).toFixed(1) + "%" } : null;
  }
  // One square per day of the period, lit on the days with typing.
  function daySquares(days) {
    var box = make("span", "dsq" + (days.length > 7 ? " m" : ""));
    var typed = days.filter(Boolean).length;
    box.setAttribute("role", "img");
    box.setAttribute("aria-label", "Typed on " + typed + " of " + days.length + " days");
    days.forEach(function (on) { box.appendChild(make("i", on ? "on" : "")); });
    return box;
  }
  // The move since the period before: up, down, the same, or new to the ranks.
  function movement(row) {
    var cell = make("td", "num mv");
    if (row.previous_rank === undefined) return cell;
    if (row.previous_rank === null) { cell.appendChild(make("span", "newchip", "new")); return cell; }
    var by = row.previous_rank - row.rank;
    if (by === 0) { cell.textContent = "—"; cell.appendChild(make("span", "sr", " no change")); return cell; }
    cell.className += by > 0 ? " up" : " down";
    cell.appendChild(make("span", "sr", by > 0 ? "Up " : "Down "));
    cell.appendChild(document.createTextNode((by > 0 ? "▲ " : "▼ ") + Math.abs(by)));
    return cell;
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
      who.appendChild(avatar(row, "l"));
      who.appendChild(make("span", "", row.handle));
      if (isYou(row)) who.appendChild(make("span", "youmark", "← you"));
      li.appendChild(who);
      var val = make("p", "val");
      val.appendChild(make("b", "", approx(row) + figure(state.metric, row.value)));
      val.appendChild(make("span", "", units[state.metric]));
      li.appendChild(val);
      var other = second(row);
      li.appendChild(make("p", "meta", isVoice() ? besideVoice(row) : mins(row.active_minutes) + " active min" + (other ? " · " + other.text : "")));
      list.appendChild(li);
    });
    section.appendChild(list);
    return section;
  }

  // Each person's strongest of the three figures a row shows: the one they place highest in among
  // everyone ranked. A tie goes to the measure being ranked, then the second figure, then active time.
  var strongest = {};
  function otherNumber(row) { return state.metric === "accuracy" ? row.speed : row.accuracy; }
  function findStrongest(rows) {
    strongest = {};
    if (isVoice()) return;
    var reads = [["val", function (r) { return r.value; }], ["other", otherNumber], ["act", function (r) { return r.active_minutes; }]];
    rows.forEach(function (row) {
      var bestPlace = Infinity, bestKey = "";
      reads.forEach(function (read) {
        var mine = read[1](row);
        if (typeof mine !== "number") return;
        var place = 1 + rows.filter(function (r) { var theirs = read[1](r); return typeof theirs === "number" && theirs > mine; }).length;
        if (place < bestPlace) { bestPlace = place; bestKey = read[0]; }
      });
      strongest[row.handle] = bestKey;
    });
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
    var detailed = rows.some(function (r) { return Array.isArray(r.days); });
    var showDays = detailed && state.period !== "day";
    var otherHead = detailed && !isVoice() ? (state.metric === "accuracy" ? "wpm" : "accuracy") : null;
    var columns = [["rank", ""], ["handle name", ""]];
    if (showDays) columns.push([state.period === "week" ? "mon → sun" : "1st → last", ""]);
    columns.push([isVoice() ? (state.metric === "voice_count" ? "min spoken" : "dictations") : "active", "num"]);
    if (otherHead) columns.push([otherHead, "num"]);
    columns.push([heads[state.metric], "num"]);
    if (detailed) columns.push(["vs last", "num"]);
    columns.forEach(function (h) {
      var th = make("th", h[1], h[0]);
      th.scope = "col";
      head.appendChild(th);
    });
    t.appendChild(make("thead")).appendChild(head);
    var body = make("tbody");
    rows.forEach(function (row) {
      var tr = make("tr", isYou(row) ? "you" : "");
      var top = strongest[row.handle];
      tr.appendChild(make("td", "rk", two(row.rank)));
      var who = make("th", "");
      var inner = make("span", "wname");
      inner.appendChild(avatar(row));
      inner.appendChild(make("span", "", row.handle));
      if (isYou(row)) inner.appendChild(make("span", "youmark", "← you"));
      who.appendChild(inner);
      who.scope = "row";
      tr.appendChild(who);
      if (showDays) {
        var days = make("td", "dy");
        if (Array.isArray(row.days)) days.appendChild(daySquares(row.days));
        tr.appendChild(days);
      }
      tr.appendChild(make("td", "num act" + (top === "act" ? " best" : ""), isVoice() ? (state.metric === "voice_count" ? (Number(row.minutes) || 0).toFixed(1) : String(Number(row.dictations) || 0)) : mins(row.active_minutes) + " min"));
      if (otherHead) {
        var other = second(row), cell = make("td", "num act");
        var chip = make("span", "chip" + (top === "other" ? " hi" : ""), other ? other.text.replace(" wpm", "") : "–");
        cell.appendChild(chip);
        tr.appendChild(cell);
      }
      var val = make("td", "num val" + (top === "val" ? " best" : ""), approx(row) + figure(state.metric, row.value));
      if (state.metric === "speed") val.appendChild(make("small", "", "wpm"));
      tr.appendChild(val);
      if (detailed) tr.appendChild(movement(row));
      body.appendChild(tr);
    });
    t.appendChild(body);
    wrap.appendChild(t);
    section.appendChild(wrap);
    if (!isVoice()) section.appendChild(make("p", "best-note", "// in colour: each person's strongest figure, against everyone ranked"));
    return section;
  }

  function waitingCard(waiting, minimum) {
    var card = make("section", "waitcard");
    card.setAttribute("aria-label", "Not ranked yet");
    card.appendChild(make("p", "eyebrow", "// not ranked yet · under " + minimum + " active minute" + (minimum === 1 ? "" : "s") +
      (state.mode === "all" ? "" : " in this kind of typing") + ", or no figure for this measure"));
    if (!waiting.length) {
      card.appendChild(make("p", "wait-note", "Nobody is waiting for a rank " + (state.at === current() ? words[state.period].here : words[state.period].that) + "."));
      return card;
    }
    var list = make("div", "wait-list");
    waiting.forEach(function (row) {
      var item = make("div");
      var line = make("p");
      var name = make("span", "wname");
      name.appendChild(avatar(row, "s"));
      name.appendChild(make("span", "", row.handle));
      line.appendChild(name);
      var active = Number(row.active_minutes);
      line.appendChild(make("span", "", active < minimum ? mins(active) + " / " + minimum + " min" : mins(active) + " min, no figure"));
      item.appendChild(line);
      var ticks = make("div", "ticks");
      ticks.setAttribute("aria-hidden", "true");
      // Five ticks for the way to the minimum, whatever the minimum is.
      for (var i = 0; i < 5; i++) ticks.appendChild(make("i", active >= minimum * (i + 1) / 5 ? "on" : active > minimum * i / 5 ? "half" : ""));
      item.appendChild(ticks);
      list.appendChild(item);
    });
    card.appendChild(list);
    return card;
  }

  function title() {
    var node = el("boardTitle"), w = words[state.period];
    if (state.at === current()) node.textContent = w.this_;
    else if (state.at === step(state.period, current(), -1)) node.textContent = w.last;
    else node.textContent = "The board for " + (state.period === "week" ? F.isoWeek(state.at) : shortLabel(state.period, state.at)) + ". ";
    if (isVoice()) node.textContent = node.textContent.replace("board", "voice board");
    node.appendChild(make("i", "", isVoice() ? "Spoken, not typed." : "Fun, not prizes."));
  }

  function render(body) {
    var rows = body.rows || [], waiting = body.waiting || [], minimum = body.minimum_active_minutes || 1;
    el("ranked").textContent = " · " + (body.ranked === undefined ? rows.length : body.ranked) + " ranked";
    var w = words[state.period], isCurrent = state.at === current();
    if (!rows.length && isVoice()) {
      return show(F.notice(isCurrent ? "Nobody is on this one " + w.here + " yet." : "Nobody was on this one " + w.that + ".",
        state.metric === "voice_speed" ? "It lists people who turned on word counting: in the app's Voice page, or with flurry voice words on."
          : state.metric === "voice_saved" || state.metric === "voice_faster" ? "It lists people who dictated and have typed in the last 30 days, so there is a typing speed to compare with."
          : "When a dictation app such as Wispr Flow or Willow types for you, Flurry counts it and you appear here."));
    }
    if (!rows.length && !waiting.length) {
      var link = make("a", "btn btn-ember", "See how to get on the board");
      link.href = "/#join";
      var detail = "Ranks need " + minimum + " active minute" + (minimum === 1 ? "" : "s") + " in the " + w.noun + (state.mode === "all" ? "." : ", in this kind of typing.");
      return show(F.notice(isCurrent ? "Nobody is on the board for " + w.here + " yet." : "Nobody was on the board for " + w.that + ".",
        detail + (isCurrent ? " Be the first." : ""), link));
    }
    var parts = [];
    findStrongest(rows);
    if (rows.length) {
      parts.push(podium(rows));
      var rest = rows.slice(3);
      if (rest.length) parts.push(table(rest));
      else parts.push(make("p", "none", "// nobody below third " + (isCurrent ? "yet " + w.here : w.that)));
    } else {
      parts.push(make("p", "none", "// nobody is ranked yet for " + (isCurrent ? w.here : w.that) + " and this measure"));
    }
    if (!isVoice()) parts.push(waitingCard(waiting, minimum));
    show(parts);
  }

  var request = 0;
  function load() {
    var mine = ++request;
    var key = keyOf(state.period, state.at);
    el("weekNo").textContent = shortLabel(state.period, state.at);
    el("weekFull").textContent = key;
    el("next").disabled = state.at >= current();
    el("prev").setAttribute("aria-label", "Earlier " + words[state.period].noun);
    el("next").setAttribute("aria-label", "Later " + words[state.period].noun);
    el("explain").textContent = explain(state.metric);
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
    var source = state.board === "global" ? "/v1/public/global" : "/v1/web/boards/" + encodeURIComponent(state.board);
    // Dictation has no kinds of typing: the row of them is put away while Voice is open.
    el("mode").hidden = isVoice();
    el("metric").hidden = isVoice();
    el("vmetric").hidden = !isVoice();
    F.getJSON(source + "?" + state.period + "=" + key + "&mode=" + (isVoice() ? "all" : state.mode) + "&metric=" + state.metric).then(function (result) {
      if (mine !== request) return;
      if (!result.ok && state.board !== "global" && (result.status === 401 || result.status === 403)) return lostBoard(result.status);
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

  function pickMetric(event) {
    var key = event.detail.tab.getAttribute("data-v");
    if (key === state.metric) return;
    state.metric = key;
    if (isVoice()) state.voiceMetric = key; else state.typingMetric = key;
    el("results").setAttribute("aria-labelledby", event.detail.tab.id);
    load();
  }
  el("metric").addEventListener("flurry:tab", pickMetric);
  el("vmetric").addEventListener("flurry:tab", pickMetric);
  // Typing or voice: two boards, each with its own measures.
  function setKind(kind) {
    state.kind = kind;
    state.metric = kind === "voice" ? state.voiceMetric : state.typingMetric;
    Array.prototype.forEach.call(el("kind").children, function (b) { b.setAttribute("aria-pressed", String(b.getAttribute("data-v") === kind)); });
    el("results").setAttribute("aria-labelledby", "tab-" + state.metric);
  }
  el("kind").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button || button.getAttribute("data-v") === state.kind) return;
    setKind(button.getAttribute("data-v"));
    load();
  });
  el("mode").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    state.mode = button.getAttribute("data-v");
    Array.prototype.forEach.call(el("mode").children, function (b) { b.setAttribute("aria-pressed", String(b === button)); });
    load();
  });
  el("prev").addEventListener("click", function () { state.at = step(state.period, state.at, -1); load(); });
  el("next").addEventListener("click", function () { if (state.at < current()) { state.at = step(state.period, state.at, 1); load(); } });
  el("period").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button || button.getAttribute("data-v") === state.period) return;
    state.period = button.getAttribute("data-v");
    // Each switch lands on the period that holds today.
    state.at = current();
    Array.prototype.forEach.call(el("period").children, function (b) { b.setAttribute("aria-pressed", String(b === button)); });
    load();
  });
  // ---- signing in, to see the boards you are on
  //
  // The page works for anyone; signing in adds a switch to your organisation's board. The cookie is
  // the server's and this script never sees it: it asks /v1/web/me who is looking.
  var me = null;
  function remember(code) { try { localStorage.setItem("flurry-board", code); } catch (e) { /* private window */ } }
  function remembered() { try { return localStorage.getItem("flurry-board") || ""; } catch (e) { return ""; } }
  function note(title, detail, actions, dismissable) {
    var box = el("acctNote");
    box.textContent = "";
    if (!title) return;
    var card = make("div", "note-card");
    card.appendChild(make("h2", "", title));
    if (detail) card.appendChild(detail.nodeType ? detail : make("p", "", detail));
    if (actions && actions.length) {
      var row = make("div", "acts");
      actions.forEach(function (a) { row.appendChild(a); });
      card.appendChild(row);
    }
    if (dismissable !== false) {
      var x = make("button", "x", "×");
      x.type = "button";
      x.setAttribute("aria-label", "Dismiss");
      x.addEventListener("click", function () { box.textContent = ""; });
      card.appendChild(x);
    }
    box.appendChild(card);
  }
  function linkButton(text, href, kind) {
    var a = make("a", "btn " + (kind || "btn-line"), text);
    a.href = href;
    return a;
  }
  function command(before, text, after) {
    var p = make("p", "", before);
    p.appendChild(make("code", "", text));
    if (after) p.appendChild(document.createTextNode(after));
    return p;
  }
  function askToSignIn(why) {
    var providers = (me && me.providers) || [];
    if (!providers.length) return note("Signing in is not available right now", "The global board is open to everyone below.");
    var titles = { github: "Continue with GitHub", google: "Continue with Google" };
    note("Sign in to see your organisation's board",
      (why ? why + " " : "") + "Use the account you chose in Flurry's setup. Signing in here only shows you boards; it changes nothing.",
      providers.map(function (name, index) { return linkButton(titles[name], "/v1/auth/web/" + name, index === 0 ? "btn-ember" : "btn-line"); }));
  }
  function pick(code) {
    state.board = code;
    remember(code);
    var name = "global";
    ((me && me.boards) || []).forEach(function (b) { if (b.code === code && code !== "global") name = b.name; });
    el("boardName").textContent = name + " board";
    Array.prototype.forEach.call(el("boards").children, function (b) { b.setAttribute("aria-pressed", String(b.getAttribute("data-v") === code)); });
    load();
  }
  // The board that was open is closed to this person now: signed out elsewhere, or no longer a member.
  function lostBoard(status) {
    pick("global");
    if (status === 401) {
      me = { signed_in: false, providers: (me && me.providers) || [] };
      drawAccount();
      askToSignIn("You were signed out.");
    } else {
      note("That board is closed to you now", "You are no longer on it, or an admin has not let you in yet. Here is the global board.");
    }
  }
  function drawAccount() {
    var boards = el("boards"), who = el("who");
    while (boards.children.length > 1) boards.removeChild(boards.lastChild);
    who.textContent = "";
    function chip(label, value, locked) {
      var b = make("button", locked ? "locked" : "", label);
      b.type = "button";
      b.setAttribute("data-v", value);
      b.setAttribute("aria-pressed", "false");
      boards.appendChild(b);
      return b;
    }
    if (!me || !me.signed_in) {
      chip("your organisation", "?signin", true);
      if (me && me.providers && me.providers.length) {
        var signIn = make("button", "", "sign in");
        signIn.type = "button";
        signIn.addEventListener("click", function () { askToSignIn(""); });
        who.appendChild(signIn);
      }
      return;
    }
    var mine = (me.boards || []).filter(function (b) { return b.code !== "global"; });
    // The organisation first, then any private boards.
    mine.sort(function (a, b) { return (b.org ? 1 : 0) - (a.org ? 1 : 0); });
    // Up to five organisations, then private boards while there is room.
    mine = mine.slice(0, 6);
    mine.forEach(function (b) { chip(b.name, b.role === "pending" ? "?pending:" + b.name : b.code, b.role === "pending"); });
    if (!mine.some(function (b) { return b.org; })) chip("your organisation", "?none", true);
    who.appendChild(document.createTextNode("signed in as "));
    who.appendChild(make("b", "", me.handle));
    var form = make("form");
    form.method = "post";
    form.action = "/v1/web/signout";
    var out = make("button", "", "sign out");
    out.type = "submit";
    form.appendChild(out);
    who.appendChild(form);
  }
  el("boards").addEventListener("click", function (event) {
    var button = event.target.closest("button");
    if (!button) return;
    var value = button.getAttribute("data-v");
    if (value === "?signin") return askToSignIn("");
    if (value === "?none") {
      return note("You're not in an organisation yet", command("Pick one, or start yours, in Terminal: ", "flurry board org", ". Then it shows up here."));
    }
    if (value.indexOf("?pending:") === 0) {
      return note("Waiting to be let in", "An admin of " + value.slice(9) + " has not let you in yet. You're on the global board in the meantime.");
    }
    if (value === state.board) return;
    note("");
    pick(value);
  });
  // What a sign-in just now came back with, said once; the address is then put back as it was.
  var came = "";
  try {
    var params = new URLSearchParams(location.search);
    came = params.get("signin") || "";
    if (came) {
      params.delete("signin");
      var rest = params.toString();
      history.replaceState(null, "", location.pathname + (rest ? "?" + rest : ""));
    }
  } catch (e) { came = ""; }
  function account() {
    fetch("/v1/web/me", { credentials: "same-origin" }).then(function (r) { return r.json(); }).then(function (body) {
      me = body && typeof body === "object" ? body : null;
      drawAccount();
      if (came === "new") {
        note("You're not on the board yet",
          "The board ranks typing that Flurry measures on your Mac, so it starts with installing it. Setup signs you in with this same account and puts you on the board in about two minutes.",
          [linkButton("Install Flurry", "/#join", "btn-ember"), linkButton("How it works", "/#how-h")]);
      } else if (came === "failed") {
        askToSignIn("That sign-in did not go through, and nothing was changed.");
      }
      if (!me || !me.signed_in) {
        if (waitsForAccount) load();
        return;
      }
      you = String(me.handle || "").toLowerCase();
      var open = (me.boards || []).filter(function (b) { return b.code !== "global" && b.role !== "pending"; });
      var org = open.filter(function (b) { return b.org; })[0];
      var last = remembered();
      // Straight after signing in the organisation opens; later visits open whichever board was open last.
      var want = came === "done" && org ? org.code : (open.some(function (b) { return b.code === last; }) ? last : "");
      if (came === "done" && !org) {
        var asked = (me.boards || []).filter(function (b) { return b.org; })[0];
        if (asked) note("Signed in. Waiting to be let in", "An admin of " + asked.name + " has not let you in yet. You're on the global board in the meantime.");
        else note("Signed in. You're not in an organisation yet", command("Pick one, or start yours, in Terminal: ", "flurry board org", ". Then it shows up here."));
      }
      if (want) pick(want); else load();
    }).catch(function (error) {
      // The switch stays as it is: the global board alone. Said in the console, for whoever is looking.
      if (window.console) console.error("Flurry: could not read who is signed in", error);
      if (waitsForAccount) load();
    });
  }

  // A link can open on the voice board (?board=voice).
  try { if (new URLSearchParams(location.search).get("board") === "voice") setKind("voice"); } catch (e) { /* stays on typing */ }

  // A link can open on the day or the week (`flurry setup` links to today's board with ?period=day).
  var asked = "";
  try { asked = new URLSearchParams(location.search).get("period") || ""; } catch (e) { asked = ""; }
  if (asked === "day" || asked === "week") {
    state.period = asked;
    state.at = current();
    Array.prototype.forEach.call(el("period").children, function (b) { b.setAttribute("aria-pressed", String(b.getAttribute("data-v") === asked)); });
  }
  // Who is looking is asked first. Someone who had one of their own boards open last time waits for
  // that answer, so the global board does not flash up before theirs.
  var waitsForAccount = remembered() !== "" && remembered() !== "global";
  account();
  if (waitsForAccount) {
    el("results").textContent = "";
    el("results").appendChild(F.loader("Loading the board…"));
  } else {
    load();
  }
})();
