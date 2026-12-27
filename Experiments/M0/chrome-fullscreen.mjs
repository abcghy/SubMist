// Makes the <video> on the test page enter real HTML5 full screen (needs Chrome started with --remote-debugging-port).
const port = process.argv[2] ?? "9333";
const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === "page");
const ws = new WebSocket(page.webSocketDebuggerUrl); let id = 0; const wait = {};
ws.onmessage = e => { const m = JSON.parse(e.data); wait[m.id]?.(m); };
await new Promise(r => (ws.onopen = r));
const run = expression => new Promise(r => { wait[++id] = r; ws.send(JSON.stringify({ id, method: "Runtime.evaluate", params: { expression, userGesture: true, awaitPromise: true, returnByValue: true } })); });
await run("document.getElementById('v').requestFullscreen()");
await new Promise(r => setTimeout(r, 2500));
const s = await run("JSON.stringify({fullscreen: document.fullscreenElement?.id, playing: !v.paused, t: v.currentTime})");
console.log("page says:", s.result.result.value); ws.close();
