const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const SOURCE = fs.readFileSync(path.join(__dirname, "..", "shared", "client-hints.js"), "utf8");
const KIOSK_UA = "Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; youtube-tv-kiosk/1.0";
const COBALT_27_UA =
  "Mozilla/5.0 (X11; Linux x86_64) Cobalt/27.lts.3.1040976-gold (unlike Gecko) v8/13.8.258.54-jit gles Starboard/18, Acme_DESKTOP_x8664_2026/1.0 (Acme, Linux) com.example/1.0";

// Runs client-hints.js as the page would with Brave's empty userAgentData under a custom user agent
function runInPage(userAgent) {
  class Navigator {}
  Object.defineProperty(Navigator.prototype, "userAgentData", { get: () => ({ brands: [], platform: "" }), configurable: true });
  Object.defineProperty(Navigator.prototype, "userAgent", { get: () => userAgent, configurable: true });
  const sandbox = { Navigator, navigator: new Navigator(), Promise, Object };
  vm.createContext(sandbox);
  vm.runInContext(SOURCE, sandbox);
  return sandbox.navigator;
}

// Runs client-hints.js as the extension worker would and returns the session rule update
function runInWorker(userAgent) {
  const updates = [];
  const sandbox = { navigator: { userAgent }, chrome: { declarativeNetRequest: { updateSessionRules: (u) => updates.push(u) } } };
  vm.createContext(sandbox);
  vm.runInContext(SOURCE, sandbox);
  return updates;
}

test("the kiosk's cobalt 19 user agent gets no client hints in the page like a real cobalt 19", () => {
  const navigator = runInPage(KIOSK_UA);
  assert.equal(navigator.userAgentData, undefined);
  assert.ok(!("userAgentData" in navigator));
});

test("the kiosk's cobalt 19 user agent adds no header rules so the static rules strip every hint", () => {
  const updates = runInWorker(KIOSK_UA);
  assert.equal(updates.length, 1);
  assert.deepEqual(JSON.parse(JSON.stringify(updates[0].addRules)), []);
  assert.deepEqual(JSON.parse(JSON.stringify(updates[0].removeRuleIds)), [1000], "a rule from an older user agent is cleared");
});

test("a cobalt 27 user agent reports its device brand and the starboard platform", async () => {
  const navigator = runInPage(COBALT_27_UA);
  const data = navigator.userAgentData;
  assert.deepEqual(JSON.parse(JSON.stringify(data.brands)), [{ brand: "Acme", version: "27" }]);
  assert.equal(data.platform, "Starboard");
  assert.equal(data.mobile, false);
  const high = await data.getHighEntropyValues(["fullVersionList", "architecture"]);
  assert.deepEqual(JSON.parse(JSON.stringify(high.fullVersionList)), [{ brand: "Acme", version: "27.lts.3" }]);
  assert.equal(high.architecture, "x86");

  const [update] = runInWorker(COBALT_27_UA);
  const headers = Object.fromEntries(update.addRules[0].action.requestHeaders.map((h) => [h.header, h.value]));
  assert.deepEqual(headers, { "sec-ch-ua": '"Acme";v="27"', "sec-ch-ua-mobile": "?0", "sec-ch-ua-platform": '"Starboard"' });
  assert.ok(update.addRules[0].priority > 1, "outranks the static rule that removes the headers");
});
