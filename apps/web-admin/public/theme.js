// Apply the saved theme before first paint under the server's script policy.
(() => {
  try {
    const pref = localStorage.getItem("kd.admin.theme");
    const dark =
      pref === "dark" ||
      ((pref === null || pref === "system") &&
        window.matchMedia("(prefers-color-scheme: dark)").matches);
    document.documentElement.dataset.theme = dark ? "dark" : "light";
  } catch (_) {}
})();
