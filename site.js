const tabList = document.querySelector("[data-tabs]");
const tabs = Array.from(tabList.querySelectorAll("a"));
const panels = tabs.map((tab) => document.getElementById(tab.hash.slice(1)));

tabList.setAttribute("role", "tablist");
tabs.forEach((tab, index) => {
  const panel = panels[index];
  tab.setAttribute("role", "tab");
  tab.setAttribute("aria-controls", panel.id);
  panel.setAttribute("role", "tabpanel");
  panel.setAttribute("aria-labelledby", tab.id);
});

function selectTab(selected, updateUrl = false) {
  tabs.forEach((tab, index) => {
    const active = tab === selected;
    tab.setAttribute("aria-selected", String(active));
    tab.tabIndex = active ? 0 : -1;
    panels[index].hidden = !active;
  });
  if (updateUrl && location.hash !== selected.hash) {
    history.pushState(null, "", selected.hash);
  }
}

function selectFromHash() {
  selectTab(tabs.find((tab) => tab.hash === location.hash) ?? tabs[0]);
}

tabs.forEach((tab, index) => {
  tab.addEventListener("click", (event) => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    selectTab(tab, true);
  });
  tab.addEventListener("keydown", (event) => {
    const next = {
      ArrowLeft: (index + tabs.length - 1) % tabs.length,
      ArrowRight: (index + 1) % tabs.length,
      Home: 0,
      End: tabs.length - 1,
    }[event.key];
    if (event.key === " ") {
      event.preventDefault();
      selectTab(tab, true);
    } else if (next !== undefined) {
      event.preventDefault();
      selectTab(tabs[next], true);
      tabs[next].focus();
    }
  });
});

document.querySelectorAll(".cta, .figure-links a[href^='#']").forEach((link) => {
  link.addEventListener("click", () => selectTab(tabs[0]));
});
window.addEventListener("hashchange", selectFromHash);
selectFromHash();

if (navigator.clipboard) {
  document.querySelectorAll(".copy").forEach((button) => {
    button.hidden = false;
    let reset;
    button.addEventListener("click", async () => {
      const code = button.closest(".snippet").querySelector("code");
      try {
        await navigator.clipboard.writeText(code.textContent);
        button.textContent = "Copied";
      } catch {
        button.textContent = "Copy failed";
      }
      clearTimeout(reset);
      reset = setTimeout(() => { button.textContent = "Copy"; }, 1600);
    });
  });
}
