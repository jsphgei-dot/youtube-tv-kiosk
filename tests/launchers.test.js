const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");
const { INJECT_PATH } = require("./harness");

const ROOT = path.join(__dirname, "..");
const LINUX = path.join(ROOT, "linux", "youtube-tv-kiosk.sh");
const WINDOWS = path.join(ROOT, "windows", "youtube-tv-kiosk.ps1");
const LINUX_ADLOG = path.join(ROOT, "linux", "youtube-tv-adlog");
const WINDOWS_ADLOG = path.join(ROOT, "windows", "youtube-tv-adlog.ps1");

// The command has to run, not just be found, since on Windows python3 can be the Microsoft Store placeholder
function has(cmd) {
  return spawnSync(cmd, ["--version"], { stdio: "ignore" }).status === 0;
}

// Pulls the body of a quoted heredoc that writes the named file
function heredoc(script, file) {
  const match = script.match(new RegExp(`cat > "\\$EXT_DIR/${file}" <<'?EOF'?\\n([\\s\\S]*?)\\nEOF\\n`));
  assert.ok(match, `heredoc for ${file} not found`);
  return match[1];
}

test("shared inject.js parses", () => {
  execFileSync(process.execPath, ["--check", INJECT_PATH]);
});

test("linux launcher passes bash syntax check", () => {
  execFileSync("bash", ["-n", LINUX]);
});

test("linux launcher passes shellcheck", { skip: !has("shellcheck") && "shellcheck not installed" }, () => {
  execFileSync("shellcheck", ["-S", "error", LINUX]);
});

test("linux extension files written by heredoc parse", () => {
  const script = fs.readFileSync(LINUX, "utf8");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ytkiosk-"));
  for (const file of ["exit-bridge.js", "background.js"]) {
    const out = path.join(dir, file);
    fs.writeFileSync(out, heredoc(script, file));
    execFileSync(process.execPath, ["--check", out]);
  }
  JSON.parse(heredoc(script, "manifest.json"));
  fs.rmSync(dir, { recursive: true });
});

test("windows launcher and log reader parse in powershell", { skip: !has("pwsh") && "pwsh not installed" }, () => {
  // -Command joins any further arguments onto the command text instead of passing them as $args, so the path goes in it
  const check = (file) =>
    `$e = $null; [System.Management.Automation.Language.Parser]::ParseFile('${file.replace(/'/g, "''")}', [ref]$null, [ref]$e) | Out-Null; if ($e) { $e; exit 1 }`;
  for (const file of [WINDOWS, WINDOWS_ADLOG]) execFileSync("pwsh", ["-NoProfile", "-Command", check(file)]);
});

// Writes a Brave local storage journal holding each log value as its own write in order
function writeJournal(dir, values) {
  const logKey = fs.readFileSync(INJECT_PATH, "utf8").match(/AD_LOG_KEY = "([^"]+)"/)[1];
  const key = Buffer.from(`_https://www.youtube.com\x00\x01${logKey}`, "latin1");
  const varint = (n) => {
    const out = [];
    for (; n >= 0x80; n >>>= 7) out.push((n & 0x7f) | 0x80);
    out.push(n);
    return Buffer.from(out);
  };
  const records = values.map((value, i) => {
    const head = Buffer.alloc(12);
    head.writeBigUInt64LE(BigInt(i + 1));
    head.writeUInt32LE(1, 8);
    const batch = Buffer.concat([head, Buffer.from([1]), varint(key.length), key, varint(value.length), value]);
    const header = Buffer.alloc(7);
    header.writeUInt16LE(batch.length, 4);
    header[6] = 1;
    return Buffer.concat([header, batch]);
  });
  const leveldb = path.join(dir, "Default", "Local Storage", "leveldb");
  fs.mkdirSync(leveldb, { recursive: true });
  fs.writeFileSync(path.join(leveldb, "000003.log"), Buffer.concat(records));
}

test("linux log reader prints the newest saved log", { skip: !has("python3") && "python3 not installed" }, () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ytkiosk-"));
  const older = [{ type: "probe", at: "2026-01-01T00:00:00.000Z" }];
  const newer = [...older, { type: "ad-start", videoId: "vid\u00b71", at: "2026-01-01T00:00:05.000Z" }];
  writeJournal(dir, [
    Buffer.concat([Buffer.from([1]), Buffer.from(JSON.stringify(older), "latin1")]),
    Buffer.concat([Buffer.from([0]), Buffer.from(JSON.stringify(newer), "utf16le")]),
  ]);
  const out = execFileSync("python3", [LINUX_ADLOG, "--json", "-n", "0", "--profile", dir], { encoding: "utf8" });
  assert.deepEqual(JSON.parse(out), newer);
  const text = execFileSync("python3", [LINUX_ADLOG, "-n", "1", "--profile", dir], { encoding: "utf8" });
  assert.match(text, /ad-start\s+videoId="vid\\u00b71"/);
  fs.rmSync(dir, { recursive: true });
});

