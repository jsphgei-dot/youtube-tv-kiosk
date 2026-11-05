const test = require("node:test");
const assert = require("node:assert/strict");
const { createKiosk } = require("./harness");

const AV1 = 'video/mp4; codecs="av01.0.12M.08"';

// Plays content for the given seconds with a timeupdate every quarter second
function playContent(k, seconds) {
  for (let i = 0; i < seconds * 4; i++) {
    k.state.time += 0.25;
    k.advance(250);
    k.video.emit("timeupdate");
  }
}

// Waits out the reload grace period while paused so the wait itself does not count as a stall
function passReloadGrace(k) {
  k.video.paused = true;
  k.advance(5000);
  k.video.paused = false;
}

// Advances in small steps until an entry of the given type is logged
function waitForLog(k, type, maxMs = 3000) {
  for (let waited = 0; waited < maxMs; waited += 50) {
    if (k.log(type).length) return true;
    k.advance(50);
  }
  return k.log(type).length > 0;
}

test("codec checks are left untouched so av1 works where the device supports it", async () => {
  const k = createKiosk();
  const s = k.sandbox;
  assert.equal(s.HTMLMediaElement.prototype.canPlayType.call({}, AV1), "probably");
  assert.equal(s.MediaSource.isTypeSupported(AV1), true);
  const av1 = await s.MediaCapabilities.prototype.decodingInfo.call({}, { video: { contentType: AV1 } });
  assert.equal(av1.supported, true);
});

test("escape plus enter opens the exit menu but escape alone does not", () => {
  const k = createKiosk();
  k.key("keydown", "Escape");
  assert.equal(k.exitDialogOpen(), false);
  k.key("keydown", "Enter");
  assert.equal(k.exitDialogOpen(), true);
});

test("held enter repeat does not dismiss the exit menu", () => {
  const k = createKiosk();
  k.openExitMenu();
  k.key("keydown", "Enter", { repeat: true });
  assert.equal(k.exitDialogOpen(), true);
});

test("choosing exit writes the exit token into the page title", () => {
  const k = createKiosk();
  k.openExitMenu();
  k.key("keyup", "Escape");
  k.key("keyup", "Enter");
  k.key("keydown", "ArrowRight");
  k.key("keydown", "Enter");
  assert.equal(k.document.title, "__YTKIOSK_EXIT_TOKEN__");
});

test("cancel is the default choice in the exit menu", () => {
  const k = createKiosk();
  k.openExitMenu();
  k.key("keyup", "Enter");
  k.key("keydown", "Enter");
  assert.equal(k.exitDialogOpen(), false);
  assert.notEqual(k.document.title, "__YTKIOSK_EXIT_TOKEN__");
});

for (const [mapping, l3, r3] of [
  ["standard", 10, 11],
  ["", 9, 10],
]) {
  test(`holding l3 plus r3 opens the exit menu with ${mapping || "raw"} mapping`, () => {
    const k = createKiosk();
    k.setPad(mapping, [l3, r3]);
    k.advance(500);
    assert.equal(k.exitDialogOpen(), false, "should need a full second hold");
    k.advance(700);
    assert.equal(k.exitDialogOpen(), true);
  });
}

test("a quick l3 plus r3 tap does not open the exit menu", () => {
  const k = createKiosk();
  k.setPad("standard", [10, 11]);
  k.advance(400);
  k.setPad("standard", []);
  k.advance(2000);
  assert.equal(k.exitDialogOpen(), false);
});

test("stitched ads are muted and overskip rewinds to the pre-ad position", () => {
  const k = createKiosk();
  k.advance(1500);
  playContent(k, 10);
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  assert.equal(k.video.muted, true);
  k.video.muted = false;
  assert.equal(k.video.muted, true, "player unmute during ad is undone");
  k.advance(1000);
  k.state.debugInfo = "SSAP, CONTENT";
  k.state.time = 612;
  k.advance(3000);
  assert.equal(k.state.time, 10);
  assert.equal(k.video.muted, false);
  assert.equal(k.video.playbackRate, 1);
  assert.equal(k.log("ad-end").length, 1);
});

test("ads on a livestream jump to the live edge instead of rewinding", () => {
  const k = createKiosk();
  k.state.live = true;
  k.advance(1500);
  playContent(k, 10);
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  k.advance(1000);
  k.state.debugInfo = "SSAP, CONTENT";
  k.advance(3000);
  assert.equal(k.state.seeks.at(-1), "live-edge");
  assert.equal(k.log("ad-end")[0].live, true);
});

