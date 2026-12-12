// Relays SponsorBlock lookups from inject.js to the background worker
// The youtube.com/tv page policy blocks inject.js from reaching the SponsorBlock API itself
window.addEventListener("message", function (event) {
  var data = event.data;
  if (event.source !== window || !data || data.ytkiosk !== "sponsorblock-request") return;
  if (!/^[0-9a-f]{4}$/.test(data.prefix) || !Array.isArray(data.categories)) return;
  chrome.runtime.sendMessage({ type: "ytkiosk-sponsorblock", prefix: data.prefix, categories: data.categories }, function (response) {
    if (chrome.runtime.lastError) response = null;
    window.postMessage({ ytkiosk: "sponsorblock-response", id: data.id, videos: response && response.videos, error: response ? response.error : "no response" }, "*");
  });
});
// Relays the visitor id reset from inject.js to the background worker
// The visitor cookies are HttpOnly so only the worker can remove them
window.addEventListener("message", function (event) {
  var data = event.data;
  if (event.source !== window || !data || data.ytkiosk !== "visitor-reset-request") return;
  chrome.runtime.sendMessage({ type: "ytkiosk-visitor-reset" }, function (response) {
    if (chrome.runtime.lastError) response = null;
    window.postMessage({ ytkiosk: "visitor-reset-response", removed: response ? response.removed : null }, "*");
  });
});
