(function () {
  const DEFAULTS = { enabled: true, tz: "America/Los_Angeles", locale: "en-US" };
  const EVENT_NAME = "pb_tz_sync_v2";

  // Deliver config strictly via an ephemeral in-memory event (zero persistent data-* attributes on <html>)
  function pushToPage(cfg) {
    window.dispatchEvent(
      new CustomEvent(EVENT_NAME, {
        detail: {
          enabled: !!cfg.enabled,
          tz: cfg.tz || DEFAULTS.tz,
          locale: cfg.locale || DEFAULTS.locale
        }
      })
    );
  }

  chrome.storage.local.get(DEFAULTS, (cfg) => {
    if (chrome.runtime.lastError || !cfg) return;
    pushToPage(cfg);
  });

  chrome.runtime.sendMessage({ type: "SYNC", force: false }, (cfg) => {
    if (chrome.runtime.lastError || !cfg) return;
    pushToPage(cfg);
  });
})();