test("back to back ads stay muted through the gap between them", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  k.state.debugInfo = "SSAP, CONTENT";
  k.advance(1000);
  assert.equal(k.video.muted, true, "one quiet tick is not the end of the break");
  k.state.debugInfo = "SSAP, AD";
  k.advance(1000);
  assert.equal(k.video.muted, true);
});

test("skip is pressed with enter as soon as it shows up while the ad keeps fast forwarding", () => {
  const k = createKiosk();
  k.advance(1500);
  playContent(k, 10);
  k.addText("Sponsored", ["YTLR-AD-BADGE"]);
  k.advance(1000);
  assert.equal(k.video.playbackRate, 16);
  k.video.currentTime = 9;
  const label = k.addText("Skip ad", ["YTLR-SKIP-BUTTON-RENDERER"]);
  const button = label.parentElement;
  k.advance(250);
  const presses = () => (button.dispatched || []).map((e) => `${e.type}:${e.keyCode}`);
  assert.deepEqual(presses(), ["keydown:13", "keyup:13"], "pressed on the next quick check instead of the next full second");
  k.advance(750);
  assert.equal(k.video.playbackRate, 16, "a visible skip button does not stop the fast forward");
  k.video.currentTime = 0;
  k.advance(1000);
  assert.equal(presses().length, 8, "presses stop once the ad video jumps back");
});

test("a skip label is not pressed when no ad is playing", () => {
  const k = createKiosk();
  const label = k.addText("Skip", ["YTLR-BUTTON"]);
  k.video.paused = true;
  k.advance(5000);
  assert.equal(label.parentElement.dispatched, undefined);
});

test("decode errors step quality down to 1080p then 720p and then stop", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.time = 42;
  k.video.error = { code: 3, message: "decode" };
  k.video.emit("error");
  assert.deepEqual(k.state.loads[0], ["vid1", 42, "hd1080"]);
  k.video.emit("error");
  assert.equal(k.state.loads.length, 1, "a second error right after the reload belongs to the old load");
  passReloadGrace(k);
  k.video.emit("error");
  assert.deepEqual(k.state.loads[1], ["vid1", 42, "hd720"]);
  passReloadGrace(k);
  k.video.emit("error");
  assert.equal(k.state.loads.length, 2);
  k.advance(1500);
  assert.equal(k.state.qualities.at(-1), "hd720");
});

test("a stalled video is retried at the same quality and then steps down but a paused one is not", () => {
  const k = createKiosk();
  k.advance(1500);
  k.video.paused = true;
  k.advance(30000);
  assert.equal(k.state.loads.length, 0);
  k.video.paused = false;
  k.advance(12000);
  assert.deepEqual(k.state.loads, [["vid1", 0, undefined]]);
  assert.equal(k.log("retry")[0].reason, "stall");
  assert.equal(k.log("quality-fallback").length, 0);
  k.advance(12000);
  assert.equal(k.state.loads.length, 2);
  assert.equal(k.log("quality-fallback")[0].reason, "stall");
  assert.equal(k.state.loads[1][2], "hd1080");
});

test("the shorts shelf is hidden but the shorts nav entry is not", () => {
  const k = createKiosk();
  const shelfLeaf = k.addText("Shorts", ["YTLR-SHELF-RENDERER", "DIV"]);
  const navLeaf = k.addText("Shorts", ["YTLR-NAV-ITEM"]);
  k.advance(1000);
  assert.equal(shelfLeaf.parentElement.parentElement.style.display, "none");
  assert.notEqual(navLeaf.parentElement.style.display, "none");
});

test("the are you still watching prompt is dismissed once", () => {
  const k = createKiosk();
  const leaf = k.addText("Are you still watching?", ["YTLR-DIALOG"]);
  const dialog = leaf.parentElement;
  let clicks = 0;
  const button = new k.FakeElement("YTLR-BUTTON", { click: () => clicks++ });
  dialog.querySelector = (selector) => (selector === "[focused]" ? button : null);
  k.advance(3000);
  assert.equal(clicks, 1);
});

test("page text checks walk the page at most once per second", () => {
  const k = createKiosk();
  k.advance(1000);
  const before = k.walks.count;
  k.advance(10000);
  assert.ok(k.walks.count - before <= 10, `walked ${k.walks.count - before} times in 10s`);
});

