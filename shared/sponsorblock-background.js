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
