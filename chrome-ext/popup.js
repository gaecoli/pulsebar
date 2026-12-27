function render(cfg) {
  document.getElementById("tz").textContent = cfg.tz || "--";
  document.getElementById("place").textContent = cfg.place || "--";
  document.getElementById("enabled").checked = !!cfg.enabled;
  document.getElementById("webrtc").checked = !!cfg.webrtcProtect;
  const st = document.getElementById("status");
  if (cfg.pulsebarOnline) {
    st.textContent = "已实时同步";
    st.className = "badge ok";
  } else {
    st.textContent = "使用缓存";
    st.className = "badge off";
  }
}

function safeSend(msg, cb) {
  chrome.runtime.sendMessage(msg, (cfg) => {
    if (chrome.runtime.lastError || !cfg) return;
    if (cb) cb(cfg);
  });
}

safeSend({ type: "SYNC", force: true }, render);

document.getElementById("enabled").addEventListener("change", (e) => {
  safeSend({ type: "SET_CONFIG", patch: { enabled: e.target.checked } }, render);
});

document.getElementById("webrtc").addEventListener("change", (e) => {
  safeSend({ type: "SET_CONFIG", patch: { webrtcProtect: e.target.checked } }, render);
});

document.getElementById("syncBtn").addEventListener("click", () => {
  safeSend({ type: "SYNC", force: true }, render);
});
