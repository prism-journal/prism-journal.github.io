/* The issue colour is the one thing in this identity meant to move: three
   tokens re-skin the publication while the wordmark, prism, type and grid stay
   fixed. Describing that in prose convinces nobody, so the issue list applies
   it live. Inline styles on :root outrank both the media query and the theme
   attribute, which is why the correct light/dark triple has to be chosen here
   and re-chosen whenever the viewer's theme changes. */
(function () {
  var list = document.querySelector(".issues");
  if (!list) return;
  var rows = Array.prototype.slice.call(list.querySelectorAll("li"));
  var active = rows.findIndex(function (li) { return li.classList.contains("now"); });
  if (active < 0) active = 0;
  var current = active;

  function darkNow() {
    var t = document.documentElement.getAttribute("data-theme");
    if (t === "dark") return true;
    if (t === "light") return false;
    return window.matchMedia("(prefers-color-scheme: dark)").matches;
  }

  function apply(i) {
    current = i;
    var btn = rows[i].querySelector(".issue-btn");
    var trio = (darkNow() ? btn.dataset.dark : btn.dataset.light).split("|");
    var root = document.documentElement.style;
    root.setProperty("--issue", trio[0]);
    root.setProperty("--issue-ink", trio[1]);
    root.setProperty("--issue-wash", trio[2]);
    rows.forEach(function (li, n) { li.setAttribute("aria-current", n === i ? "true" : "false"); });
  }

  rows.forEach(function (li, i) {
    li.querySelector(".issue-btn").addEventListener("click", function () { apply(i); });
  });
  var reset = document.getElementById("issue-reset");
  if (reset) reset.addEventListener("click", function () { apply(active); });

  // Keep the preview correct if the viewer flips theme while it is applied.
  window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", function () {
    apply(current);
  });
  new MutationObserver(function () { apply(current); })
    .observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
})();


(function () {
  "use strict";

  /* ---------- contents rail: mark the section being read ---------- */
  var links = Array.prototype.slice.call(document.querySelectorAll(".rail-link"));
  var sections = links
    .map(function (a) { return document.querySelector(a.getAttribute("href")); })
    .filter(Boolean);

  if ("IntersectionObserver" in window && sections.length) {
    var visible = new Map();
    var obs = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) { visible.set(e.target.id, e.intersectionRatio); });
      var best = null, bestR = 0;
      visible.forEach(function (r, id) { if (r > bestR) { bestR = r; best = id; } });
      if (!best) return;
      links.forEach(function (a) {
        a.setAttribute("aria-current", a.getAttribute("href") === "#" + best ? "true" : "false");
      });
    }, { rootMargin: "-12% 0px -55% 0px", threshold: [0, 0.15, 0.35, 0.6, 1] });
    sections.forEach(function (s) { obs.observe(s); });
  }
})();
