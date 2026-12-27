// web.mjs <frames dir> <url> <seconds into the video> [count]: screenshots a real video site in a
// throwaway headless Chrome (no profile, no sign-in), one per second. Real players draw what a clip
// download does not have: bullet comments, watermarks, and the page around a windowed video.
// Nothing is saved, and the message is fixed (no title or address), unless the page loads without an
// HTTP error and its player shows a picture of a video long enough for the requested time. A sign-in
// prompt drawn over a playing video is not detected, so look at the sheets before annotating; such a
// page is left alone, not worked around: pick another source.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [out, url, at, count = "12"] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), "submist-chrome-"));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
  "--headless=new", `--user-data-dir=${profile}`, "--remote-debugging-port=0", "--window-size=1920,1080",
  "--autoplay-policy=no-user-gesture-required", "--mute-audio", "--no-first-run", "--lang=zh-CN", "about:blank",
]);
const sleep = ms => new Promise(r => setTimeout(r, ms));
try {
  const port = await new Promise((resolve, reject) => {
    let log = "";
    chrome.stderr.on("data", d => { log += d; const m = log.match(/ws:\/\/127\.0\.0\.1:(\d+)\//); if (m) resolve(m[1]); });
    setTimeout(() => reject(new Error("Chrome did not start")), 20000);
  });
  const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === "page");
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const waiting = {};
  ws.onmessage = e => { const m = JSON.parse(e.data); waiting[m.id]?.(m); };
  await new Promise(r => (ws.onopen = r));
  const send = (method, params = {}) => new Promise(r => { waiting[++id] = r; ws.send(JSON.stringify({ id, method, params })); });
  const run = async expression => (await send("Runtime.evaluate", { expression, userGesture: true, awaitPromise: true, returnByValue: true })).result?.result?.value;

  await send("Emulation.setDeviceMetricsOverride", { width: 1920, height: 1080, deviceScaleFactor: 1, mobile: false });
  // Headless Chrome says so in its user agent and some sites then refuse to play.
  const agent = (await send("Browser.getVersion")).result.userAgent.replace("HeadlessChrome", "Chrome");
  await send("Network.setUserAgentOverride", { userAgent: agent });
  await send("Page.navigate", { url });
  await sleep(9000);
  const state = await run(`(async () => {
    const status = performance.getEntriesByType('navigation')[0]?.responseStatus;
    const v = document.querySelector('video') ?? document.querySelector('bwp-video');
    if (!(status >= 200 && status < 400) || !v) return null;
    const drawn = () => v.readyState >= 2 && v.videoWidth > 0;
    // Not awaited: on a player without a source the promise never settles.
    v.muted = true; v.play().catch(() => {});
    // Also asked before seeking: headless YouTube then buffers for good, still showing the old frame.
    const before = drawn();
    v.currentTime = ${Number(at)};
    await new Promise(r => setTimeout(r, 4000));
    const box = v.getBoundingClientRect();
    if (!((before || drawn()) && box.width > 0 && box.height > 0)) return null;
    // Bilibili answers 200 for a missing video and plays a short apology clip, error.mp4, instead.
    if (!(v.duration > ${Number(at) + Number(count)}) || new URL(v.currentSrc, location.href).pathname.endsWith('/error.mp4')) return null;
    return JSON.stringify({ t: v.currentTime, paused: v.paused, width: v.videoWidth, height: v.videoHeight, box });
  })()`);
  if (state) {
    console.log(state);
    mkdirSync(out, { recursive: true });
    for (let i = 1; i <= Number(count); i++) {
      const shot = await send("Page.captureScreenshot", { format: "png" });
      writeFileSync(join(out, String(i).padStart(2, "0") + ".png"), Buffer.from(shot.result.data, "base64"));
      await sleep(850);
    }
  } else {
    console.error("web.mjs: no playable video on the page, nothing saved");
    process.exitCode = 1;
  }
  ws.close();
} finally {
  chrome.kill();
  await sleep(1500);
  rmSync(profile, { recursive: true, force: true });
}