test("windows manifest here-string is valid json", () => {
  const script = fs.readFileSync(WINDOWS, "utf8").replace(/\r\n/g, "\n");
  const match = script.match(/'manifest\.json'\) @'\n([\s\S]*?)\n'@/);
  assert.ok(match, "manifest here-string not found");
  JSON.parse(match[1]);
});

test("both launchers load the shared inject.js and swap in the exit token", () => {
  const linux = fs.readFileSync(LINUX, "utf8");
  const windows = fs.readFileSync(WINDOWS, "utf8");
  assert.match(linux, /shared\/inject\.js/);
  assert.match(linux, /s\/__YTKIOSK_EXIT_TOKEN__\/\$EXIT_TOKEN\/g/);
  assert.match(linux, /s\/__YTKIOSK_DROPPED_FRAME_PERCENT__\/\$DROPPED_FRAME_PERCENT\/g/);
  assert.match(linux, /s\/__YTKIOSK_MAX_QUALITY__\/\$MAX_QUALITY\/g/);
  assert.match(linux, /s\/__YTKIOSK_REBUFFER_LIMIT__\/\$REBUFFER_LIMIT\/g/);
  assert.match(linux, /s\/__YTKIOSK_SPONSORBLOCK_CATEGORIES__\/\$SPONSORBLOCK_CATEGORIES\/g/);
  assert.match(linux, /s\/__YTKIOSK_FALLBACK_DAYS__\/\$FALLBACK_DAYS\/g/);
  assert.match(windows, /shared\\inject\.js/);
  assert.match(windows, /Replace\('__YTKIOSK_EXIT_TOKEN__', \$ExitToken\)/);
  assert.match(windows, /Replace\('__YTKIOSK_DROPPED_FRAME_PERCENT__', \$droppedFrameSetting\)/);
  assert.match(windows, /Replace\('__YTKIOSK_MAX_QUALITY__', "\$MaxQuality"\)/);
  assert.match(windows, /Replace\('__YTKIOSK_REBUFFER_LIMIT__', "\$RebufferLimit"\)/);
  assert.match(windows, /Replace\('__YTKIOSK_SPONSORBLOCK_CATEGORIES__', \$SponsorBlockCategories\.ToLowerInvariant\(\)\)/);
  assert.match(windows, /Replace\('__YTKIOSK_FALLBACK_DAYS__', "\$FallbackDays"\)/);
  assert.match(fs.readFileSync(INJECT_PATH, "utf8"), /__YTKIOSK_EXIT_TOKEN__/);
  assert.match(heredoc(linux, "exit-bridge.js"), /"\$EXIT_TOKEN"/);
  assert.ok(linux.indexOf("EXIT_TOKEN=") < linux.indexOf('cat > "$EXT_DIR/exit-bridge.js"'), "token defined before the bridge is written");
});

test("both launchers ship the sponsorblock bridge with permission to reach the api", () => {
  const linux = fs.readFileSync(LINUX, "utf8");
  const windows = fs.readFileSync(WINDOWS, "utf8").replace(/\r\n/g, "\n");
  const manifests = [JSON.parse(heredoc(linux, "manifest.json")), JSON.parse(windows.match(/'manifest\.json'\) @'\n([\s\S]*?)\n'@/)[1])];
  for (const manifest of manifests) {
    assert.ok(manifest.host_permissions.includes("https://sponsor.ajay.app/*"));
    assert.ok(manifest.permissions.includes("cookies"), "the worker removes the visitor cookies");
    assert.ok(manifest.content_scripts.some((c) => c.js.includes("sponsorblock-bridge.js") && !c.world && c.all_frames));
    assert.ok(manifest.background.service_worker);
  }
  assert.match(heredoc(linux, "background.js"), /importScripts\("sponsorblock-background\.js", "client-hints\.js"\)/);
  // Brave keeps a command line extension's first worker, so both launchers name it after its contents
  for (const manifest of manifests) assert.equal(manifest.background.service_worker, "__YTKIOSK_WORKER__");
  assert.match(linux, /WORKER="background-\$\(cat "\$EXT_DIR\/background\.js" "\$EXT_DIR\/sponsorblock-background\.js" "\$EXT_DIR\/client-hints\.js" \| sha256sum/);
  assert.match(linux, /sed -i "s\/__YTKIOSK_WORKER__\/\$WORKER\/" "\$EXT_DIR\/manifest\.json"/);
  assert.match(windows, /\$worker = 'background-' \+ \$workerHash\.Substring\(0, 12\) \+ '\.js'/);
  assert.match(windows, /Replace\('__YTKIOSK_WORKER__', \$worker\)/);
  for (const file of ["sponsorblock-bridge.js", "sponsorblock-background.js"]) {
    execFileSync(process.execPath, ["--check", path.join(ROOT, "shared", file)]);
    assert.ok(linux.includes(file) && windows.includes(file), `${file} copied by both launchers`);
  }
});