test("sponsorblock looks up a hash prefix and skips only the matching video's segments", async () => {
  const k = createKiosk();
  const videoId = "dQw4w9WgXcQ";
  const prefix = require("crypto").createHash("sha256").update(videoId).digest("hex").slice(0, 4);
  k.state.videoId = videoId;
  k.state.fetchResponse = [
    { videoID: "otherVideo1", segments: [{ segment: [0, 100], category: "sponsor" }] },
    { videoID: videoId, segments: [{ segment: [5, 20], category: "sponsor" }] },
  ];
  k.advance(1500);
  await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(k.state.fetches.length, 1);
  assert.ok(k.state.fetches[0].startsWith(`https://sponsor.ajay.app/api/skipSegments/${prefix}?`), k.state.fetches[0]);
  assert.ok(!k.state.fetches[0].includes(videoId), "the full video id must not be sent");
  k.state.time = 6;
  k.advance(1500);
  assert.deepEqual(k.state.seeks, [20]);
  assert.equal(k.log("sponsorblock")[0].segments, 1);
  assert.equal(k.log("sponsorblock-skip").length, 1);
});

test("sponsorblock goes through the extension bridge instead of fetching from the page", () => {
  const k = createKiosk();
  k.sandbox.fetch = () => {
    throw new Error("the youtube.com/tv page policy blocks this");
  };
  k.advance(1500);
  return new Promise((resolve) => setTimeout(resolve, 50)).then(() => assert.equal(k.state.fetches.length, 1));
});

test("a video that needed a fallback starts at that quality on the next launch", () => {
  const first = createKiosk();
  first.advance(1500);
  first.video.error = { code: 3 };
  first.video.emit("error");
  passReloadGrace(first);
  first.video.emit("error");
  const second = createKiosk({ store: first.store });
  second.advance(1500);
  assert.equal(second.state.qualities.at(-1), "hd720");
  second.video.error = { code: 3 };
  second.video.emit("error");
  assert.equal(second.state.loads.length, 0, "already at the lowest fallback");
  const other = createKiosk({ store: first.store });
  other.state.videoId = "vid2";
  other.advance(1500);
  assert.equal(other.state.qualities.at(-1), "hd2160", "other videos are unaffected");
});

test("sponsorblock asks for the categories set in the launcher", async () => {
  const categories = async (replace) => {
    const k = createKiosk({ replace });
    k.advance(1500);
    await new Promise((resolve) => setTimeout(resolve, 50));
    return JSON.parse(decodeURIComponent(k.state.fetches[0].split("categories=")[1]));
  };
  assert.deepEqual(await categories({ __YTKIOSK_SPONSORBLOCK_CATEGORIES__: "sponsor,selfpromo,intro" }), ["sponsor", "selfpromo", "intro"]);
  assert.deepEqual(await categories({}), ["sponsor"]);
});

test("saved fallbacks expire after the set number of days, a day by default, and 0 keeps them for good", () => {
  const savedDaysAgo = (age) => ({ "ytkiosk-quality-caps": JSON.stringify({ vid1: { step: 0, at: -age * 86400000 } }) });
  const later = (days, age = 8) => {
    const k = createKiosk({ store: savedDaysAgo(age), replace: days === null ? {} : { __YTKIOSK_FALLBACK_DAYS__: String(days) } });
    k.advance(1500);
    return k.state.qualities.at(-1);
  };
  assert.equal(later(7), "hd2160", "a fallback saved 8 days ago expired after 7 days");
  assert.equal(later(30), "hd1080", "still saved within 30 days");
  assert.equal(later(0), "hd1080", "kept for good with 0");
  assert.equal(later(null, 2), "hd2160", "expired after a day without the setting");
  assert.equal(later(null, 0.5), "hd1080", "still saved on the same day without the setting");
});

test("older saved fallbacks are stamped once so they can expire", () => {
  const k = createKiosk({ store: { "ytkiosk-quality-caps": JSON.stringify({ vid1: 0 }) } });
  assert.deepEqual(JSON.parse(k.store["ytkiosk-quality-caps"]), { vid1: { step: 0, at: 0 } });
});

test("a fallback on a livestream reloads at the live edge", () => {
  const k = createKiosk();
  k.state.live = true;
  k.advance(1500);
  k.state.time = 3600;
  k.video.error = { code: 3 };
  k.video.emit("error");
  assert.deepEqual(k.state.loads[0], ["vid1", undefined, "hd1080"]);
  assert.equal(k.log("quality-fallback")[0].live, true);
});

