// Shared by every page: the theme switch, copy buttons, the tab pattern, and the helpers the
// board and stats pages use. No framework. Text from the API only ever goes in with textContent.
(function () {
  "use strict";
  var MS_DAY = 86400000;
  var F = window.Flurry = {};

  F.el = function (id) { return document.getElementById(id); };
  F.make = function (tag, cls, text) {
    var node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text !== undefined) node.textContent = text;
    return node;
  };

  // ---- theme switch (theme.js has already applied the saved choice)
  function initTheme() {
    var buttons = document.querySelectorAll("[data-theme-switch]");
    function isLight() { return document.documentElement.getAttribute("data-theme") === "light"; }
    function sync() {
      Array.prototype.forEach.call(buttons, function (b) { b.setAttribute("aria-checked", isLight() ? "true" : "false"); });
    }
    Array.prototype.forEach.call(buttons, function (b) {
      b.addEventListener("click", function () {
        var light = !isLight();
        if (light) document.documentElement.setAttribute("data-theme", "light");
        else document.documentElement.removeAttribute("data-theme");
        try { localStorage.setItem("flurry-theme", light ? "light" : "dark"); } catch (e) { /* not kept */ }
        sync();
      });
    });
    sync();
  }

  // ---- copy buttons: <button data-copy-from="id-of-the-text">
  function initCopy() {
    Array.prototype.forEach.call(document.querySelectorAll("[data-copy-from]"), function (button) {
      var source = F.el(button.getAttribute("data-copy-from"));
      var status = button.parentNode.querySelector("[data-copy-status]");
      var timer;
      function flash(label, state, note) {
        button.textContent = label;
        button.setAttribute("data-state", state);
        if (status) status.textContent = note;
        clearTimeout(timer);
        timer = setTimeout(function () {
          button.textContent = "copy";
          button.removeAttribute("data-state");
          if (status) status.textContent = "";
        }, 2000);
      }
      function select() {
        var range = document.createRange();
        range.selectNodeContents(source);
        var sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(range);
        flash("select", "done", "The command is selected. Press Command C to copy it.");
      }
      button.addEventListener("click", function () {
        var text = source.textContent.trim();
        try {
          navigator.clipboard.writeText(text).then(function () { flash("copied", "done", "Copied to the clipboard."); }, select);
        } catch (e) { select(); }
      });
    });
  }

  // ---- tabs: role="tablist" with role="tab" buttons. Arrow keys move, Home and End jump.
  // A tab whose aria-controls names its own panel swaps that panel in; tabs that share one
  // panel just announce the change with a "flurry:tab" event on the list.
  function initTabs() {
    Array.prototype.forEach.call(document.querySelectorAll('[role="tablist"]'), function (list) {
      var tabs = Array.prototype.slice.call(list.querySelectorAll('[role="tab"]'));
      if (!tabs.length) return;
      function select(tab, focus) {
        tabs.forEach(function (t) {
          var on = t === tab;
          t.setAttribute("aria-selected", on ? "true" : "false");
          t.tabIndex = on ? 0 : -1;
          var panel = F.el(t.getAttribute("aria-controls"));
          if (panel && list.getAttribute("data-panels") === "swap") panel.hidden = !on;
        });
        if (focus) tab.focus();
        list.dispatchEvent(new CustomEvent("flurry:tab", { detail: { tab: tab, index: tabs.indexOf(tab) } }));
      }
      tabs.forEach(function (tab, i) {
        tab.addEventListener("click", function () { select(tab, false); });
        tab.addEventListener("keydown", function (event) {
          var next = -1;
          if (event.key === "ArrowRight" || event.key === "ArrowDown") next = (i + 1) % tabs.length;
          else if (event.key === "ArrowLeft" || event.key === "ArrowUp") next = (i - 1 + tabs.length) % tabs.length;
          else if (event.key === "Home") next = 0;
          else if (event.key === "End") next = tabs.length - 1;
          if (next < 0) return;
          event.preventDefault();
          select(tabs[next], true);
        });
      });
      // Make the markup's initial state consistent: one selected tab, one tab stop.
      var start = tabs.filter(function (t) { return t.getAttribute("aria-selected") === "true"; })[0] || tabs[0];
      tabs.forEach(function (t) { t.tabIndex = t === start ? 0 : -1; });
      if (list.getAttribute("data-panels") === "swap") {
        tabs.forEach(function (t) { var p = F.el(t.getAttribute("aria-controls")); if (p) p.hidden = t !== start; });
      }
    });
  }

  // ---- weeks (UTC, ISO)
  F.MS_DAY = MS_DAY;
  F.mondayOf = function (date) {
    var d = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()));
    d.setUTCDate(d.getUTCDate() - ((d.getUTCDay() + 6) % 7));
    return d.getTime();
  };
  F.isoWeek = function (monday) {
    var thursday = new Date(monday + 3 * MS_DAY);
    var year = thursday.getUTCFullYear();
    var week = 1 + Math.round((thursday.getTime() - F.mondayOf(new Date(Date.UTC(year, 0, 4))) - 3 * MS_DAY) / (7 * MS_DAY));
    return year + "-W" + (week < 10 ? "0" : "") + week;
  };
  F.range = function (monday) {
    var short = new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short", timeZone: "UTC" });
    var full = new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
    return short.format(new Date(monday)) + " – " + full.format(new Date(monday + 6 * MS_DAY));
  };
  F.minutes = function (value) {
    var m = Math.round(value);
    return m >= 60 ? Math.floor(m / 60) + "h " + (m % 60) + "m" : m + "m";
  };

  // ---- the waiting state: four keys, the ember one clicks. `size` is "", "m" or "s".
  F.loader = function (label, size) {
    var box = F.make("div", "waiting");
    box.setAttribute("role", "status");
    var keys = F.make("span", "loader" + (size ? " " + size : ""));
    keys.setAttribute("aria-hidden", "true");
    ["fring", "fk fk1", "fk fk2", "fk fk3", "fk fk4"].forEach(function (cls) { keys.appendChild(F.make("span", cls)); });
    box.appendChild(keys);
    box.appendChild(F.make("p", "", label));
    return box;
  };

  // ---- the "nothing here" and "could not load" states. The icon is fixed markup, never data.
  var EMPTY_ICON = '<svg width="64" height="64" viewBox="0 0 120 120" aria-hidden="true"><rect class="k" x="9" y="20" width="48" height="44" rx="11" opacity=".32"/><rect class="k" x="9" y="12" width="48" height="44" rx="11"/><rect class="k" x="9" y="72" width="48" height="44" rx="11" opacity=".32"/><rect class="k" x="9" y="64" width="48" height="44" rx="11"/><rect class="k" x="63" y="72" width="48" height="44" rx="11" opacity=".32"/><rect class="k" x="63" y="64" width="48" height="44" rx="11"/><rect class="d" x="63" y="20" width="48" height="44" rx="11"/><rect class="e" x="63" y="4" width="48" height="44" rx="11"/></svg>';
  F.notice = function (title, detail, action) {
    var box = F.make("div", "empty");
    box.setAttribute("role", "status");
    box.innerHTML = EMPTY_ICON;
    box.appendChild(F.make("h2", "", title));
    if (detail) box.appendChild(F.make("p", "", detail));
    if (action) box.appendChild(action);
    return box;
  };

  // ---- a JSON GET that says plainly what went wrong
  F.getJSON = function (url) {
    return fetch(url).then(function (response) {
      return response.json().then(function (body) { return { ok: response.ok, status: response.status, body: body }; });
    });
  };

  // ---- what gets used. The site counts page views, visits and what is pressed, to see which parts
  // earn their place. A count goes to this site alone, with the page and a name for the thing: no
  // cookie, nothing about who. A browser that says "do not track" is left out altogether.
  function initCounting() {
    var pages = { "/": 1, "/board": 1, "/stats": 1, "/guide": 1, "/privacy": 1, "/help/permission": 1 };
    var page = location.pathname.replace(/\/+$/, "") || "/";
    if (!pages[page] || navigator.doNotTrack === "1" || navigator.globalPrivacyControl) return;
    function send(event) {
      try {
        var body = JSON.stringify({ page: page, event: event });
        if (navigator.sendBeacon) navigator.sendBeacon("/v1/public/hit", body);
        else fetch("/v1/public/hit", { method: "POST", body: body, keepalive: true });
      } catch (e) { /* counting never gets in the way of the page */ }
    }
    function clean(text) {
      return String(text).toLowerCase().replace(/[^a-z0-9_.:/#-]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60);
    }
    // A name for what was pressed, from what the page already says about it. Never a handle name,
    // a board's code or anything typed: only fixed parts of the page.
    function nameOf(node) {
      if (node.getAttribute("data-copy-from") === "cmd") return "copy-install";
      if (node.id) return node.id;
      var group = node.parentNode && node.parentNode.id;
      var value = node.getAttribute("data-v");
      if (group && value) {
        if (group === "boards") return "boards:" + (value === "global" ? "global" : value.charAt(0) === "?" ? "locked" : "own");
        return group + ":" + value;
      }
      if (node.tagName === "A") {
        var href = node.getAttribute("href") || "";
        if (/^https?:/i.test(href)) { try { return "out:" + new URL(href).hostname; } catch (e) { return "out"; } }
        return "to:" + href.split("?")[0];
      }
      if (node.className && typeof node.className === "string") return node.className.split(" ")[0] + ":" + node.textContent;
      return node.textContent;
    }
    try {
      if (!sessionStorage.getItem("flurry-visit")) {
        sessionStorage.setItem("flurry-visit", "1");
        send("visit");
      }
    } catch (e) { /* private window: views are still counted */ }
    send("view");
    document.addEventListener("click", function (event) {
      var node = event.target.closest && event.target.closest("a, button");
      if (!node) return;
      var name = clean(nameOf(node));
      if (name === "copy-install") copied = Date.now();
      if (name) send("click:" + name);
    }, true);
    // The install command copied by hand: selected and Command C, instead of the copy button.
    // Only that it happened is sent, never what was copied. The button's own copy is not counted twice.
    var copied = 0;
    document.addEventListener("copy", function () {
      var box = document.getElementById("cmd-box"), sel = window.getSelection && window.getSelection();
      if (!box || !sel || sel.isCollapsed || !box.contains(sel.anchorNode) || Date.now() - copied < 1500) return;
      copied = Date.now();
      send("click:copy-install");
    }, true);
  }

  initTheme();
  initCopy();
  initTabs();
  initCounting();
})();
