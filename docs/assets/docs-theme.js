// ExDoc reads this preference before drawing the page. Keep explicit choices
// (including System) so visitors can switch themes in its settings.
try {
  const key = "ex_doc:settings";
  const settings = JSON.parse(localStorage.getItem(key) || "{}");
  if (settings.theme == null) {
    localStorage.setItem(key, JSON.stringify({ ...settings, theme: "dark" }));
  }
} catch {
  // ExDoc can still follow the browser color scheme if storage is unavailable.
}
