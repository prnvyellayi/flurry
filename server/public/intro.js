// The home page's opening: the four-key loader, then a screen of ones and zeros that dissolves into
// the page. Runs in <head> so the page is never seen before it. It is decoration: with reduced motion,
// without a canvas, or if anything here fails, the page simply shows.
(function () {
  var root = document.documentElement;
  var reduced = false;
  try { reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches; } catch (e) { reduced = true; }
  if (reduced || !window.requestAnimationFrame) return;

  // Once per visitor: the browser remembers that the opening has played. Where it cannot remember
  // (storage blocked or private), the opening is skipped rather than shown on every visit.
  try {
    if (localStorage.getItem("flurry-opening") === "1") return;
    localStorage.setItem("flurry-opening", "1");
  } catch (e) { return; }

  root.classList.add("opening-on");
  var ended = false;
  function end() {
    if (ended) return;
    ended = true;
    root.classList.remove("opening-on", "opening-go");
    var box = document.getElementById("opening");
    if (box && box.parentNode) box.parentNode.removeChild(box);
  }
  // Whatever happens, the page is shown within six seconds.
  var failsafe = setTimeout(end, 6000);

  // The loader's animation runs once: its cycle is 2.8 s, and the transition starts as the cycle ends,
  // while the four keys still sit together (they come apart again in the cycle's last tenth).
  var HOLD = 2500, GROW = 420, CLEAR = 900;
  var CELL_W = 11, CELL_H = 18;

  function start() {
    var box = document.getElementById("opening");
    var canvas = box && box.querySelector("canvas");
    var ctx = canvas && canvas.getContext && canvas.getContext("2d");
    if (!ctx) { clearTimeout(failsafe); end(); return; }

    var style = getComputedStyle(root);
    function token(name, fallback) { return (style.getPropertyValue(name) || "").trim() || fallback; }
    var bg = token("--bg", "#0E0D0C"), ink = token("--unl", "#66625A"), bright = token("--fg", "#ECE8E1"), ember = token("--ember", "#FF6A3D");

    var width = window.innerWidth, height = window.innerHeight;
    var ratio = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * ratio);
    canvas.height = Math.round(height * ratio);
    ctx.scale(ratio, ratio);
    ctx.font = "13px 'Fragment Mono', ui-monospace, Menlo, monospace";
    ctx.textBaseline = "middle";
    ctx.textAlign = "center";

    var cols = Math.ceil(width / CELL_W), rows = Math.ceil(height / CELL_H);
    var count = cols * rows;
    var appear = new Float32Array(count), vanish = new Float32Array(count), glyph = new Uint8Array(count);
    var cx = cols / 2, cy = rows / 2, far = Math.sqrt(cx * cx + (cy * CELL_H / CELL_W) * (cy * CELL_H / CELL_W));
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        var i = r * cols + c;
        var dx = c - cx, dy = (r - cy) * CELL_H / CELL_W;
        // Ones and zeros spread from the keys in the middle; they clear from the top down, raggedly.
        appear[i] = Math.min(1, Math.sqrt(dx * dx + dy * dy) / far * 0.85 + Math.random() * 0.15);
        vanish[i] = (r / rows) * 0.72 + Math.random() * 0.28;
        glyph[i] = Math.random() < 0.5 ? 0 : 1;
      }
    }

    var began = null, cleared = false;
    function frame(now) {
      if (ended) return;
      if (began === null) began = now;
      var t = now - began;
      var grow = Math.min(1, t / GROW), clear = Math.max(0, Math.min(1, (t - GROW) / CLEAR));
      if (t >= GROW && !cleared) {
        // From here the canvas alone covers the page, cell by cell.
        cleared = true;
        root.classList.add("opening-go");
      }
      ctx.clearRect(0, 0, width, height);
      var flicker = Math.floor(t / 70);
      for (var r = 0; r < rows; r++) {
        var y = r * CELL_H;
        for (var c = 0; c < cols; c++) {
          var i = r * cols + c;
          if (cleared) {
            if (clear >= vanish[i]) continue;
            ctx.fillStyle = bg;
            ctx.fillRect(c * CELL_W, y, CELL_W + 1, CELL_H + 1);
          }
          if (grow < appear[i]) continue;
          var edge = cleared && vanish[i] - clear < 0.05;
          var newest = !cleared && grow - appear[i] < 0.08;
          ctx.fillStyle = edge ? ember : newest ? bright : ink;
          var bit = (glyph[i] + ((i * 7 + flicker) % 11 === 0 ? 1 : 0)) % 2;
          ctx.fillText(bit ? "1" : "0", c * CELL_W + CELL_W / 2, y + CELL_H / 2);
        }
      }
      if (t < GROW + CLEAR) {
        requestAnimationFrame(frame);
      } else {
        clearTimeout(failsafe);
        end();
      }
    }

    // Hold on the loader until the fonts are in (so the page does not shift under the transition), within reason.
    var held = false;
    function go() { if (held) return; held = true; requestAnimationFrame(frame); }
    var fonts = document.fonts && document.fonts.ready;
    setTimeout(function () {
      if (fonts && fonts.then) { fonts.then(go, go); setTimeout(go, 1200); } else { go(); }
    }, HOLD);
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start); else start();
})();