test("no inject.js copy is pasted back into a launcher", () => {
  for (const file of [LINUX, WINDOWS]) {
    assert.doesNotMatch(fs.readFileSync(file, "utf8"), /function findMoviePlayer/);
  }
});

test("both launchers ship the client hints script and the rules that strip hint headers", () => {
  const linux = fs.readFileSync(LINUX, "utf8");
  const windows = fs.readFileSync(WINDOWS, "utf8").replace(/\r\n/g, "\n");
  const manifests = [JSON.parse(heredoc(linux, "manifest.json")), JSON.parse(windows.match(/'manifest\.json'\) @'\n([\s\S]*?)\n'@/)[1])];
  for (const manifest of manifests) {
    assert.ok(manifest.permissions.includes("declarativeNetRequest"));
    assert.ok(manifest.host_permissions.includes("<all_urls>"), "header rules need host access");
    assert.deepEqual(manifest.declarative_net_request.rule_resources, [{ id: "client-hints", enabled: true, path: "client-hints-rules.json" }]);
    const main = manifest.content_scripts.find((c) => c.world === "MAIN");
    assert.deepEqual(main.js, ["client-hints.js", "inject.js"], "hints are fixed before the page script runs");
  }
  for (const file of ["client-hints.js", "client-hints-rules.json"]) {
    assert.ok(linux.includes(file) && windows.includes(file), `${file} copied by both launchers`);
  }
  assert.match(windows, /'sponsorblock-background\.js'\)\) \+ "`n" \+ \[System\.IO\.File\]::ReadAllText\(\(Join-Path \$ExtDir 'client-hints\.js'\)\)/);
  const rules = JSON.parse(fs.readFileSync(path.join(ROOT, "shared", "client-hints-rules.json"), "utf8"));
  const removed = rules[0].action.requestHeaders.map((h) => h.operation === "remove" && h.header);
  for (const header of ["sec-ch-ua", "sec-ch-ua-mobile", "sec-ch-ua-platform", "sec-ch-ua-full-version-list", "sec-ch-ua-model"]) {
    assert.ok(removed.includes(header), `${header} removed`);
  }
  assert.ok(rules[0].condition.resourceTypes.includes("main_frame"), "the first page load is covered too");
});

// Runs the linux launcher's user agent block with the given setting and returns the agent and any warning
function linuxUserAgent(setting) {
  const script = fs.readFileSync(LINUX, "utf8");
  const block = script.match(/\nUA_PS4=[\s\S]*?\nesac\n/);
  assert.ok(block, "user agent block not found");
  const env = { ...process.env };
  if (setting === undefined) delete env.YTKIOSK_USER_AGENT;
  else env.YTKIOSK_USER_AGENT = setting;
  const out = spawnSync("bash", ["-c", `${block[0]}\nprintf '%s' "$USER_AGENT"`], { env, encoding: "utf8" });
  return { agent: out.stdout, warning: out.stderr };
}

function windowsPresets() {
  const windows = fs.readFileSync(WINDOWS, "utf8");
  return {
    ps4: windows.match(/\n\s+ps4 = '([^']+)'/)[1],
    cobalt27: windows.match(/\n\s+cobalt27 = '([^']+)'/)[1],
    ps4firefox: windows.match(/\n\s+ps4firefox = '([^']+)'/)[1],
    wiiu: windows.match(/\n\s+wiiu = '([^']+)'/)[1],
    tizen: windows.match(/\n\s+tizen = '([^']+)'/)[1],
  };
}