test("saved quality caps are trimmed to the newest 200 videos", () => {
  const caps = {};
  for (let i = 0; i < 200; i++) caps[`old${String(i).padStart(8, "0")}`] = 0;
  const k = createKiosk({ store: { "ytkiosk-quality-caps": JSON.stringify(caps) } });
  k.advance(1500);
  k.video.error = { code: 3 };
  k.video.emit("error");
  const saved = JSON.parse(k.store["ytkiosk-quality-caps"]);
  const ids = Object.keys(saved);
  assert.equal(ids.length, 200);
  assert.equal(ids.at(-1), "vid1");
  assert.ok(!("old00000000" in saved), "oldest entry dropped");
});

test("the extension log keeps the newest 150 entries", () => {
  const old = Array.from({ length: 200 }, (_, i) => ({ type: "old", i }));
  const k = createKiosk({ store: { "ytkiosk-adlog": JSON.stringify(old) } });
  k.advance(1500);
  const log = k.log();
  assert.equal(log.length, 150);
  assert.ok(log.some((e) => e.type === "probe"), "new entries kept");
  assert.equal(log[0].i, 200 - (150 - log.filter((e) => e.type !== "old").length), "oldest entries dropped");
});

test("ad end stays muted through the rewind and unmutes only when playback resumes", () => {
  const k = createKiosk();
  k.advance(1500);
  playContent(k, 5);
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  k.advance(1000);
  k.state.debugInfo = "SSAP, CONTENT";
  k.state.time = 300;
  assert.ok(waitForLog(k, "ad-end"), "ad break ended");
  assert.equal(k.video.paused, true, "paused right after the break");
  assert.equal(k.video.muted, true, "still muted during the rewind");
  assert.equal(k.state.time, 5, "already rewound while paused");
  k.advance(600);
  assert.equal(k.video.paused, false, "resumed after the delay");
  assert.equal(k.video.muted, false, "unmuted together with the resume");
});

// Plays at 60 fps for the given seconds dropping the given share of frames
function playFrames(k, seconds, droppedShare) {
  for (let i = 0; i < seconds * 4; i++) {
    k.state.frames.total += 15;
    k.state.frames.dropped += Math.round(15 * droppedShare);
    k.state.time += 0.25;
    k.video.currentTime += 0.25;
    k.advance(250);
  }
}

test("heavy frame drops step quality down with the default 20 percent threshold", () => {
  const k = createKiosk();
  k.advance(1500);
  playFrames(k, 14, 0.4);
  assert.equal(k.state.loads.length, 1);
  assert.match(k.log("quality-fallback")[0].reason, /^dropped 4\d%$/);
});

test("light frame drops below the threshold do not trigger a fallback", () => {
  const k = createKiosk();
  k.advance(1500);
  playFrames(k, 30, 0.1);
  assert.equal(k.state.loads.length, 0);
});

test("the dropped frame threshold can be raised by the launcher setting", () => {
  const k = createKiosk({ replace: { __YTKIOSK_DROPPED_FRAME_PERCENT__: "50" } });
  k.advance(1500);
  playFrames(k, 30, 0.4);
  assert.equal(k.state.loads.length, 0);
});

test("a dropped frame threshold of 0 turns the check off", () => {
  const k = createKiosk({ replace: { __YTKIOSK_DROPPED_FRAME_PERCENT__: "0" } });
  k.advance(1500);
  playFrames(k, 30, 0.9);
  assert.equal(k.state.loads.length, 0);
});

test("frames dropped while paused or during ads are not counted", () => {
  const k = createKiosk();
  k.advance(1500);
  k.video.paused = true;
  k.state.frames.total += 600;
  k.state.frames.dropped += 500;
  k.advance(15000);
  k.video.paused = false;
  playFrames(k, 14, 0.05);
  assert.equal(k.state.loads.length, 0);
});

test("a pre-roll rewinds to where the video started instead of the beginning", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.videoId = "vid2";
  k.state.time = 754;
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  k.advance(1000);
  k.state.debugInfo = "SSAP, CONTENT";
  k.state.time = 900;
  k.advance(3000);
  assert.equal(k.state.seeks.at(-1), 754);
  assert.equal(k.log("ad-end")[0].resumeAt, 754);
});

test("an ad starting during the post-ad pause does not leave the video stuck muted", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.debugInfo = "SSAP, AD";
  k.video.emit("timeupdate");
  k.state.debugInfo = "SSAP, CONTENT";
  waitForLog(k, "ad-end");
  k.state.debugInfo = "SSAP, AD";
  k.advance(1000);
  k.state.debugInfo = "SSAP, CONTENT";
  k.advance(5000);
  assert.equal(k.log("ad-end").length, 2);
  assert.equal(k.video.muted, false);
});

