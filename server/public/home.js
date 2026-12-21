// The home page's board strip: a code listing filled from the live global board (this month,
// speed, all typing). Nothing here is made up: with no rows it says so, in the same style.
(function () {
  "use strict";
  var F = window.Flurry, el = F.el, make = F.make;
  var box = el("strip-code"), meta = el("strip-meta");
  var today = new Date();
  var month = today.getUTCFullYear() + "-" + (today.getUTCMonth() < 9 ? "0" : "") + (today.getUTCMonth() + 1);
  var LIMIT = 5;
  meta.textContent = "// month " + month + " · global · all typing";

  function line(n, parts) {
    var l = make("span", "l");
    l.appendChild(make("span", "n", String(n)));
    parts.forEach(function (p) { l.appendChild(typeof p === "string" ? document.createTextNode(p) : p); });
    return l;
  }
  function piece(text, cls) { return make("span", cls, text); }
  function show(nodes) {
    box.textContent = "";
    nodes.forEach(function (n) { box.appendChild(n); });
    box.setAttribute("aria-busy", "false");
  }
  function numbered(lines) { return lines.map(function (parts, i) { return line(i + 1, parts); }); }

  function loaded(body) {
    var rows = (body.rows || []).slice(0, LIMIT);
    var waiting = (body.waiting || []).length;
    var minimum = body.minimum_active_minutes || 1;
    var lines = [];
    if (!rows.length) {
      lines.push([piece("const ", "c-com"), piece("board", "c-fg"), " = [];"]);
      lines.push([]);
      lines.push([piece("// nobody is ranked yet this month", "c-com")]);
      if (waiting) lines.push([piece("// " + waiting + " on the board, not ranked yet", "c-com")]);
    } else {
      lines.push([piece("const ", "c-com"), piece("board", "c-fg"), " = ["]);
      rows.forEach(function (r) {
        lines.push(["  { handle: ", piece('"' + r.handle + '"', "c-str"), ", wpm: " + Number(r.value).toFixed(1) + ", min: " + Number(r.active_minutes).toFixed(1) + " },"]);
      });
      lines.push(["];"]);
      lines.push([]);
      lines.push([piece("// wpm: the typical speed of your typing bursts", "c-com")]);
    }
    lines.push([piece("// your rank shows once you have " + minimum + " active minute" + (minimum === 1 ? "" : "s") + " in the month", "c-com")]);
    show(numbered(lines));
  }

  function failed(detail) {
    var retry = make("button", "retry", "try again");
    retry.type = "button";
    retry.addEventListener("click", load);
    var lines = [[piece("// the board could not be loaded", "c-com")]];
    if (detail) lines.push([piece("// " + detail, "c-com")]);
    var nodes = numbered(lines);
    nodes.push(line(lines.length + 1, [retry]));
    show(nodes);
  }

  var request = 0;
  function load() {
    var mine = ++request;
    box.setAttribute("aria-busy", "true");
    box.textContent = "";
    box.appendChild(F.loader("loading the board", "m"));
    F.getJSON("/v1/public/global?month=" + month + "&mode=all&metric=speed").then(function (result) {
      if (mine !== request) return;
      if (!result.ok) return failed(result.body && result.body.error);
      loaded(result.body);
    }).catch(function () {
      if (mine === request) failed("check your connection and try again");
    });
  }
  load();
})();
