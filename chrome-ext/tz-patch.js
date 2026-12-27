(function () {
  if (window.__pulsebarTzPatched) return;
  window.__pulsebarTzPatched = true;

  const OrigDTF = Intl.DateTimeFormat;
  const OrigResolved = OrigDTF.prototype.resolvedOptions;
  const OrigGetOffset = Date.prototype.getTimezoneOffset;
  const OrigToString = Date.prototype.toString;
  const OrigToTimeString = Date.prototype.toTimeString;
  const OrigToDateString = Date.prototype.toDateString;
  const OrigToLocaleString = Date.prototype.toLocaleString;
  const OrigToLocaleDateString = Date.prototype.toLocaleDateString;
  const OrigToLocaleTimeString = Date.prototype.toLocaleTimeString;

  let cfg = { enabled: true, tz: "America/Los_Angeles", locale: "en-US" };

  function readCfg() {
    const ds = document.documentElement?.dataset;
    if (ds && ds.pbTz) {
      cfg.enabled = ds.pbEnabled !== "0";
      cfg.tz = ds.pbTz;
      cfg.locale = ds.pbLocale || "en-US";
    }
    return cfg;
  }

  window.addEventListener("__pulsebar_tz_cfg", (e) => {
    if (e?.detail) cfg = { ...cfg, ...e.detail };
  });

  // Compute exact UTC offset in minutes (same sign as Date.prototype.getTimezoneOffset: West = positive, e.g. PST = 480)
  function getOffsetMinutesForTZ(date, tz) {
    try {
      const parts = new OrigDTF("en-US", {
        timeZone: tz,
        hour12: false,
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit"
      }).formatToParts(date);
      const map = {};
      for (const p of parts) map[p.type] = p.value;
      const hr = map.hour === "24" ? 0 : Number(map.hour);
      const asUTC = Date.UTC(
        Number(map.year),
        Number(map.month) - 1,
        Number(map.day),
        hr,
        Number(map.minute),
        Number(map.second)
      );
      return Math.round((date.getTime() - asUTC) / 60000);
    } catch (_) {
      return OrigGetOffset.call(date);
    }
  }

  function formatGMTOffset(offsetMins) {
    const sign = offsetMins <= 0 ? "+" : "-";
    const abs = Math.abs(offsetMins);
    const hh = String(Math.floor(abs / 60)).padStart(2, "0");
    const mm = String(abs % 60).padStart(2, "0");
    return `GMT${sign}${hh}${mm}`;
  }

  function getTZLongName(date, tz) {
    try {
      const parts = new OrigDTF("en-US", { timeZone: tz, timeZoneName: "long" }).formatToParts(date);
      return parts.find((p) => p.type === "timeZoneName")?.value || tz;
    } catch (_) {
      return tz;
    }
  }

  // 1. Patch Intl.DateTimeFormat
  function PatchedDTF(locales, options) {
    const c = readCfg();
    if (!c.enabled) return new OrigDTF(locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = c.tz;
    const loc = locales === undefined ? c.locale : locales;
    return new OrigDTF(loc, opts);
  }
  PatchedDTF.prototype = OrigDTF.prototype;
  PatchedDTF.supportedLocalesOf = OrigDTF.supportedLocalesOf.bind(OrigDTF);
  Object.defineProperty(Intl, "DateTimeFormat", { value: PatchedDTF, configurable: true, writable: true });

  OrigDTF.prototype.resolvedOptions = function () {
    const res = OrigResolved.call(this);
    const c = readCfg();
    if (c.enabled && !res.timeZone) res.timeZone = c.tz;
    return res;
  };

  // 2. Patch Date.prototype.getTimezoneOffset
  Date.prototype.getTimezoneOffset = function () {
    const c = readCfg();
    if (!c.enabled || isNaN(this.getTime())) return OrigGetOffset.call(this);
    return getOffsetMinutesForTZ(this, c.tz);
  };

  // 3. Patch Date.prototype.toString / toTimeString / toDateString
  function shiftedParts(date, tz) {
    const parts = new OrigDTF("en-US", {
      timeZone: tz,
      weekday: "short",
      month: "short",
      day: "2-digit",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hour12: false
    }).formatToParts(date);
    const m = {};
    for (const p of parts) m[p.type] = p.value;
    if (m.hour === "24") m.hour = "00";
    return m;
  }

  Date.prototype.toDateString = function () {
    const c = readCfg();
    if (!c.enabled || isNaN(this.getTime())) return OrigToDateString.call(this);
    const m = shiftedParts(this, c.tz);
    return `${m.weekday} ${m.month} ${m.day} ${m.year}`;
  };

  Date.prototype.toTimeString = function () {
    const c = readCfg();
    if (!c.enabled || isNaN(this.getTime())) return OrigToTimeString.call(this);
    const m = shiftedParts(this, c.tz);
    const off = getOffsetMinutesForTZ(this, c.tz);
    return `${m.hour}:${m.minute}:${m.second} ${formatGMTOffset(off)} (${getTZLongName(this, c.tz)})`;
  };

  Date.prototype.toString = function () {
    const c = readCfg();
    if (!c.enabled || isNaN(this.getTime())) return OrigToString.call(this);
    return `${this.toDateString()} ${this.toTimeString()}`;
  };

  // 4. Patch toLocale*String
  Date.prototype.toLocaleString = function (locales, options) {
    const c = readCfg();
    if (!c.enabled) return OrigToLocaleString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = c.tz;
    return OrigToLocaleString.call(this, locales === undefined ? c.locale : locales, opts);
  };

  Date.prototype.toLocaleDateString = function (locales, options) {
    const c = readCfg();
    if (!c.enabled) return OrigToLocaleDateString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = c.tz;
    return OrigToLocaleDateString.call(this, locales === undefined ? c.locale : locales, opts);
  };

  Date.prototype.toLocaleTimeString = function (locales, options) {
    const c = readCfg();
    if (!c.enabled) return OrigToLocaleTimeString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = c.tz;
    return OrigToLocaleTimeString.call(this, locales === undefined ? c.locale : locales, opts);
  };

  // 5. Patch navigator.language & navigator.languages on foreign AI domains (aligns with Accept-Language: en-US)
  try {
    const origLangDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, "language");
    const origLangsDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, "languages");
    if (origLangDesc?.get) {
      Object.defineProperty(Navigator.prototype, "language", {
        get() {
          const c = readCfg();
          return c.enabled ? (c.locale || "en-US") : origLangDesc.get.call(this);
        },
        configurable: true
      });
    }
    if (origLangsDesc?.get) {
      Object.defineProperty(Navigator.prototype, "languages", {
        get() {
          const c = readCfg();
          if (!c.enabled) return origLangsDesc.get.call(this);
          const loc = c.locale || "en-US";
          const base = loc.split("-")[0];
          return Object.freeze(base && base !== loc ? [loc, base] : [loc]);
        },
        configurable: true
      });
    }
  } catch (_) {}
})();