test("the user agent defaults to the same ps4 preset on both platforms", () => {
  const { agent, warning } = linuxUserAgent(undefined);
  assert.equal(agent, "Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; youtube-tv-kiosk/1.0");
  assert.equal(warning, "");
  assert.equal(windowsPresets().ps4, agent);
  assert.match(fs.readFileSync(WINDOWS, "utf8"), /\$UserAgent = 'ps4'/);
  assert.match(fs.readFileSync(LINUX, "utf8"), /--user-agent="\$USER_AGENT"/);
  assert.match(fs.readFileSync(WINDOWS, "utf8"), /"--user-agent=`"\$userAgentString`""/);
});

test("the linux launcher takes a preset or a full user agent and warns about bad ones", () => {
  assert.match(linuxUserAgent("cobalt27").agent, /^Mozilla\/5\.0 \(X11; Linux x86_64\) Cobalt\/27\./);
  const custom = "Mozilla/5.0 (PS4; Leanback Shell) Cobalt/20.lts.0-qa; compatible; custom/1.0";
  assert.deepEqual(linuxUserAgent(custom), { agent: custom, warning: "" });
  const bad = linuxUserAgent("xbox");
  assert.equal(bad.agent, linuxUserAgent(undefined).agent, "an unknown preset falls back to ps4");
  assert.match(bad.warning, /must be ps4, cobalt27, ps4firefox, wiiu, tizen or a full user agent/);
  assert.match(linuxUserAgent("Mozilla/5.0 (X11; Linux x86_64) Chrome/140").warning, /does not look like a TV/);
});

test("the cobalt 27 presets get matching client hints on both platforms", () => {
  const vm = require("vm");
  const source = fs.readFileSync(path.join(ROOT, "shared", "client-hints.js"), "utf8");
  for (const agent of [linuxUserAgent("cobalt27").agent, windowsPresets().cobalt27]) {
    class Navigator {}
    Object.defineProperty(Navigator.prototype, "userAgent", { get: () => agent });
    const sandbox = { Navigator, navigator: new Navigator(), Promise, Object };
    vm.runInNewContext(source, sandbox);
    const data = sandbox.navigator.userAgentData;
    assert.deepEqual(JSON.parse(JSON.stringify(data.brands)), [{ brand: "YouTubeTVKiosk", version: "27" }]);
    assert.equal(data.platform, "Starboard");
  }
  assert.match(windowsPresets().cobalt27, /^Mozilla\/5\.0 \(Windows NT 10\.0; Win64; x64\) Cobalt\/27\./);
});

test("the morphe tv presets match morphe's user agents on both platforms and warn about nothing", () => {
  const expected = {
    ps4firefox: "Mozilla/5.0 (PS4; Leanback Shell) Gecko/20100101 Firefox/65.0 LeanbackShell/01.00.01.75 Sony PS4/ (PS4, , no, CH)",
    wiiu: "Mozilla/5.0 (Nintendo WiiU) AppleWebKit/534.52 (KHTML, like Gecko) NX/2.1.0.8.23 NintendoBrowser/1.1.0.7579.EU",
    tizen: "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1",
  };
  for (const [preset, agent] of Object.entries(expected)) {
    assert.deepEqual(linuxUserAgent(preset), { agent, warning: "" });
    assert.equal(windowsPresets()[preset], agent);
    assert.match(fs.readFileSync(WINDOWS, "utf8"), new RegExp(`'${preset}'`), `${preset} accepted by the windows setting check`);
  }
});

test("the morphe tv presets get no client hints since those browsers send none", () => {
  const vm = require("vm");
  const source = fs.readFileSync(path.join(ROOT, "shared", "client-hints.js"), "utf8");
  for (const preset of ["ps4firefox", "wiiu", "tizen"]) {
    class Navigator {}
    Object.defineProperty(Navigator.prototype, "userAgentData", { get: () => ({ brands: [] }), configurable: true });
    Object.defineProperty(Navigator.prototype, "userAgent", { get: () => windowsPresets()[preset] });
    const sandbox = { Navigator, navigator: new Navigator(), Promise, Object };
    vm.runInNewContext(source, sandbox);
    assert.ok(!("userAgentData" in sandbox.navigator), preset);
  }
});

test("both controller profiles send the plain arrow keys on the d-pad", () => {
  // Up and down were saved as 0x11000013 and 0x11000015, which AntiMicroX sends as no key,
  // so the d-pad only moved left and right
  const read = (os) => fs.readFileSync(path.join(ROOT, os, "youtube-tv.gamecontroller.amgp"), "utf8").replace(/\r\n/g, "\n");
  assert.equal(read("linux"), read("windows"));
  const dpad = read("windows").match(/<dpad index="1">([\s\S]*?)<\/dpad>/)[1];
  const codes = Object.fromEntries([...dpad.matchAll(/<dpadbutton index="(\d+)">[\s\S]*?<code>(0x[0-9a-f]+)<\/code>/gi)]
    .map(([, dir, code]) => [dir, code.toLowerCase()]));
  // AntiMicroX d-pad directions 1 up, 2 right, 4 down, 8 left and the Qt key codes for the arrows
  assert.deepEqual(codes, { 1: "0x1000013", 2: "0x1000014", 4: "0x1000015", 8: "0x1000012" });
});

// A program that installs the kiosk, like HTPC Suite, can keep the kiosk's data in its own folder
test("the windows launcher and log reader keep every data path under -DataRoot", () => {
  for (const file of [WINDOWS, WINDOWS_ADLOG]) {
    const script = fs.readFileSync(file, "utf8");
    const params = script.slice(script.indexOf("param("), script.indexOf("\n)\n"));
    assert.match(params, /\[string\]\$DataRoot\b/, `${path.basename(file)} takes -DataRoot`);
    assert.match(script, /if \(-not \$DataRoot\) \{ \$DataRoot = Join-Path \$env:LOCALAPPDATA 'YouTubeTVKiosk' \}/);
    // The old folder is only ever the default, never written into a path directly
    assert.equal(script.match(/YouTubeTVKiosk'/g).length, 1, `${path.basename(file)} names the default folder once`);
  }
  const windows = fs.readFileSync(WINDOWS, "utf8");
  for (const name of ["ProfileDir", "ExtDir", "AntiMicroXPidFile"]) {
    assert.match(windows, new RegExp(`\\$${name} = Join-Path \\$DataRoot `));
  }
});

test("both launchers give the profile to controllers that connect after AntiMicroX starts", () => {
  const linux = fs.readFileSync(LINUX, "utf8");
  const windows = fs.readFileSync(WINDOWS, "utf8");
  // Linux restarts AntiMicroX when a joystick node appears and stops the watcher on exit
  assert.match(linux, /KNOWN_PADS=\$\(connected_pads\)\nstart_antimicrox/);
  assert.match(linux, /comm -13[\s\S]*?flatpak kill io\.github\.antimicrox\.antimicrox[\s\S]*?start_antimicrox/);
  assert.match(linux, /trap 'kill "\$PAD_WATCH_PID"/);
  // Windows notes the pads before starting AntiMicroX and sends the profile again for a new one
  assert.ok(windows.indexOf("$knownPads = @(Get-ConnectedPads)") < windows.indexOf("$antiMicroXProc = Start-Process"));
  assert.match(windows, /Where-Object \{ \$_ -notin \$knownPads \}/);
  assert.match(windows, /Start-Process -FilePath \$AntiMicroX -WindowStyle Hidden -ArgumentList @\('--profile', "`"\$AntiMicroXProfile`""\)/);
});

test("the linux launcher shows a stopping error as a notification and keeps it in its own error log", () => {
  const script = fs.readFileSync(LINUX, "utf8");
  const helpers = script.match(/\nERROR_LOG=[\s\S]*?\nfail\(\) \{[\s\S]*?\n\}\n/);
  assert.ok(helpers, "fail helper not found");
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "ytkiosk-fail-"));
  const bin = path.join(home, "bin");
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, "notify-send"), `#!/bin/sh\nprintf '%s\\n' "$@" > "${home}/notified"\n`, { mode: 0o755 });
  const run = spawnSync("bash", ["-c", `${helpers[0]}\nfail 'client-hints.js is missing "here".'`], {
    env: { ...process.env, HOME: home, XDG_STATE_HOME: "", PATH: `${bin}:${process.env.PATH}` },
    encoding: "utf8",
  });
  assert.equal(run.status, 1);
  assert.match(run.stderr, /Error: client-hints\.js is missing/);
  assert.match(fs.readFileSync(path.join(home, "notified"), "utf8"), /YouTube TV couldn't start\nclient-hints\.js is missing "here"\./);
  const error = JSON.parse(fs.readFileSync(path.join(home, ".local", "state", "youtube-tv-kiosk", "errors.jsonl"), "utf8"));
  assert.equal(error.title, "YouTube TV couldn't start");
  assert.equal(error.detail, 'client-hints.js is missing "here".');
  assert.ok(!script.includes("htpc-suite"), "the launcher knows nothing about HTPC Suite");
  fs.rmSync(home, { recursive: true, force: true });
});
