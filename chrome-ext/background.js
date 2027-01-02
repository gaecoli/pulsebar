const NATIVE_HOST = "dev.gaecoli.pulsebar";
const MAX_RECENT_BLOCKED = 12;

const DEFAULT_STATE = {
  localScanShield: true,
  webrtcProtect: true,
  enabled: true,
  tz: "America/Los_Angeles",
  locale: "en-US",
  place: "US · Los Angeles",
  pulsebarOnline: false,
  pulsebarVersion: "",
  exposedPorts: null,
  blockedCount: 0,
  recentBlocked: [],
  updatedAt: 0
};

async function applyPolicies(state) {
  if (chrome.privacy?.network?.webRTCIPHandlingPolicy) {
    try {
      if (state.webrtcProtect) {
        await chrome.privacy.network.webRTCIPHandlingPolicy.set({
          value: "disable_non_proxied_udp"
        });
      } else {
        await chrome.privacy.network.webRTCIPHandlingPolicy.clear({});
      }
    } catch (_) {}
  }

  if (chrome.declarativeNetRequest?.updateEnabledRulesets) {
    const enableRulesetIds = [];
    const disableRulesetIds = [];
    if (state.localScanShield) enableRulesetIds.push("local_port_shield");
    else disableRulesetIds.push("local_port_shield");

    if (state.enabled) enableRulesetIds.push("ai_accept_lang");
    else disableRulesetIds.push("ai_accept_lang");

    try {
      await chrome.declarativeNetRequest.updateEnabledRulesets({
        enableRulesetIds,
        disableRulesetIds
      });
    } catch (_) {}
  }

  updateBadge(state.blockedCount || 0, state.localScanShield);
}

function updateBadge(count, shieldOn) {
  if (!chrome.action?.setBadgeText) return;
  try {
    if (!shieldOn) {
      chrome.action.setBadgeText({ text: "OFF" });
      chrome.action.setBadgeBackgroundColor({ color: "#8B95A7" });
      return;
    }
    if (count > 0) {
      chrome.action.setBadgeText({ text: count > 99 ? "99+" : String(count) });
      chrome.action.setBadgeBackgroundColor({ color: "#2973F0" });
    } else {
      chrome.action.setBadgeText({ text: "" });
    }
  } catch (_) {}
}

function sanitizeHost(rawUrl) {
  if (!rawUrl) return "unknown";
  try {
    const u = new URL(rawUrl);
    return u.port ? `${u.hostname}:${u.port}` : u.hostname;
  } catch (_) {
    return String(rawUrl).slice(0, 64);
  }
}

function queryNativeHost(refresh = false) {
  return new Promise((resolve) => {
    if (!chrome.runtime?.sendNativeMessage) {
      resolve(null);
      return;
    }
    try {
      chrome.runtime.sendNativeMessage(
        NATIVE_HOST,
        { type: "GET_STATUS", refresh: !!refresh },
        (resp) => {
          if (chrome.runtime.lastError || !resp || !resp.ok) {
            resolve(null);
            return;
          }
          resolve(resp);
        }
      );
    } catch (_) {
      resolve(null);
    }
  });
}

async function syncFromPulseBar(force = false) {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  if (!force && cur.pulsebarOnline && Date.now() - (cur.updatedAt || 0) < 60000) {
    return cur;
  }
  const resp = await queryNativeHost(force);
  if (resp) {
    const tz = resp.tz || cur.tz || DEFAULT_STATE.tz;
    const rawLoc = resp.locale || cur.locale || DEFAULT_STATE.locale;
    const locale = rawLoc.split(".")[0].replace("_", "-");
    const place = resp.place || cur.place || tz;
    const next = {
      ...cur,
      tz,
      locale,
      place,
      pulsebarOnline: true,
      pulsebarVersion: resp.version || "",
      exposedPorts: typeof resp.exposedPorts === "number" ? resp.exposedPorts : cur.exposedPorts,
      updatedAt: Date.now()
    };
    await chrome.storage.local.set(next);
    return next;
  }
  const next = { ...cur, pulsebarOnline: false, updatedAt: Date.now() };
  await chrome.storage.local.set(next);
  return next;
}

if (chrome.declarativeNetRequest?.onRuleMatchedDebug) {
  chrome.declarativeNetRequest.onRuleMatchedDebug.addListener(async (info) => {
    if (info?.rule?.rulesetId !== "local_port_shield") return;
    const cur = await chrome.storage.local.get(DEFAULT_STATE);
    const initiator = sanitizeHost(info?.request?.initiator || info?.request?.documentUrl);
    const target = sanitizeHost(info?.request?.url);
    const entry = {
      initiator,
      target,
      type: info?.request?.type || "other",
      ts: Date.now()
    };
    const recent = [entry, ...(Array.isArray(cur.recentBlocked) ? cur.recentBlocked : [])]
      .slice(0, MAX_RECENT_BLOCKED);
    const blockedCount = (cur.blockedCount || 0) + 1;
    await chrome.storage.local.set({ blockedCount, recentBlocked: recent });
    updateBadge(blockedCount, cur.localScanShield);
  });
}

chrome.runtime.onInstalled.addListener(async () => {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  await chrome.storage.local.set(cur);
  await applyPolicies(cur);
  await syncFromPulseBar(true);
});

chrome.runtime.onStartup.addListener(async () => {
  const cur = await chrome.storage.local.get(DEFAULT_STATE);
  await applyPolicies(cur);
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
      await applyPolicies(next);
      sendResponse(next);
    })();
    return true;
  }
  if (msg?.type === "CLEAR_BLOCKED") {
    (async () => {
      const cur = await chrome.storage.local.get(DEFAULT_STATE);
      const next = { ...cur, blockedCount: 0, recentBlocked: [] };
      await chrome.storage.local.set(next);
      updateBadge(0, next.localScanShield);
      sendResponse(next);
    })();
    return true;
  }
});
