// Makes the client hints match the Cobalt user agent the launcher sets
// Brave keeps sending empty hint headers and an empty navigator.userAgentData under a custom user agent
// Cobalt before 27 is not Chromium based and has no client hints at all so they are removed
// The same goes for the other TV browsers the presets copy (PS4 Firefox, Wii U, Tizen 2.4)
// Cobalt 27 and later reports its device brand and the Starboard platform, as VacuumTube found
// Runs in the page for navigator.userAgentData and in the extension worker for the request headers
// client-hints-rules.json strips every hint header from the first request on and the worker sets them back for Cobalt 27
(function () {
  var HINT_RULE_ID = 1000;
  var RESOURCE_TYPES = ["main_frame", "sub_frame", "stylesheet", "script", "image", "font", "object",
    "xmlhttprequest", "ping", "csp_report", "media", "websocket", "other"];

  // Hint values for a Cobalt user agent or null when it should send none
  function cobaltHints(userAgent) {
    var version = /Cobalt\/(\d+)\.([^\s;]*)/.exec(userAgent);
    if (!version || Number(version[1]) < 27) return null;
    // Cobalt ends its user agent with (<brand>, <model>) and then the aux field
    var device = /\(([^(),]+),[^()]*\)[^()]*$/.exec(userAgent);
    var brand = device ? device[1].trim() : "Cobalt";
    var fullVersion = (version[1] + "." + version[2]).split("-")[0].split(".").slice(0, 3).join(".");
    return {
      brands: [{ brand: brand, version: version[1] }],
      fullVersionList: [{ brand: brand, version: fullVersion }],
      fullVersion: fullVersion,
      mobile: false,
      platform: "Starboard",
      platformVersion: "",
      architecture: /arm|aarch64/i.test(userAgent) ? "arm" : "x86",
      bitness: "64",
      model: "",
      wow64: false
    };
  }

  function brandList(brands) {
    return brands.map(function (b) { return '"' + b.brand + '";v="' + b.version + '"'; }).join(", ");
  }

  var worker = typeof chrome !== "undefined" && chrome.declarativeNetRequest;
  var hints = cobaltHints(navigator.userAgent);

  if (worker) {
    var rules = hints ? [{
      id: HINT_RULE_ID,
      priority: 2,
      action: {
        type: "modifyHeaders",
        requestHeaders: [
          { header: "sec-ch-ua", operation: "set", value: brandList(hints.brands) },
          { header: "sec-ch-ua-mobile", operation: "set", value: "?0" },
          { header: "sec-ch-ua-platform", operation: "set", value: '"' + hints.platform + '"' }
        ]
      },
      condition: { resourceTypes: RESOURCE_TYPES }
    }] : [];
    chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [HINT_RULE_ID], addRules: rules });
    return;
  }

  try {
    if (!hints) {
      delete Navigator.prototype.userAgentData;
      return;
    }
    var data = {
      brands: hints.brands,
      mobile: hints.mobile,
      platform: hints.platform,
      getHighEntropyValues: function (keys) {
        var out = { brands: hints.brands, mobile: hints.mobile, platform: hints.platform };
        (keys || []).forEach(function (key) { if (key in hints) out[key] = hints[key]; });
        return Promise.resolve(out);
      },
      toJSON: function () { return { brands: hints.brands, mobile: hints.mobile, platform: hints.platform }; }
    };
    Object.defineProperty(Navigator.prototype, "userAgentData", { get: function () { return data; }, configurable: true });
  } catch (e) {}
})();
