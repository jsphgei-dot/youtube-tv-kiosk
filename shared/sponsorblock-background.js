// Looks up SponsorBlock segments for the bridge since extension workers are not bound by the page policy
chrome.runtime.onMessage.addListener(function (message, sender, sendResponse) {
  if (!message || message.type !== "ytkiosk-sponsorblock") return;
  if (!/^[0-9a-f]{4}$/.test(message.prefix)) return;
  var categories = (message.categories || []).filter(function (c) { return /^[a-z_]+$/.test(c); });
  fetch("https://sponsor.ajay.app/api/skipSegments/" + message.prefix +
    "?categories=" + encodeURIComponent(JSON.stringify(categories)))
    .then(function (res) {
      // 404 means no video under this prefix has segments
      if (res.status === 404) return [];
      if (!res.ok) throw new Error("HTTP " + res.status);
      return res.json();
    })
    .then(function (videos) { sendResponse({ videos: videos }); })
    .catch(function (e) { sendResponse({ error: String(e && e.message || e) }); });
  return true;
});
// Removes YouTube's visitor cookies so the next page load gets a new visitor id while the sign in stays
// inject.js asks for this once per launch when the streams show the visitor id is in the attestation A/B test
var VISITOR_COOKIES = ["VISITOR_INFO1_LIVE", "VISITOR_PRIVACY_METADATA"];
chrome.runtime.onMessage.addListener(function (message, sender, sendResponse) {
  if (!message || message.type !== "ytkiosk-visitor-reset") return;
  if (!chrome.cookies) {
    sendResponse({ removed: [] });
    return;
  }
  Promise.all(VISITOR_COOKIES.map(function (name) {
    return chrome.cookies.remove({ url: "https://www.youtube.com/", name: name })
      .then(function (details) { return details ? name : null; }, function () { return null; });
  })).then(function (names) { sendResponse({ removed: names.filter(Boolean) }); });
  return true;
});
