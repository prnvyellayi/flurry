// Runs in <head>, before first paint: dark unless the visitor chose light.
(function () {
  try {
    if (localStorage.getItem("flurry-theme") === "light") document.documentElement.setAttribute("data-theme", "light");
  } catch (e) { /* storage blocked: stay dark */ }
})();