test("a max quality setting caps playback and fallbacks step down from it", () => {
  const k = createKiosk({ replace: { __YTKIOSK_MAX_QUALITY__: "1080" } });
  k.advance(1500);
  assert.equal(k.state.qualities.at(-1), "hd1080", "capped even though 4k is available");
  k.video.error = { code: 3 };
  k.video.emit("error");
  assert.deepEqual(k.state.loads[0].slice(2), ["hd720"]);
  passReloadGrace(k);
  k.video.emit("error");
  assert.deepEqual(k.state.loads[1].slice(2), ["large"]);
});

test("without a max quality setting the best available quality is used", () => {
  const k = createKiosk();
  k.advance(1500);
  assert.equal(k.state.qualities.at(-1), "hd2160");
});

test("repeated short rebuffering steps quality down", () => {
  const k = createKiosk();
  k.advance(1500);
  for (let i = 0; i < 3; i++) {
    playFrames(k, 15, 0);
    k.video.emit("waiting");
  }
  assert.equal(k.state.loads.length, 1);
  assert.equal(k.log("quality-fallback")[0].reason, "rebuffering");
});

test("buffering right after a seek or while paused is not counted as rebuffering", () => {
  const k = createKiosk();
  k.advance(1500);
  for (let i = 0; i < 5; i++) {
    playFrames(k, 5, 0);
    k.video.emit("seeking");
    k.video.emit("waiting");
  }
  k.video.paused = true;
  for (let i = 0; i < 5; i++) {
    k.advance(5000);
    k.video.emit("waiting");
  }
  assert.equal(k.state.loads.length, 0);
});

test("a rebuffer limit of 0 turns rebuffering detection off", () => {
  const k = createKiosk({ replace: { __YTKIOSK_REBUFFER_LIMIT__: "0" } });
  k.advance(1500);
  for (let i = 0; i < 6; i++) {
    playFrames(k, 5, 0);
    k.video.emit("waiting");
  }
  assert.equal(k.state.loads.length, 0);
});

test("the quality range lets the player drop to the lowest fallback by itself instead of locking it", () => {
  const k = createKiosk();
  k.advance(1500);
  assert.deepEqual(k.state.ranges.at(-1), ["hd720", "hd2160"]);
  assert.ok(!k.state.qualities.includes(undefined));
  const capped = createKiosk({ replace: { __YTKIOSK_MAX_QUALITY__: "720" } });
  capped.advance(1500);
  assert.deepEqual(capped.state.ranges.at(-1), ["medium", "hd720"], "the floor follows the max quality setting");
  const lowest = createKiosk({ store: { "ytkiosk-quality-caps": JSON.stringify({ vid1: { step: 1, at: 0 } }) } });
  lowest.advance(1500);
  assert.deepEqual(lowest.state.ranges.at(-1), ["hd720", "hd720"], "the last fallback is the floor itself");
});

test("network errors are retried once at the same quality before stepping down", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.time = 12;
  k.video.error = { code: 2, message: "network" };
  k.video.emit("error");
  assert.deepEqual(k.state.loads, [["vid1", 12, undefined]]);
  assert.equal(k.log("retry")[0].reason, "error 2");
  assert.equal(k.store["ytkiosk-quality-caps"], undefined, "a retry saves no fallback");
  passReloadGrace(k);
  k.video.emit("error");
  assert.deepEqual(k.state.loads[1], ["vid1", 12, "hd1080"]);
});

test("a player error is logged with its details, retried and then stepped down", () => {
  const k = createKiosk();
  k.advance(1500);
  k.player.emit("onDetailedError", { errorCode: "fmt.unplayable", errorDetail: "1", message: "Something went wrong" });
  k.state.playerError = true;
  k.advance(1500);
  assert.equal(k.log("player-error").length, 1, "the error state seen right after the event is the same error");
  assert.deepEqual(k.log("player-error")[0], { type: "player-error", videoId: "vid1", code: "fmt.unplayable", detail: "1", message: "Something went wrong", at: k.log("player-error")[0].at });
  assert.equal(k.state.loads.length, 1);
  assert.equal(k.log("retry")[0].reason, "player error fmt.unplayable");
  k.state.playerError = false;
  passReloadGrace(k);
  k.state.playerError = true;
  k.advance(1500);
  assert.equal(k.log("player-error").length, 2);
  assert.equal(k.state.loads[1][2], "hd1080");
});

test("a player error state without an event is still caught", () => {
  const k = createKiosk();
  k.advance(1500);
  k.state.playerError = true;
  k.advance(1500);
  assert.equal(k.log("player-error")[0].code, undefined);
  assert.equal(k.log("retry")[0].reason, "player error unknown");
});
