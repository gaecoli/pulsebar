(function () {
  const GUARD_SYM = Symbol.for("pb.tz.v2");
  if (window[GUARD_SYM]) return;
  Object.defineProperty(window, GUARD_SYM, { value: true, enumerable: false, configurable: false });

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

  window.addEventListener("pb_tz_sync_v2", (e) => {
    if (e?.detail && typeof e.detail === "object") {
      cfg = {
        enabled: !!e.detail.enabled,
        tz: e.detail.tz || cfg.tz,
        locale: e.detail.locale || cfg.locale
      };
    }
  });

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
    if (!cfg.enabled) return new OrigDTF(locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = cfg.tz;
    const loc = locales === undefined ? cfg.locale : locales;
    return new OrigDTF(loc, opts);
  }
  PatchedDTF.prototype = OrigDTF.prototype;
  PatchedDTF.supportedLocalesOf = OrigDTF.supportedLocalesOf.bind(OrigDTF);
  Object.defineProperty(Intl, "DateTimeFormat", { value: PatchedDTF, configurable: true, writable: true });

  OrigDTF.prototype.resolvedOptions = function () {
    const res = OrigResolved.call(this);
    if (cfg.enabled && !res.timeZone) res.timeZone = cfg.tz;
    return res;
  };

  // 2. Patch Date.prototype.getTimezoneOffset
  Date.prototype.getTimezoneOffset = function () {
    if (!cfg.enabled || isNaN(this.getTime())) return OrigGetOffset.call(this);
    return getOffsetMinutesForTZ(this, cfg.tz);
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
    if (!cfg.enabled || isNaN(this.getTime())) return OrigToDateString.call(this);
    const m = shiftedParts(this, cfg.tz);
    return `${m.weekday} ${m.month} ${m.day} ${m.year}`;
  };

  Date.prototype.toTimeString = function () {
    if (!cfg.enabled || isNaN(this.getTime())) return OrigToTimeString.call(this);
    const m = shiftedParts(this, cfg.tz);
    const off = getOffsetMinutesForTZ(this, cfg.tz);
    return `${m.hour}:${m.minute}:${m.second} ${formatGMTOffset(off)} (${getTZLongName(this, cfg.tz)})`;
  };

  Date.prototype.toString = function () {
    if (!cfg.enabled || isNaN(this.getTime())) return OrigToString.call(this);
    return `${this.toDateString()} ${this.toTimeString()}`;
  };

  // 4. Patch toLocale*String
  Date.prototype.toLocaleString = function (locales, options) {
    if (!cfg.enabled) return OrigToLocaleString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = cfg.tz;
    return OrigToLocaleString.call(this, locales === undefined ? cfg.locale : locales, opts);
  };

  Date.prototype.toLocaleDateString = function (locales, options) {
    if (!cfg.enabled) return OrigToLocaleDateString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = cfg.tz;
    return OrigToLocaleDateString.call(this, locales === undefined ? cfg.locale : locales, opts);
  };

  Date.prototype.toLocaleTimeString = function (locales, options) {
    if (!cfg.enabled) return OrigToLocaleTimeString.call(this, locales, options);
    const opts = options ? { ...options } : {};
    if (!opts.timeZone) opts.timeZone = cfg.tz;
    return OrigToLocaleTimeString.call(this, locales === undefined ? cfg.locale : locales, opts);
  };

  // 5. Patch navigator.language & navigator.languages when alignment is enabled
  try {
    const origLangDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, "language");
    const origLangsDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, "languages");
    if (origLangDesc?.get) {
      Object.defineProperty(Navigator.prototype, "language", {
        get() {
          return cfg.enabled ? (cfg.locale || "en-US") : origLangDesc.get.call(this);
        },
        configurable: true
      });
    }
    if (origLangsDesc?.get) {
      Object.defineProperty(Navigator.prototype, "languages", {
        get() {
          if (!cfg.enabled) return origLangsDesc.get.call(this);
          const loc = cfg.locale || "en-US";
          const base = loc.split("-")[0];
          return Object.freeze(base && base !== loc ? [loc, base] : [loc]);
        },
        configurable: true
      });
    }
  } catch (_) {}
})();
