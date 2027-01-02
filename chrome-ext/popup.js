function fmtTime(ts) {
  if (!ts) return "";
  try {
    const d = new Date(ts);
    return d.toTimeString().slice(0, 5);
  } catch (_) {
    return "";
  }
}

function render(cfg) {
  if (!cfg) return;
  document.getElementById("tz").textContent = cfg.tz || "--";
  document.getElementById("place").textContent = cfg.place || "--";
  document.getElementById("localScanShield").checked = cfg.localScanShield !== false;
  document.getElementById("webrtc").checked = cfg.webrtcProtect !== false;
  document.getElementById("enabled").checked = cfg.enabled !== false;

  const st = document.getElementById("status");
  if (cfg.pulsebarOnline) {
    const ver = cfg.pulsebarVersion ? ` v${cfg.pulsebarVersion}` : "";
    st.textContent = `0 端口已联动${ver}`;
    st.className = "badge ok";
  } else {
    st.textContent = "本地缓存模式";
    st.className = "badge warn";
  }

  const count = cfg.blockedCount || 0;
  document.getElementById("blockedCount").textContent = `${count} 次`;

  const listEl = document.getElementById("blockedList");
  listEl.textContent = "";
  const recent = Array.isArray(cfg.recentBlocked) ? cfg.recentBlocked : [];
  if (recent.length === 0) {
    const empty = document.createElement("div");
    empty.className = "blocked-empty";
    empty.textContent = cfg.localScanShield === false
      ? "防扫描已关闭，建议开启以拦截公网页面探测本机端口。"
      : "护盾运行中，暂未发现外部网页扫描本机或局域网端口。";
    listEl.appendChild(empty);
  } else {
    for (const item of recent.slice(0, 6)) {
      const row = document.createElement("div");
      row.className = "blocked-item";
      const route = document.createElement("span");
      route.className = "blocked-route";
      route.textContent = `${item.initiator} → ${item.target}`;
      route.title = `${item.initiator} → ${item.target} (${item.type || "req"})`;
      const tm = document.createElement("span");
      tm.style.color = "var(--muted)";
      tm.textContent = fmtTime(item.ts);
      row.appendChild(route);
      row.appendChild(tm);
      listEl.appendChild(row);
    }
  }
}

function safeSend(msg, cb) {
  chrome.runtime.sendMessage(msg, (cfg) => {
    if (chrome.runtime.lastError || !cfg) return;
    if (cb) cb(cfg);
  });
}

safeSend({ type: "SYNC", force: true }, render);

document.getElementById("localScanShield").addEventListener("change", (e) => {
  safeSend({ type: "SET_CONFIG", patch: { localScanShield: e.target.checked } }, render);
});

document.getElementById("webrtc").addEventListener("change", (e) => {
  safeSend({ type: "SET_CONFIG", patch: { webrtcProtect: e.target.checked } }, render);
});

document.getElementById("enabled").addEventListener("change", (e) => {
  safeSend({ type: "SET_CONFIG", patch: { enabled: e.target.checked } }, render);
});

document.getElementById("syncBtn").addEventListener("click", () => {
  safeSend({ type: "SYNC", force: true }, render);
});

document.getElementById("clearBtn").addEventListener("click", () => {
  safeSend({ type: "CLEAR_BLOCKED" }, render);
});
