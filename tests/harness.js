// Runs shared/inject.js in a fake browser with a controllable clock, player, video and gamepads
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const INJECT_PATH = path.join(__dirname, "..", "shared", "inject.js");

class FakeElement {
  constructor(tagName, props = {}) {
    this.tagName = tagName;
    this.style = {};
    this.children = [];
    this.textContent = "";
    this.listeners = {};
    this.removed = false;
    Object.assign(this, props);
  }
  get firstChild() {
    return this.children[0];
  }
  appendChild(child) {
    this.children.push(child);
    child.parentElement = this;
    return child;
  }
  remove() {
    this.removed = true;
  }
  addEventListener(type, fn) {
    (this.listeners[type] = this.listeners[type] || []).push(fn);
  }
  emit(type, arg) {
    (this.listeners[type] || []).forEach((fn) => fn(arg));
  }
  querySelector() {
    return null;
  }
  querySelectorAll() {
    return [];
  }
  contains(el) {
    for (; el; el = el.parentElement) if (el === this) return true;
    return false;
  }
  dispatchEvent(event) {
    (this.dispatched = this.dispatched || []).push(event);
    return true;
  }
}

function createKiosk(options = {}) {
  const clock = { now: 0, timers: [] };
  const store = { ...(options.store || {}) };
  const session = { ...(options.session || {}) };
  const location = { hash: "", reloads: 0, reload() { this.reloads++; } };
  const visitorResets = [];
  const windowListeners = {};
  const pads = [];

  const video = new FakeElement("VIDEO", { paused: false, ended: false, playbackRate: 1, currentTime: 0, error: null });
  let muted = false;
  Object.defineProperty(video, "muted", {
    get: () => muted,
    set: (value) => {
      const changed = value !== muted;
      muted = value;
      if (changed) video.emit("volumechange");
    },
  });

  const state = {
    time: 0,
    videoId: "vid1",
    debugInfo: "SSAP, CONTENT",
    live: false,
    seeks: [],
    qualities: [],
    ranges: [],
    loads: [],
    playerError: false,
    fetches: [],
    fetchResponse: null,
    frames: { total: 0, dropped: 0 },
  };
  video.getVideoPlaybackQuality = () => ({ totalVideoFrames: state.frames.total, droppedVideoFrames: state.frames.dropped });
  const player = new FakeElement("DIV", {
    isConnected: true,
    children: [video],
    getAvailableQualityLevels: () => options.qualityLevels || ["hd2160", "hd1440", "hd1080", "hd720", "large"],
    getVideoData: () => ({ video_id: state.videoId, isLive: state.live }),
    getStatsForNerds: () => ({ debug_info: state.debugInfo, codecs: "vp09.00.51.08 (313)", resolution: "3840x2160" }),
    getCurrentTime: () => state.time,
    getProgressState: () => ({ duration: 600 }),
    seekToLiveHead: () => state.seeks.push("live-edge"),
    seekTo: (t) => {
      state.seeks.push(t);
      state.time = t;
    },
    setPlaybackQuality: (q) => state.qualities.push(q),
    // Records the range and its top as the quality in use
    setPlaybackQualityRange: (min, max) => {
      state.ranges.push([min, max]);
      state.qualities.push(max);
    },
    getPlayerStateObject: () => ({ isError: state.playerError }),
    loadVideoById: (id, t, q) => state.loads.push([id, t, q]),
    pauseVideo: () => (video.paused = true),
    playVideo: () => (video.paused = false),
    querySelector: () => video,
  });

  const documentElement = new FakeElement("HTML");
  const elements = [];
  const walks = { count: 0 };
  const document = {
    title: "",
    documentElement,
    createElement: (tag) => new FakeElement(tag.toUpperCase()),
    querySelectorAll: () => {
      walks.count++;
      return [player, ...elements];
    },
    querySelector: () => video,
  };

  class Navigator {}
  Navigator.prototype.getGamepads = () => pads;
  class MediaCapabilities {}
  MediaCapabilities.prototype.decodingInfo = () => Promise.resolve({ supported: true, smooth: true, powerEfficient: true });
  class HTMLMediaElement {}
  HTMLMediaElement.prototype.canPlayType = () => "probably";
  class Element {}
  Element.prototype.attachShadow = function () {};

  const RealDate = Date;
  class FakeDate extends RealDate {
    static now() {
      return clock.now;
    }
  }

  const window = {
    addEventListener: (type, fn) => (windowListeners[type] = windowListeners[type] || []).push(fn),
    // Stands in for sponsorblock-bridge.js and its background lookup
    postMessage: (data) => {
      const deliver = (reply) => (windowListeners.message || []).forEach((fn) => fn({ source: window, data: reply }));
      deliver(data);
      // Stands in for the bridge and the worker removing the visitor cookies
      if (data && data.ytkiosk === "visitor-reset-request") {
        visitorResets.push(data);
        if (options.visitorResetReply !== false) {
          Promise.resolve().then(() => deliver({ ytkiosk: "visitor-reset-response", removed: ["VISITOR_INFO1_LIVE"] }));
        }
        return;
      }
      if (!data || data.ytkiosk !== "sponsorblock-request") return;
      state.fetches.push(
        `https://sponsor.ajay.app/api/skipSegments/${data.prefix}?categories=${encodeURIComponent(JSON.stringify(data.categories))}`,
      );
      if (state.fetchResponse === null) return;
      Promise.resolve().then(() => deliver({ ytkiosk: "sponsorblock-response", id: data.id, videos: state.fetchResponse }));
    },
  };
  window.top = window;

  // Resource timing entries reach the page through the observers it registered
  const resourceObservers = [];
  function resource(entries) {
    resourceObservers.forEach((fn) => fn({ getEntries: () => entries }));
  }

  const sandbox = {
    window,
    document,
    navigator: new Navigator(),
    Navigator,
    MediaCapabilities,
    HTMLMediaElement,
    Element,
    MediaSource: { isTypeSupported: () => true },
    PerformanceObserver: class {
      constructor(fn) {
        this.fn = fn;
      }
      observe() {
        resourceObservers.push(this.fn);
      }
    },
    localStorage: {
      getItem: (k) => (k in store ? store[k] : null),
      setItem: (k, v) => (store[k] = String(v)),
      removeItem: (k) => delete store[k],
    },
    sessionStorage: {
      getItem: (k) => (k in session ? session[k] : null),
      setItem: (k, v) => (session[k] = String(v)),
      removeItem: (k) => delete session[k],
    },
    location,
    crypto: require("crypto").webcrypto,
    TextEncoder,
    KeyboardEvent: class {
      constructor(type, init) {
        Object.assign(this, init, { type });
      }
    },
    Date: FakeDate,
    JSON,
    Math,
    Object,
    Array,
    String,
    Promise,
    Uint8Array,
    setInterval: (fn, ms) => {
      clock.timers.push({ fn, ms, next: clock.now + ms });
      return clock.timers.length;
    },
    clearInterval: () => {},
    setTimeout: (fn, ms) => {
      clock.timers.push({ fn, ms, next: clock.now + ms, once: true });
    },
  };
  vm.createContext(sandbox);
  let source = fs.readFileSync(INJECT_PATH, "utf8");
  for (const [placeholder, value] of Object.entries(options.replace || {})) source = source.split(placeholder).join(value);
  vm.runInContext(source, sandbox);

  function advance(ms) {
    const end = clock.now + ms;
    for (;;) {
      const next = clock.timers.reduce((a, t) => (t.next < a.next ? t : a), { next: Infinity });
      if (next.next > end) break;
      clock.now = next.next;
      if (next.once) clock.timers.splice(clock.timers.indexOf(next), 1);
      else next.next += next.ms;
      next.fn();
    }
    clock.now = end;
  }

  function key(type, keyName, extra = {}) {
    const event = {
      type,
      key: keyName,
      repeat: false,
      prevented: false,
      preventDefault() {
        this.prevented = true;
      },
      stopImmediatePropagation() {},
      ...extra,
    };
    (windowListeners[type] || []).forEach((fn) => fn(event));
    return event;
  }

  function openExitMenu() {
    key("keydown", "Escape");
    key("keydown", "Enter");
  }

  function setPad(mapping, pressedButtons) {
    const buttons = Array.from({ length: 17 }, (_, i) => ({ pressed: pressedButtons.includes(i) }));
    pads.length = 0;
    pads.push({ mapping, buttons });
  }

  function exitDialogOpen() {
    return documentElement.children.some((el) => !el.removed);
  }

  function log(type) {
    const entries = JSON.parse(store["ytkiosk-adlog"] || "[]");
    return type ? entries.filter((e) => e.type === type) : entries;
  }

  // Adds a text leaf under a chain of ancestors given outermost first
  function addText(text, ancestorTags = []) {
    let parent = null;
    for (const tag of ancestorTags) {
      const el = new FakeElement(tag);
      if (parent) parent.appendChild(el);
      parent = el;
    }
    const leaf = new FakeElement("SPAN", { textContent: text });
    if (parent) parent.appendChild(leaf);
    elements.push(leaf);
    return leaf;
  }

  return { sandbox, state, video, player, document, store, advance, key, openExitMenu, setPad, exitDialogOpen, log, clock, addText, walks, resource, session, location, visitorResets, FakeElement };
}

module.exports = { createKiosk, INJECT_PATH, FakeElement };
