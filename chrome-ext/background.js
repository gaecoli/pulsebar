const API_URL = "http://127.0.0.1:9199/api/v1/summary";
const DEFAULT_STATE = {
  enabled: true,
  webrtcProtect: true,
  tz: "America/Los_Angeles",
  locale: "en-US",
  place: "US · San Jose",
  pulsebarOnline: false,
  updatedAt: 0
};

async function applyWebRTCPolicy(enable) {
  if (chrome.privacy?.network?.webRTCIPHandlingPolicy) {
    try {
      if (enable) {
        await chrome.privacy.network.webRTCIPHandlingPolicy.set({
          value: "disable_non_proxied_udp"
        });
      } else {
        await chrome.privacy.network.webRTCIPHandlingPolicy.clear({});
      }
    } catch (_) {}
  }
  if (chrome.declarativeNetRequest?.updateEnabledRulesets) {
    try {
      await chrome.declarativeNetRequest.updateEnabledRulesets(
        enable ? { enableRulesetIds: ["ai_accept_lang"] } : { disableRulesetIds: ["ai_accept_lang"] }
      );
    } catch (_) {}
  }
}

async function syncFromPulseBar(force = false) {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  if (!force && Date.now() - (cur.updatedAt || 0) < 60000) {
    return cur;
  }
  try {
    const res = await fetch(API_URL, { cache: "no-store" });
    if (!res.ok) throw new Error("http " + res.status);
    const data = await res.json();
    const info = data?.network?.ai_exit_tz;
    const tz = info?.tz || cur.tz || "America/Los_Angeles";
    const locale = (info?.locale || "en_US.UTF-8").split(".")[0].replace("_", "-");
    const place = [info?.country, info?.city].filter(Boolean).join(" · ") || tz;
    const next = {
      ...cur,
      tz,
      locale,
      place,
      pulsebarOnline: true,
      updatedAt: Date.now()
    };
    await chrome.storage.local.set(next);
    return next;
  } catch (_) {
    const next = { ...cur, pulsebarOnline: false, updatedAt: Date.now() };
    await chrome.storage.local.set(next);
    return next;
  }
}

chrome.runtime.onInstalled.addListener(async () => {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  await chrome.storage.local.set(cur);
  await applyWebRTCPolicy(cur.enabled && cur.webrtcProtect);
  await syncFromPulseBar(true);
});

chrome.runtime.onStartup.addListener(async () => {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  await applyWebRTCPolicy(cur.enabled && cur.webrtcProtect);
  await syncFromPulseBar(true);
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === "SYNC") {
    syncFromPulseBar(!!msg.force).then(sendResponse);
    return true;
  }
  if (msg?.type === "SET_CONFIG") {
    (async () => {
      const cur = await chrome.storage.local.get(DEFAULT_STATE);
      const next = { ...cur, ...msg.patch };
      await chrome.storage.local.set(next);
      await applyWebRTCPolicy(next.enabled && next.webrtcProtect);
      sendResponse(next);
    })();
    return true;
  }
});
