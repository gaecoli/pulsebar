(function () {
  const DEFAULTS = { enabled: true, tz: "America/Los_Angeles", locale: "en-US" };

  function pushToPage(cfg) {
    const el = document.documentElement;
    if (!el) return;
    el.dataset.pbEnabled = cfg.enabled ? "1" : "0";
    el.dataset.pbTz = cfg.tz || "America/Los_Angeles";
    el.dataset.pbLocale = cfg.locale || "en-US";
    window.dispatchEvent(new CustomEvent("__pulsebar_tz_cfg", { detail: cfg }));
  }

  chrome.storage.local.get(DEFAULTS, (cfg) => {
    pushToPage(cfg);
  });

  chrome.runtime.sendMessage({ type: "SYNC", force: false }, (cfg) => {
    if (chrome.runtime.lastError || !cfg) return;
    pushToPage(cfg);
  });
})();
