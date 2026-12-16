"use strict";
globalThis.ClipmanLocalization = (() => {
  const catalogs = globalThis.ClipmanLocalizations || {};
  let language = "en";
  let catalog = {};

  function resolveLanguage(languages) {
    const list = Array.isArray(languages) ? languages : [languages];
    for (const raw of list) {
      if (typeof raw !== "string" || !raw) continue;
      const code = raw.toLowerCase().replace(/_/g, "-");
      if (code !== "zh" && !code.startsWith("zh-")) continue;
      const parts = code.split("-");
      if (parts.includes("hant")) return "en";
      const region = parts.length > 1 ? parts[parts.length - 1] : "";
      if (region === "tw" || region === "hk" || region === "mo") return "en";
      return "zh-CN";
    }
    return "en";
  }

  function load(languages) {
    language = resolveLanguage(languages);
    catalog = language !== "en" && catalogs[language] ? catalogs[language] : {};
    if (typeof document !== "undefined" && document.documentElement) {
      document.documentElement.lang = language === "zh-CN" ? "zh-CN" : "en";
    }
    return language;
  }

  function t(key) {
    if (!key) return key;
    return Object.prototype.hasOwnProperty.call(catalog, key) && catalog[key] ? catalog[key] : key;
  }

  function format(key, ...args) {
    return t(key).replace(/\{(\d+)\}/g, (match, index) => {
      const value = args[Number(index)];
      return value === undefined || value === null ? match : String(value);
    });
  }

  function apply(root = typeof document !== "undefined" ? document : null) {
    if (!root) return;
    for (const element of root.querySelectorAll("[data-i18n]")) {
      const key = element.getAttribute("data-i18n");
      if (key) element.textContent = t(key);
    }
    for (const element of root.querySelectorAll("[data-i18n-aria-label]")) {
      const key = element.getAttribute("data-i18n-aria-label");
      if (key) element.setAttribute("aria-label", t(key));
    }
    for (const element of root.querySelectorAll("[data-i18n-placeholder]")) {
      const key = element.getAttribute("data-i18n-placeholder");
      if (key) element.setAttribute("placeholder", t(key));
    }
  }

  if (typeof navigator !== "undefined" && typeof document !== "undefined") {
    const languages = navigator.languages && navigator.languages.length
      ? navigator.languages
      : [navigator.language || "en"];
    load(languages);
    apply(document);
  }

  return {
    resolveLanguage,
    load,
    t,
    format,
    apply,
    get language() { return language; }
  };
})();