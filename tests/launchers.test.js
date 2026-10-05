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

function has(cmd) {
  return spawnSync("sh", ["-c", `command -v ${cmd}`]).status === 0;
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

test("windows launcher parses in powershell", { skip: !has("pwsh") && "pwsh not installed" }, () => {
  const check =
    "$e = $null; [System.Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$null, [ref]$e) | Out-Null; if ($e) { $e; exit 1 }";
  execFileSync("pwsh", ["-NoProfile", "-Command", check, WINDOWS]);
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
  assert.match(windows, /shared\\inject\.js/);
  assert.match(windows, /Replace\('__YTKIOSK_EXIT_TOKEN__', \$ExitToken\)/);
  assert.match(windows, /Replace\('__YTKIOSK_DROPPED_FRAME_PERCENT__', \$droppedFrameSetting\)/);
  assert.match(windows, /Replace\('__YTKIOSK_MAX_QUALITY__', "\$MaxQuality"\)/);
  assert.match(windows, /Replace\('__YTKIOSK_REBUFFER_LIMIT__', "\$RebufferLimit"\)/);
  assert.match(fs.readFileSync(INJECT_PATH, "utf8"), /__YTKIOSK_EXIT_TOKEN__/);
  assert.match(heredoc(linux, "exit-bridge.js"), /"\$EXIT_TOKEN"/);
  assert.ok(linux.indexOf("EXIT_TOKEN=") < linux.indexOf('cat > "$EXT_DIR/exit-bridge.js"'), "token defined before the bridge is written");
});

test("no inject.js copy is pasted back into a launcher", () => {
  for (const file of [LINUX, WINDOWS]) {
    assert.doesNotMatch(fs.readFileSync(file, "utf8"), /function findMoviePlayer/);
  }
});
