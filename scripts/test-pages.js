#!/usr/bin/env node
/* Page checks in headless Chromium with fake snapshots (no app, no window on screen):
     node scripts/test-pages.js
   Needs Playwright (local or global npm install) and its Chromium. Prints PASS / FAIL per check; exit 1 on any FAIL. */
"use strict";
const path = require("path");

function loadPlaywright() {
  try { return require("playwright"); } catch (e) { /* fall back to a global install */ }
  const root = require("child_process").execSync("npm root -g").toString().trim();
  return require(path.join(root, "playwright"));
}

const RES = path.resolve(__dirname, "..", "Resources");
const url = (page) => "file://" + path.join(RES, page) + "?still";
let failures = 0;
function check(name, ok, detail) {
  if (!ok) failures++;
  console.log((ok ? "PASS" : "FAIL") + "  " + name + (ok ? "" : "  (" + detail + ")"));
}

// A snapshot like the sampler sends: `real` points, then `gap` empty slots for a stretch away (the last of them
// is the waking sample's own point), with no disk / network rates on the waking sample.
function gapSnapshot(base, real, gap) {
  const s = JSON.parse(JSON.stringify(base));
  const keys = Object.keys(s.live).filter((k) => k !== "stepSec");
  keys.forEach((k) => {
    const pts = [];
    for (let i = 0; i < real; i++) pts.push(k === "diskReadBps" ? 77.7e6 : k === "netInBps" ? 6.6e6 : k === "memUsedPct" ? 55 : base.live[k][base.live[k].length - 1]);
    for (let i = 0; i < gap; i++) pts.push(null);
    s.live[k] = pts.slice(-150);
  });
  s.disk.readBps = null; s.disk.writeBps = null;
  s.network.inBps = null; s.network.outBps = null;
  s.energy.impact = null; s.energy.watts = null;
  return s;
}

(async () => {
  const { chromium } = loadPlaywright();
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 880 } });
    const errors = [];
    page.on("pageerror", (e) => errors.push(String(e)));

    /* ---------- app.js: Vitals.now ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const nowCases = await page.evaluate(() => {
      const V = window.Vitals;
      return { cur: V.now(3, [1, 2]), last: V.now(null, [1, 2]), pastGap: V.now(null, [5, null]), empty: V.now(null, []), none: V.now(null, null) };
    });
    check("now: the current value wins", nowCases.cur === 3, JSON.stringify(nowCases));
    check("now: falls back to the newest point", nowCases.last === 2, JSON.stringify(nowCases));
    check("now: never reaches back past a gap", nowCases.pastGap === null, JSON.stringify(nowCases));
    check("now: empty or missing series give null", nowCases.empty === null && nowCases.none === null, JSON.stringify(nowCases));

    /* ---------- window: right after a 60 s stretch away (30 empty slots) ---------- */
    const base = await page.evaluate(() => window.VitalsSample.snapshot);
    const s60 = gapSnapshot(base, 100, 30);
    await page.evaluate((s) => window.Vitals.update(s), s60);
    const ro = await page.evaluate(() => ({
      disk: document.querySelector("#ch-disk .ro .two").textContent,
      net: document.querySelector("#ch-net .ro .two").textContent,
      energy: document.querySelector("#ch-energy .ro .big").textContent,
    }));
    check("window: disk speed after a gap isn't the one from before it", !/77\.7/.test(ro.disk) && /–/.test(ro.disk), ro.disk);
    check("window: network speed after a gap isn't the one from before it", !/6\.6/.test(ro.net) && /–/.test(ro.net), ro.net);
    check("window: energy after a gap isn't the one from before it", /–/.test(ro.energy), ro.energy);

    // hover the last point before the stretch: 30 slots of 2 s back from "now" = one minute ago
    async function hoverSlot(slot) {
      return page.evaluate((slot) => {
        const plot = document.querySelector("#ch-mem .plot"), r = plot.getBoundingClientRect();
        const x = r.left + slot / (window.Vitals.CAP - 1) * plot.clientWidth;
        document.getElementById("scope").dispatchEvent(new MouseEvent("mousemove", { clientX: x, clientY: r.top + 5, bubbles: true }));
        const tag = document.querySelector("#ch-mem .htag");
        return { time: document.getElementById("htime").textContent, tag: tag.style.display === "none" ? null : tag.textContent };
      }, slot);
    }
    const lastReal = await hoverSlot(149 - 30);
    check("hover: the last point before a 60 s gap says −1:00", lastReal.time === "−1:00", JSON.stringify(lastReal));
    check("hover: and shows that point's value", lastReal.tag === "55%", JSON.stringify(lastReal));
    const inGap = await hoverSlot(149 - 10);
    check("hover: inside the gap there's no value", inGap.tag === "–" && inGap.time === "−0:20", JSON.stringify(inGap));
    const nowSlot = await hoverSlot(149);
    check("hover: the right edge is now", nowSlot.time === "now", JSON.stringify(nowSlot));
    await page.evaluate(() => document.getElementById("scope").dispatchEvent(new MouseEvent("mouseleave")));

    // the line ends where the real points end, not at the right edge
    const geo = await page.evaluate(() => {
      const plot = document.querySelector("#ch-mem .plot"), dot = plot.querySelector("circle.nd-a");
      return { cx: +dot.getAttribute("cx"), w: plot.clientWidth };
    });
    const want = (149 - 30) / 149 * geo.w;
    check("chart: the trace ends a minute back, not at now", Math.abs(geo.cx - want) < 1.5, JSON.stringify(geo) + " want cx " + want.toFixed(1));

    /* ---------- window: after a night asleep (a full chart of empty slots) ---------- */
    const night = gapSnapshot(base, 100, 150);
    await page.evaluate((s) => window.Vitals.update(s), night);
    const empty = await page.evaluate(() => {
      const plot = document.querySelector("#ch-mem .plot");
      return { line: plot.querySelector("path.ln").getAttribute("d"), dot: plot.querySelector("circle.nd-a").style.display,
        disk: document.querySelector("#ch-disk .ro .two").textContent };
    });
    check("chart: after a long sleep nothing from before it is drawn", empty.line === "" && empty.dot === "none", JSON.stringify(empty));
    check("window: and the speeds read –", !/77\.7/.test(empty.disk), empty.disk);

    // the next tick brings numbers back
    const next = JSON.parse(JSON.stringify(night));
    Object.keys(next.live).filter((k) => k !== "stepSec").forEach((k) => { next.live[k].shift(); next.live[k].push(k === "diskReadBps" ? 1.5e6 : 50); });
    next.disk.readBps = 1.5e6; next.disk.writeBps = 2e6;
    await page.evaluate((s) => window.Vitals.update(s), next);
    const back = await page.evaluate(() => document.querySelector("#ch-disk .ro .two").textContent);
    check("window: speeds come back on the next tick", /1\.5/.test(back), back);

    /* ---------- popover: same gap ---------- */
    await page.goto(url("popover.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    await page.evaluate((s) => window.Vitals.update(s), s60);
    const pop = await page.evaluate(() => ({ disk: document.getElementById("r-disk").textContent, net: document.getElementById("r-net").textContent }));
    check("popover: speeds after a gap aren't the ones from before it", !/77\.7/.test(pop.disk) && !/6\.6/.test(pop.net), JSON.stringify(pop));

    /* ---------- amber / red come from the app's verdict (s.strain, memStrain), never worked out on the page ---------- */
    // Held: pressure fell to 67 (under the 70 line) but the menu bar icon is still amber, so the pages are too.
    function strained(base, pressure, word, code) {
      const s = JSON.parse(JSON.stringify(base));
      s.memory.pressurePct = pressure; s.memory.level = "normal"; s.memory.swapUsedBytes = 1e9;
      s.strain.memory = word; s.strain.swap = "ok";
      s.live.pressurePct = s.live.pressurePct.map(() => pressure);
      s.live.swapUsedBytes = s.live.swapUsedBytes.map(() => 1e9);
      s.live.memStrain = s.live.memStrain.map(() => code);
      return s;
    }
    const memLook = () => page.evaluate(() => {
      const win = document.querySelector("#ch-mem .ro .big"), pop = document.querySelector("#r-mem b");
      // the Memory row's chart, found by the row's name: it is not the first row on either page's drop-down order
      const plot = document.querySelector("#ch-mem .plot") || document.getElementById("r-mem").parentElement.querySelector(".plot");
      const swapDd = Array.from(document.querySelectorAll("#ch-mem .kv dt")).filter((d) => d.textContent === "Swap").map((d) => d.nextElementSibling.className)[0];
      const swapSpan = Array.from(document.querySelectorAll("#r-mem span")).filter((d) => /^Swap/.test(d.textContent)).map((d) => d.className)[0];
      return { big: (win || pop).className.trim(), dot: plot.querySelector("circle.nd-a").getAttribute("class"),
        stops: Array.from(plot.querySelectorAll("stop")).map((x) => x.getAttribute("class")), swap: (swapDd == null ? swapSpan : swapDd) || "" };
    });
    for (const p of ["window.html", "popover.html"]) {
      const name = p.replace(".html", "");
      await page.goto(url(p));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      await page.evaluate((s) => window.Vitals.update(s), strained(base, 67, "warn", 1));
      const held = await memLook();
      check(name + ": memory stays amber while the icon holds it (pressure 67)", /\bw\b/.test(held.big) && /warn/.test(held.dot) && held.stops.every((c) => c === "st-warn"), JSON.stringify(held));
      await page.evaluate((s) => window.Vitals.update(s), strained(base, 72, "ok", 0));
      const calm = await memLook();
      check(name + ": no color of its own when the app says ok (pressure 72)", calm.big === (name === "window" ? "big" : "") && !/warn|crit/.test(calm.dot) && calm.stops.every((c) => c === "st-ok"), JSON.stringify(calm));
      const sw = strained(base, 40, "warn", 1); sw.strain.swap = "warn";
      await page.evaluate((s) => window.Vitals.update(s), sw);
      const swapWarn = await memLook();
      const swCrit = strained(base, 90, "crit", 2); swCrit.strain.swap = "crit";
      await page.evaluate((s) => window.Vitals.update(s), swCrit);
      const swapCrit = await memLook();
      check(name + ": the swap number takes the app's color", /\bw\b/.test(swapWarn.swap) && /\bc\b/.test(swapCrit.swap) && calm.swap.trim() === "" && /\bc\b/.test(swapCrit.big), JSON.stringify([calm.swap, swapWarn.swap, swapCrit.swap]));
    }
    // The 12-hour chart is colored by the stored levels: pressure hovering at 70 with one held stretch is one amber
    // run, not stripes.
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const hover12 = strained(base, 69, "warn", 1);
    hover12.long.pressurePct = hover12.long.pressurePct.map((v, i) => (v == null ? null : i % 2 ? 71 : 69));
    hover12.long.swapUsedBytes = hover12.long.swapUsedBytes.map((v) => (v == null ? null : 1e9));
    hover12.long.memStrain = hover12.long.memStrain.map((v, i) => (v == null ? null : i >= 600 ? 1 : 0));
    await page.evaluate((s) => { window.Vitals.update(s); window.Vitals.setRange("12h"); }, hover12);
    const long12 = await page.evaluate(() => {
      const plot = document.querySelector("#ch-mem .plot"), r = plot.getBoundingClientRect();
      const stops = Array.from(plot.querySelectorAll("stop")).map((x) => x.getAttribute("class"));
      const tagAt = (slot) => {
        document.getElementById("scope").dispatchEvent(new MouseEvent("mousemove", { clientX: r.left + slot / 719 * plot.clientWidth, clientY: r.top + 5, bubbles: true }));
        return plot.querySelector(".htag").className;
      };
      const out = { runs: stops.filter((c, i) => i === 0 || c !== stops[i - 1]), early: tagAt(100), late: tagAt(700) };
      document.getElementById("scope").dispatchEvent(new MouseEvent("mouseleave"));
      window.Vitals.setRange("5m");
      return out;
    });
    check("window: the 12-hour chart is colored by the stored levels (one amber run, no stripes)", long12.runs.join(",") === "st-ok,st-warn", JSON.stringify(long12.runs));
    check("window: hovering a stored point shows its stored level", !/\bw\b/.test(long12.early) && /\bw\b/.test(long12.late), JSON.stringify([long12.early, long12.late]));

    /* ---------- the 12-hour chart: hours nobody sampled (asleep, or Vitals not running) are a gap, not a line ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const gap12 = await page.evaluate(() => {
      window.Vitals.setRange("12h");
      const long = window.Vitals.last.long.memUsedPct, d = document.querySelector("#ch-mem .plot path.ln").getAttribute("d");
      window.Vitals.setRange("5m");
      return { empty: long.filter((v) => v == null).length, lines: (d.match(/M/g) || []).length };
    });
    check("window: a stretch with no points in the 12-hour chart is a gap (two lines, not one)", gap12.empty > 100 && gap12.lines === 2, JSON.stringify(gap12));

    /* ---------- Quit is only offered for the current user's processes ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const owners = JSON.parse(JSON.stringify(base));
    const rowOf = (id, pid, name, user, mem) => ({ id, pid, name, kind: "process", user, memBytes: mem, cpuPct: 1, cpuTimeSec: 10, threads: 3, energy: 1,
      diskReadBps: 0, diskWriteBps: 0, netInBps: 0, netOutBps: 0, started: "123", children: [] });
    owners.host.user = "vinnie";
    owners.processes = [rowOf("pid:7001", 7001, "mine", "vinnie", 9e9), rowOf("pid:7002", 7002, "roots", "root", 8e9),
      rowOf("pid:7003", 7003, "windowservers", "_windowserver", 7e9), rowOf("pid:7004", 7004, "someone-elses", "bob", 6e9),
      rowOf("pid:7005", 7005, "nobodys", null, 5e9), rowOf("pid:1", 1, "launchd", "vinnie", 4e9)];
    await page.evaluate((s) => window.Vitals.update(s), owners);
    const quit = {};
    for (const id of ["pid:7001", "pid:7002", "pid:7003", "pid:7004", "pid:7005", "pid:1"]) {
      await page.click('tr[data-id="' + id + '"]');
      quit[id] = await page.evaluate(() => { const b = document.getElementById("quitBtn"); return { off: b.disabled, text: b.textContent, user: document.querySelector("tr.sel td:last-child").textContent }; });
    }
    check("quit: offered for the current user's own process", quit["pid:7001"].off === false && /Quit mine/.test(quit["pid:7001"].text), JSON.stringify(quit["pid:7001"]));
    check("quit: never for root's, _windowserver's, another user's, an unknown user's, or pid 1",
      ["pid:7002", "pid:7003", "pid:7004", "pid:7005", "pid:1"].every((id) => quit[id].off === true && quit[id].text === "Quit"), JSON.stringify(quit));
    check("window: the User column names system users", quit["pid:7002"].user === "root" && quit["pid:7003"].user === "_windowserver" && quit["pid:7005"].user === "–", JSON.stringify(quit));
    // without the current user's name in the feed, nothing can be quit
    delete owners.host.user;
    await page.evaluate((s) => window.Vitals.update(s), owners);
    await page.click('tr[data-id="pid:7002"]');
    await page.click('tr[data-id="pid:7001"]');
    const noName = await page.evaluate(() => document.getElementById("quitBtn").disabled);
    check("quit: nothing is offered when the feed doesn't say who the user is", noName === true, String(noName));

    /* ---------- a Claude Code session whose model isn't known: still counted, a neutral gray dot ---------- */
    const unknown = JSON.parse(JSON.stringify(base));
    const code = unknown.processes.find((p) => p.id === "group:claude-code");
    code.children[0].model = null;
    const readDots = () => page.evaluate(() => {
      const probe = document.createElement("i");
      probe.style.background = "var(--ink-4)";
      document.body.appendChild(probe);
      const gray = getComputedStyle(probe).backgroundColor;
      probe.remove();
      const dots = Array.from(document.querySelectorAll(".dots .mdot"));
      return { n: dots.length, gray: dots.filter((d) => getComputedStyle(d).backgroundColor === gray).length,
        plain: dots.filter((d) => d.className.trim() === "mdot m-").length };
    });
    for (const p of ["window.html", "popover.html"]) {
      await page.goto(url(p));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      await page.evaluate((s) => window.Vitals.update(s), unknown);
      const d = await readDots();
      const name = p.replace(".html", "");
      check(name + ": a session with no known model is still counted", d.n === code.children.length, JSON.stringify({ n: d.n }));
      check(name + ": ...and its dot is neutral gray, the others keep their color", d.gray === 1 && d.plain === 1, JSON.stringify({ n: d.n, gray: d.gray, plain: d.plain }));
    }

    /* ---------- window: no stat is cut off or runs into its neighbour, however big the numbers ---------- */
    // The widest thing each formatter can print: `big` is past every switch (loads over 100, swap over 100 GB,
    // totals in TB), `wide` is just under them (99.9 loads, 99.99 GB swap, 999.9 GB / 99.9 GB totals).
    const G = 1073741824;
    // The widest the Dock row can print (a long monitor name; a rate over 99 Hz of one over 99; a link of 2.5 Gb/s; a dock
    // charging at 240 W; a hub of 127 devices): `big` is the longest of each, `wide` the plainest that is still wide.
    const dockOf = (o) => Object.assign({ vendor: "Anker", linkGbps: 10, display: { name: "KG271U N3", width: 2560, height: 1440, hz: 144, maxHz: 144, onDock: true },
      ethernet: { linkUp: false, mbps: null, fullDuplex: null, maker: "Realtek" }, power: { source: "own", watts: null }, usb: { devices: 0 } }, o);
    const WIDEST_DOCK = {
      big: dockOf({ vendor: "Plugable Technologies", linkGbps: 40, display: { name: "Dell UltraSharp U4025QW Curved Thunderbolt Hub Monitor", width: 5120, height: 2160, hz: 120, maxHz: 240, onDock: true },
        ethernet: { linkUp: true, mbps: 2500, fullDuplex: false, maker: "Realtek" }, power: { source: "dock", watts: 240 }, usb: { devices: 127 } }),
      wide: dockOf({ display: { name: "KG271U N3", width: 3840, height: 2160, hz: 60, maxHz: 144, onDock: true }, ethernet: { linkUp: true, mbps: 100, fullDuplex: true, maker: "Realtek" },
        power: { source: "dock", watts: 100 }, usb: { devices: 12 } }),
    };
    function heavy(base, form, power) {
      const s = JSON.parse(JSON.stringify(base)), big = form === "big";
      s.dock = JSON.parse(JSON.stringify(WIDEST_DOCK[form]));
      const total = big ? 1919.2e9 : 999.94e9, rate = 999.94e6;
      Object.assign(s.memory, { totalBytes: 128 * G, usedBytes: 127.53 * G, appBytes: 110.84 * G, wiredBytes: 112.71 * G, compressedBytes: 113.07 * G,
        cachedBytes: 112.34 * G, pressurePct: 100, swapUsedBytes: (big ? 116.47 : 99.99) * G, swapTotalBytes: (big ? 117 : 99.99) * G, swapOutBytesSinceBoot: (big ? 12300 : 999) * G });
      Object.assign(s.cpu, { totalPct: 100, userPct: 100, systemPct: 100, idlePct: 100, load: big ? [117.9, 121.1, 125.3] : [99.9, 99.9, 99.9] });
      s.totals = { processes: 13712, threads: 113758 };
      s.gpu = { pct: 100, rendererPct: 100, tilerPct: 100, memBytes: 127.92 * G };
      Object.assign(s.disk, { totalBytes: big ? 7919.2e9 : 999.94e9, usedBytes: big ? 6000.1e9 : 999.94e9, freeBytes: total, readBps: rate, writeBps: rate,
        readTodayBytes: big ? total : 99.94e9, writtenTodayBytes: big ? total : 999.4e9 });
      Object.assign(s.network, { inBps: rate, outBps: rate, packetsInPs: 999999, packetsOutPs: 999999, inTodayBytes: big ? total : 99.94e9, outTodayBytes: big ? total : 999.4e9 });
      Object.assign(s.energy, { watts: 138.4, batteryW: 140, batteryPct: 100, pluggedIn: true, adapterWatts: 140, cycles: 1247, healthPct: 100, thermal: "critical", fanRPM: 13517, minutesLeft: null });
      ["diskReadBps", "diskWriteBps", "netInBps", "netOutBps"].forEach((k) => { s.live[k] = s.live[k].map(() => rate); });
      s.live.powerW = s.live.powerW.map(() => 138.4);
      if (power === "battery") Object.assign(s.energy, { pluggedIn: false, batteryW: null, adapterWatts: null, minutesLeft: 1439 });
      if (power === "desktop") {   // no battery: no watts, the unitless energy score
        Object.assign(s.energy, { batteryPct: null, batteryW: null, adapterWatts: null, cycles: null, healthPct: null, watts: null, impact: 1234.5 });
        s.live.powerW = s.live.powerW.map(() => null); s.live.energyImpact = s.live.energyImpact.map(() => 1234.5);
      }
      return s;
    }
    // Every problem in the six rows of stats, as text. Measured on the text itself, not on the boxes around it.
    const statProblems = () => page.evaluate(() => {
      const box = (el) => {
        const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT), r = document.createRange();
        let L = Infinity, R = -Infinity, n;
        while ((n = w.nextNode())) { r.selectNodeContents(n); for (const q of r.getClientRects()) { if (q.width) { L = Math.min(L, q.left); R = Math.max(R, q.right); } } }
        return { left: L, right: R, width: R - L };
      };
      const out = [];
      document.querySelectorAll("#scope .ch").forEach((ch) => {
        const id = ch.id.replace("ch-", ""), ro = ch.querySelector(".ro"), cols = Array.from(ro.children);
        // a label and its value: all of the value shows, and they keep their 8 px
        ro.querySelectorAll(".kv dt").forEach((dt) => {
          const dd = dt.nextElementSibling, a = box(dt), b = box(dd), cell = dd.getBoundingClientRect();
          if (dd.scrollWidth > dd.clientWidth || b.width > cell.width + 0.5) out.push(id + " " + dt.textContent + ": '" + dd.textContent + "' is cut off (needs " + b.width.toFixed(1) + ", has " + cell.width.toFixed(1) + ")");
          else if (b.left - a.right < 7.5) out.push(id + " " + dt.textContent + ": label and value are " + (b.left - a.right).toFixed(1) + " px apart");
        });
        // the big number and its caption end 16 px or more before the first list; a list ends inside its own column
        cols.forEach((c, i) => {
          const me = box(c), next = cols[i + 1];
          if (!(me.width > 0)) return;
          const gap = (next ? box(next).left : ro.getBoundingClientRect().right) - me.right, need = !next ? 0 : i === 0 ? 16 : 13.5;
          if (gap < need) out.push(id + " column " + (i + 1) + ": ends " + gap.toFixed(1) + " px before the next (needs " + need + "): '" + c.textContent.slice(0, 40) + "'");
        });
        // the row's name and the line under it: whole, and clear of the chart's scale labels
        ch.querySelectorAll(".nm b, .nm span").forEach((t) => {
          if (t.scrollWidth > t.clientWidth) out.push(id + " name: '" + t.textContent + "' is cut off");
          const a = t.getBoundingClientRect(), ta = box(t);
          ch.querySelectorAll(".plot .sc").forEach((sc) => {
            const b = sc.getBoundingClientRect();
            if (b.width && ta.width > 0 && ta.left < b.right + 4 && b.left < ta.right + 4 && a.top < b.bottom && b.top < a.bottom) out.push(id + " name: '" + t.textContent + "' meets the scale label '" + sc.textContent + "'");
          });
        });
      });
      return out;
    });
    // Every problem in the Dock row's four stats: all of each value shows (the long monitor name may give way, with "…", but only in
    // its own small line), nothing runs past its column, the cells keep clear of each other, the name and its line are whole.
    const dockProblems = (longName) => page.evaluate((longName) => {
      const out = [], row = document.getElementById("dock"), r = document.createRange();
      if (row.hidden) return ["the Dock row is hidden"];
      const cells = Array.from(row.querySelectorAll(".st"));
      if (cells.length !== 4) out.push("expected four stats, found " + cells.length);
      cells.forEach((c, i) => {
        const cb = c.getBoundingClientRect(), key = c.querySelector(".k").textContent, v = c.querySelector(".v"), sub = c.querySelector(".s");
        v.querySelectorAll("b").forEach((b) => { if (b.scrollWidth > b.clientWidth) out.push(key + " '" + b.textContent + "' is cut off"); });
        r.selectNodeContents(v);
        const q = r.getBoundingClientRect();
        if (v.scrollWidth > v.clientWidth || q.right > cb.right + 0.5) out.push(key + " value '" + v.textContent + "' runs past its column");
        if (!(longName && key === "Display") && sub.scrollWidth > sub.clientWidth) out.push(key + " line '" + sub.textContent + "' is cut off");
        const next = cells[i + 1];
        if (next) { r.selectNodeContents(v); const mine = r.getBoundingClientRect().right; if (next.getBoundingClientRect().left - mine < 12) out.push(key + " is " + (next.getBoundingClientRect().left - mine).toFixed(1) + " px from the next stat"); }
        if (cb.bottom > row.getBoundingClientRect().bottom + 0.5) out.push(key + " reaches below its row");
      });
      row.querySelectorAll(".nm b, .nm span").forEach((t) => { if (t.scrollWidth > t.clientWidth) out.push("name '" + t.textContent + "' is cut off"); });
      return out;
    }, longName);
    const loadCell = () => page.evaluate(() => Array.from(document.querySelectorAll("#ch-cpu .kv dt")).filter((d) => d.textContent === "Load").map((d) => d.nextElementSibling.textContent.replace(/\s+/g, " ").trim())[0]);
    const captionGap = () => page.evaluate(() => {
      const r = document.createRange(), cap = document.querySelector("#ch-energy .ro .bl"), dt = document.querySelector("#ch-energy .kv dt");
      r.selectNodeContents(cap);
      return { caption: cap.textContent, next: dt.textContent, gap: Math.round((dt.getBoundingClientRect().left - r.getBoundingClientRect().right) * 10) / 10 };
    });
    // the minimum window width (AppDelegate: 1100), just past the page's narrow layout (1180), and a wide window
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      for (const width of [1100, 1181, 1680]) {
        await page.setViewportSize({ width, height: 880 });
        await page.goto(url("window.html"));
        await page.waitForFunction(() => window.Vitals && window.Vitals.last);
        const at = "window " + width + " " + scheme + ": ";
        const plain = await statProblems();
        check(at + "no stat is cut off or crowded (sample feed)", plain.length === 0, plain.join("; "));
        const bad = [], gaps = [];
        for (const form of ["big", "wide"]) for (const power of ["plugged", "battery", "desktop"]) {
          await page.evaluate((s) => window.Vitals.update(s), heavy(base, form, power));
          (await statProblems()).forEach((t) => bad.push(form + " " + power + ": " + t));
          (await dockProblems(form === "big")).forEach((t) => bad.push(form + " " + power + " dock: " + t));
          gaps.push(await captionGap());
        }
        check(at + "no stat is cut off or crowded (huge numbers; plugged in, on battery, no battery)", bad.length === 0, bad.join("; "));
        const captions = Array.from(new Set(gaps.map((g) => g.caption))).sort().join(" / ");
        check(at + "the Energy caption ends 16 px or more before the next column, whichever caption shows",
          gaps.every((g) => g.gap >= 16) && captions === "Energy score / Power draw, whole Mac", JSON.stringify(gaps));
        // the Load cell from Vinnie's screenshot (2026-11-10: "17.9  21.1  …"), and loads over 100
        const seen = {};
        for (const load of [[17.9, 21.1, 25.3], [99.94, 99.9, 99.9], [117.9, 21.1, 25.3], [117.9, 121.1, 125.3]]) {
          const s = JSON.parse(JSON.stringify(base)); s.cpu.load = load;
          await page.evaluate((s) => window.Vitals.update(s), s);
          seen[load.join(" ")] = { text: await loadCell(), bad: (await statProblems()).filter((t) => /Load|cpu column/.test(t)) };
        }
        check(at + "Load shows all three numbers, one decimal under 100 and none from 100",
          seen["17.9 21.1 25.3"].text === "17.9 21.1 25.3" && seen["99.94 99.9 99.9"].text === "99.9 99.9 99.9" && seen["117.9 21.1 25.3"].text === "118 21.1 25.3" &&
          seen["117.9 121.1 125.3"].text === "118 121 125" && Object.keys(seen).every((k) => seen[k].bad.length === 0), JSON.stringify(seen));
        // the process table: the widest numbers, a system user's name, and a long row of model dots
        const t = JSON.parse(JSON.stringify(base));
        const code = t.processes.find((p) => p.id === "group:claude-code");
        while (code.children.length < 14) code.children.push(Object.assign({}, code.children[0], { id: "pid:more" + code.children.length }));
        t.processes = [code,
          Object.assign(rowOf("pid:8001", 8001, "wide", "_windowserver", 127.53 * G), { cpuPct: 999.94, cpuTimeSec: 359999, threads: 13758, energy: 999.94,
            diskReadBps: 99.94e6, diskWriteBps: 999.4e6, netInBps: 99.94e6, netOutBps: 999.4e6 }),
          Object.assign(rowOf("pid:8002", 8002, "big", "_coreaudiod", 999 * 1048576), { cpuPct: 1234.5, cpuTimeSec: 86399, threads: 9999, energy: 1234.5,
            diskReadBps: 999e3, diskWriteBps: 1.26e9, netInBps: 999.96e6, netOutBps: 999e3 })];
        await page.evaluate((s) => window.Vitals.update(s), t);
        const table = await page.evaluate(() => {
          const out = [], r = document.createRange();
          document.querySelectorAll("#pb tr[data-id] td:not(:first-child)").forEach((td) => {
            const cs = getComputedStyle(td), has = td.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
            r.selectNodeContents(td);
            const needs = r.getBoundingClientRect().width;
            if (td.scrollWidth > td.clientWidth || has - needs < 2) out.push("'" + td.textContent + "' needs " + needs.toFixed(1) + ", has " + has.toFixed(1));
          });
          const cell = document.querySelector('#pb tr[data-id="group:claude-code"] td'), edge = cell.getBoundingClientRect().right - parseFloat(getComputedStyle(cell).paddingRight);
          const dots = Array.from(cell.querySelectorAll(".dots .mdot"));
          return { cut: out, dots: dots.length, inside: dots.filter((d) => d.getBoundingClientRect().right <= edge + 0.5).length,
            texts: Array.from(document.querySelectorAll('#pb tr[data-id="pid:8001"] td:not(:first-child), #pb tr[data-id="pid:8002"] td:not(:first-child)')).map((td) => td.textContent) };
        });
        check(at + "table: no number or system user's name is cut off (huge values)", table.cut.length === 0, table.cut.join("; "));
        check(at + "table: speeds lose the decimal from 100 MB/s, CPU % and energy from 1,000",
          ["999.9", "999 MB/s", "99.9 MB/s", "1235", "1.3 GB/s", "1.0 GB/s", "_windowserver"].every((x) => table.texts.indexOf(x) >= 0), JSON.stringify(table.texts));
        check(at + "table: all 14 Claude Code dots show", table.dots === 14 && table.inside === 14, JSON.stringify({ dots: table.dots, inside: table.inside }));
      }
    }
    // the check itself can fail: a value too long for its cell, and a caption too long for its column, are both reported
    await page.evaluate(() => {
      document.querySelector("#ch-cpu .kv dd").textContent = "88.8 % of everything this Mac has, and then some";
      document.querySelector("#ch-energy .ro .bl").textContent = "Power draw, whole Mac and the charger too";
    });
    const planted = await statProblems();
    check("window: the fit check reports a cut-off value and a crowded caption when there is one",
      planted.some((t) => /^cpu User: .*cut off/.test(t)) && planted.some((t) => /^energy column 1: ends/.test(t)), planted.join("; "));
    // how the numbers shrink instead of being cut: TB from 1,000 GB, the four totals for today in whole GB from 100, swap one decimal from 100 GB
    await page.evaluate((s) => window.Vitals.update(s), heavy(base, "big", "plugged"));
    const forms = await page.evaluate(() => {
      const o = {};
      document.querySelectorAll("#scope .kv dt").forEach((d) => { o[d.textContent] = d.nextElementSibling.textContent; });
      return o;
    });
    await page.evaluate((s) => window.Vitals.update(s), heavy(base, "wide", "plugged"));
    const formsWide = await page.evaluate(() => {
      const o = {};
      document.querySelectorAll("#scope .kv dt").forEach((d) => { o[d.textContent] = d.nextElementSibling.textContent; });
      return o;
    });
    check("window: sizes read in TB from 1,000 GB, and are unchanged under it",
      forms["Capacity"] === "7.92 TB" && forms["Written today"] === "1.92 TB" && forms["Received today"] === "1.92 TB" && forms["Swapped out"] === "12.01 TB" && formsWide["Capacity"] === "999.9 GB" && formsWide["Free"] === "999.9 GB",
      JSON.stringify([forms["Capacity"], forms["Written today"], forms["Received today"], forms["Swapped out"], formsWide["Capacity"], formsWide["Free"]]));
    check("window: today's totals drop the decimal from 100 GB; swap keeps two decimals under 100 GB, one from there",
      formsWide["Received today"] === "99.9 GB" && formsWide["Sent today"] === "999 GB" && formsWide["Written today"] === "999 GB" && formsWide["Swapped out"] === "999 GB" &&
      formsWide["Swap"] === "99.99 GB / 99.99" && forms["Swap"] === "116.5 GB / 117.0",
      JSON.stringify([formsWide["Received today"], formsWide["Sent today"], formsWide["Written today"], formsWide["Swapped out"], formsWide["Swap"], forms["Swap"]]));
    await page.emulateMedia({ colorScheme: null });
    await page.setViewportSize({ width: 1280, height: 880 });

    /* ---------- popover: free space under the Disk row's speeds, in the app's color for the disk ---------- */
    const diskRow = () => page.evaluate(() => {
      const css = (v) => { const i = document.createElement("i"); i.style.color = "var(" + v + ")"; document.body.appendChild(i); const c = getComputedStyle(i).color; i.remove(); return c; };
      const pr = document.getElementById("r-disk"), row = pr.parentElement.getBoundingClientRect(), box = pr.getBoundingClientRect(), r = document.createRange();
      const cs = getComputedStyle(pr), left = box.left + parseFloat(cs.paddingLeft), right = box.right - parseFloat(cs.paddingRight);
      const lines = Array.from(pr.children).map((el) => { r.selectNodeContents(el); const b = r.getBoundingClientRect(); return { text: el.textContent, left: b.left, right: b.right, top: b.top, bottom: b.bottom }; });
      const free = Array.from(pr.children).filter((el) => / free$/.test(el.textContent))[0];
      const third = (id) => { const el = document.getElementById(id).lastElementChild, c = getComputedStyle(el); return c.fontSize + " " + c.fontWeight; };
      return { free: free ? free.textContent : null, cls: free ? free.className : null, color: free ? getComputedStyle(free).color : null,
        style: free ? getComputedStyle(free).fontSize + " " + getComputedStyle(free).fontWeight : null, like: third("r-mem"),
        gray: css("--ink-3"), warn: css("--warn"), crit: css("--crit"), n: lines.length,
        inside: lines.every((l) => l.left >= left - 0.5 && l.right <= right + 0.5 && l.top >= row.top && l.bottom <= row.bottom),
        spare: Math.min.apply(null, lines.map((l) => Math.min(l.left - left, l.top - row.top, row.bottom - l.bottom))),
        rows: Array.from(document.querySelectorAll(".pch")).map((x) => x.getBoundingClientRect().height), scope: document.getElementById("pscope").getBoundingClientRect().height,
        page: document.body.getBoundingClientRect().height };
    });
    const disk = (freeBytes, word, more) => { const s = JSON.parse(JSON.stringify(base)); s.disk.freeBytes = freeBytes; s.strain.disk = word; return Object.assign(s, more || {}); };
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width: 356, height: 900 });
      await page.goto(url("popover.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const at = "popover " + scheme + ": ";
      const calm = await diskRow();
      check(at + "the Disk row says how much is free, small and gray like the other rows' third lines",
        calm.free === "94.3 GB free" && calm.cls === "" && calm.color === calm.gray && calm.style === calm.like && calm.n === 3, JSON.stringify(calm));
      await page.evaluate((s) => window.Vitals.update(s), disk(39.6e9, "warn"));
      const warn = await diskRow();
      await page.evaluate((s) => window.Vitals.update(s), disk(9.9e9, "crit"));
      const crit = await diskRow();
      check(at + "free space is amber when the app says the disk is low, red when it says critical",
        warn.free === "39.6 GB free" && warn.color === warn.warn && crit.free === "9.9 GB free" && crit.color === crit.crit && warn.warn !== warn.gray && crit.crit !== warn.warn,
        JSON.stringify([warn.free, warn.color, crit.free, crit.color]));
      // the page never judges the disk itself: nearly full but the app says ok (or says nothing) stays gray
      await page.evaluate((s) => window.Vitals.update(s), disk(1e9, "ok"));
      const quiet = await diskRow();
      const noBlock = disk(1e9, "ok"); delete noBlock.strain;
      await page.evaluate((s) => window.Vitals.update(s), noBlock);
      const older = await diskRow();
      check(at + "free space has no color of its own (the app says ok, or sends no verdict)", quiet.color === quiet.gray && older.color === older.gray && quiet.free === "1.0 GB free", JSON.stringify([quiet.free, quiet.color, older.color]));
      // the widest it can get, beside the widest speeds: nothing leaves the row or its column
      const wide = [];
      for (const f of [1.82e12, 999.94e9, 7919.2e9]) {
        const s = disk(f, "crit"); s.disk.readBps = 999.94e6; s.disk.writeBps = 999.94e6;
        await page.evaluate((s) => window.Vitals.update(s), s);
        wide.push(await diskRow());
      }
      check(at + "free space is never cut off or out of its row (1.82 TB, 999.9 GB, 7.92 TB beside 999.9 MB/s)",
        wide.map((w) => w.free).join(" | ") === "1.82 TB free | 999.9 GB free | 7.92 TB free" && wide.every((w) => w.inside && w.spare >= 1), JSON.stringify(wide.map((w) => [w.free, w.inside, w.spare])));
      // no free space in the feed: the row is the two speeds, as before
      const none = disk(null, "ok");
      await page.evaluate((s) => window.Vitals.update(s), none);
      const bare = await diskRow();
      check(at + "without a free-space number the row is just the two speeds", bare.free === null && bare.n === 2, JSON.stringify([bare.free, bare.n]));
      const all = [calm, warn, crit, quiet, older, bare].concat(wide);
      check(at + "every row keeps its height (52 px) and the drop-down its length, in every state",
        all.every((x) => x.rows.length === 6 && x.rows.every((h) => h === 52) && x.scope === calm.scope && x.page === calm.page) && calm.scope === 6 * 52 && calm.page > 400,
        JSON.stringify(all.map((x) => [x.rows.join(","), x.scope, x.page])));
    }
    // sample.js can show all three: ?disk=warn and ?disk=crit
    await page.emulateMedia({ colorScheme: null });
    const shown = {};
    for (const q of ["", "&disk=warn", "&disk=crit"]) {
      await page.goto(url("popover.html") + q);
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const d = await diskRow();
      shown[q] = [d.free, d.cls, await page.evaluate(() => window.Vitals.last.strain.disk)];
    }
    check("sample feed: calm, ?disk=warn and ?disk=crit show the three disk states",
      JSON.stringify(shown) === JSON.stringify({ "": ["94.3 GB free", "", "ok"], "&disk=warn": ["39.6 GB free", "w", "warn"], "&disk=crit": ["9.9 GB free", "c", "crit"] }), JSON.stringify(shown));

    /* ---------- popover: no line of a row's right-hand column reaches its chart, however big the numbers ---------- */
    // A row is a chart and a 128 px column of right-aligned lines, so a line that is too long sticks out to the
    // left, over the end of the chart (Vinnie's screenshot of 1.1, 2026-12-14: "Swap 11.19 / 12.00 GB"). Every line
    // has to start 4 px or more after the chart's right edge, end inside the column's padding and sit inside its
    // row. Measured on the text itself. A new line or number format needs its widest value added to `fills` below.
    const columnLook = () => page.evaluate(() => {
      const bad = [], lines = {}, r = document.createRange();
      let spare = Infinity;
      document.querySelectorAll(".pch").forEach((row) => {
        const name = row.querySelector(".lab").textContent, plot = row.querySelector(".plot").getBoundingClientRect();
        const pr = row.querySelector(".pr"), box = row.getBoundingClientRect();
        const right = pr.getBoundingClientRect().right - parseFloat(getComputedStyle(pr).paddingRight);
        lines[name] = Array.from(pr.children).map((el) => {
          r.selectNodeContents(el);
          // left and right from the text; top and bottom from the line's own box (a font's box is taller than its line)
          const q = r.getBoundingClientRect(), line = el.getBoundingClientRect(), gap = q.left - plot.right, say = name + " '" + el.textContent + "'";
          if (gap < 4) bad.push(say + " starts " + gap.toFixed(1) + " px after its chart (needs 4; the line is " + q.width.toFixed(1) + " px)");
          if (q.right > right + 0.5 || line.top < box.top || line.bottom > box.bottom || el.scrollWidth > el.clientWidth) bad.push(say + " is cut off");
          spare = Math.min(spare, line.top - box.top - parseFloat(getComputedStyle(row).borderTopWidth), box.bottom - line.bottom);
          return el.textContent;
        });
      });
      // six rows, each with a line or more: a page that drew nothing must not pass
      if (Object.keys(lines).length !== 6 || Object.keys(lines).some((k) => !lines[k].length)) bad.push("expected six rows with lines, found " + JSON.stringify(lines));
      return { bad, lines, spare, rows: Array.from(document.querySelectorAll(".pch")).map((x) => x.getBoundingClientRect().height),
        scope: document.getElementById("pscope").getBoundingClientRect().height, page: document.body.getBoundingClientRect().height };
    });
    const fill = (f) => { const s = JSON.parse(JSON.stringify(base)); f(s); return s; };
    const swapOf = (used, total) => fill((s) => { s.memory.swapUsedBytes = used * G; s.memory.swapTotalBytes = total * G; });
    // the widest each line can print; `want` is what has to show (so a feed that stops printing its widest value is caught)
    const fills = [
      { name: "RAM 127.9 / 128 GB, CPU at 100, GPU memory 99.9 GB and 40 cores, 999.9 MB/s everywhere, 999.9 GB free, 140 W into the battery",
        feed: fill((s) => {
          Object.assign(s.memory, { totalBytes: 128 * G, usedBytes: 127.9 * G });
          Object.assign(s.cpu, { totalPct: 100, userPct: 100, systemPct: 100 });
          s.gpu = { pct: 100, memBytes: 99.9 * G }; s.host.gpuCores = 40;
          Object.assign(s.disk, { readBps: 999.9e6, writeBps: 999.9e6, freeBytes: 999.9e9 });
          Object.assign(s.network, { inBps: 999.9e6, outBps: 999.9e6 });
          Object.assign(s.energy, { watts: 140, fanRPM: 13517, pluggedIn: true, batteryW: 140, fullyCharged: false });
        }),
        want: { Memory: ["100% used", "RAM 127.9 / 128 GB"], CPU: ["100%", "User 100 · Sys 100"], GPU: ["100%", "Memory 99.9 GB", "40 cores"],
          Disk: ["▲999.9MB/s read", "▼999.9MB/s write", "999.9 GB free"], Network: ["▲999.9MB/s in", "▼999.9MB/s out"],
          Energy: ["140.0 W for Mac", "Fan 13,517 rpm", "To battery 140 W"] } },
      { name: "CPU just under 100, GPU memory 127.9 GB, 1.0 GB/s everywhere, 1.82 TB free, not charging",
        feed: fill((s) => {
          Object.assign(s.cpu, { totalPct: 100, userPct: 99.94, systemPct: 99.94 });
          s.gpu = { pct: 100, memBytes: 127.9 * G }; s.host.gpuCores = 40;
          Object.assign(s.disk, { readBps: 999.96e6, writeBps: 999.96e6, freeBytes: 1.82e12 });
          Object.assign(s.network, { inBps: 999.96e6, outBps: 999.96e6 });
          Object.assign(s.energy, { watts: 140, fanRPM: 13517, pluggedIn: true, batteryW: 0, fullyCharged: false });
        }),
        want: { CPU: ["100%", "User 99.9 · Sys 99.9"], GPU: ["100%", "Memory 127.9 GB", "40 cores"], Disk: ["▲1.0GB/s read", "▼1.0GB/s write", "1.82 TB free"],
          Network: ["▲1.0GB/s in", "▼1.0GB/s out"], Energy: ["140.0 W for Mac", "Fan 13,517 rpm", "Not charging"] } },
      { name: "one core's worth of user time at 100, battery full",
        feed: fill((s) => {
          Object.assign(s.cpu, { totalPct: 100, userPct: 99.96, systemPct: 0.04 });
          Object.assign(s.energy, { watts: 140, fanRPM: 13517, pluggedIn: true, batteryW: 0, fullyCharged: true });
        }),
        want: { CPU: ["100%", "User 100 · Sys 0"], Energy: ["140.0 W for Mac", "Fan 13,517 rpm", "Battery full"] } },
      { name: "a Mac with no battery: the energy score",
        feed: fill((s) => {
          Object.assign(s.energy, { batteryPct: null, batteryW: null, adapterWatts: null, pluggedIn: false, watts: null, impact: 1234.5, fanRPM: 13517 });
          s.live.powerW = s.live.powerW.map(() => null); s.live.energyImpact = s.live.energyImpact.map(() => 1234.5);
        }),
        want: { Energy: ["1234.5 score", "Fan 13,517 rpm"] } },
    ];
    // swap, as fed (used, total in GB) and as it has to read: two decimals while the pair is under 10 GB, one from
    // 10 GB, none from 100 GB, the same for both numbers, picked from the bigger one
    const swaps = [[6.47, 8, "Swap 6.47 / 8.00 GB"], [9.99, 9.99, "Swap 9.99 / 9.99 GB"], [11.19, 12, "Swap 11.2 / 12.0 GB"], [3.21, 12, "Swap 3.2 / 12.0 GB"],
      [99.9, 99.9, "Swap 99.9 / 99.9 GB"], [116.47, 117, "Swap 116 / 117 GB"], [0, 0, "Swap 0.00 / 0.00 GB"],
      // a number that would round up to one more digit already counts as the next size
      [9.996, 9.996, "Swap 10.0 / 10.0 GB"], [99.96, 99.96, "Swap 100 / 100 GB"], [999.4, 1000, "Swap 999 / 1000 GB"]];
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width: 356, height: 900 });
      await page.goto(url("popover.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const at = "popover " + scheme + ": ", seen = [];
      const plain = await columnLook();
      seen.push(plain);
      check(at + "no line of a row's column is within 4 px of its chart or cut off (sample feed)", plain.bad.length === 0, plain.bad.join("; "));
      // the swap line from the screenshot, and every size swap can be
      const swapBad = [], swapText = [];
      for (const [used, total] of swaps) {
        await page.evaluate((s) => window.Vitals.update(s), swapOf(used, total));
        const got = await columnLook();
        seen.push(got);
        got.bad.forEach((t) => swapBad.push(t));
        swapText.push(got.lines.Memory[2]);
      }
      check(at + "the swap line never reaches the chart (9.99 / 9.99, 11.19 / 12.00, 99.9 / 99.9, 116.47 / 117 GB and the sizes between)", swapBad.length === 0, swapBad.join("; "));
      check(at + "swap reads as a pair: two decimals under 10 GB, one from 10 GB, none from 100 GB",
        swapText.join(" | ") === swaps.map((x) => x[2]).join(" | "), swapText.join(" | "));
      for (const f of fills) {
        await page.evaluate((s) => window.Vitals.update(s), f.feed);
        const got = await columnLook();
        seen.push(got);
        const missing = [];
        Object.keys(f.want).forEach((row) => f.want[row].forEach((t) => { if (got.lines[row].indexOf(t) < 0) missing.push(row + " should say '" + t + "', says '" + got.lines[row].join("', '") + "'"); }));
        check(at + "widest values fit: " + f.name, got.bad.length === 0 && missing.length === 0, got.bad.concat(missing).join("; "));
      }
      // three lines in a 52 px row: none of them touches the divider above or below (fixed line heights, any font)
      check(at + "every line of a row's column keeps 2 px or more from the row's dividers, whatever the numbers",
        seen.every((x) => x.spare >= 2), JSON.stringify(seen.map((x) => x.spare)));
      check(at + "every row is still 52 px and the drop-down the same length, whatever the numbers",
        seen.every((x) => x.rows.length === 6 && x.rows.every((h) => h === 52) && x.scope === 6 * 52 && x.page === plain.page) && plain.page > 400,
        JSON.stringify(seen.map((x) => [x.rows.join(","), x.scope, x.page])));
      // the check itself can fail: a line too long for the column is reported
      await page.evaluate(() => { document.querySelector("#r-gpu span").textContent = "Memory 127.9 GB of 128"; });
      const planted = await columnLook();
      check(at + "the column check reports a line that reaches the chart when there is one",
        planted.bad.length === 1 && /^GPU 'Memory 127\.9 GB of 128' starts /.test(planted.bad[0]), planted.bad.join("; "));
    }
    await page.emulateMedia({ colorScheme: null });
    await page.setViewportSize({ width: 1280, height: 880 });

    /* ---------- popover: the rows read top to bottom like the menu bar's dials read left to right ---------- */
    // CPU, GPU, Memory (the dials' RAM), then Disk, Network, Energy (Vinnie, 2026-12-15). A row is wired by its name,
    // so each one keeps its own chart, its own numbers, and only Memory is ever colored by strain.
    const ORDER = ["CPU", "GPU", "Memory", "Disk", "Network", "Energy"];
    const rowsLook = () => page.evaluate(() => {
      const css = (v) => { const i = document.createElement("i"); i.style.color = "var(" + v + ")"; document.body.appendChild(i); const c = getComputedStyle(i).color; i.remove(); return c; };
      const warn = css("--warn"), crit = css("--crit");
      const rows = Array.from(document.querySelectorAll(".pch")).map((row) => {
        const svg = row.querySelector(".plot svg"), pr = row.querySelector(".pr");
        // what kind of chart: which shapes the strip made ("level", "stack", "single", "mirror")
        const kind = svg ? (Array.from(svg.querySelectorAll("path")).map((x) => (/f-(\w+)-a/.exec(x.getAttribute("class") || "") || [])[1]).filter(Boolean)[0] || "") : "none";
        // anything in the row drawn in the amber or the red: text by its color, chart parts by their classes
        const colored = Array.from(pr.querySelectorAll("*")).filter((el) => { const c = getComputedStyle(el).color; return c === warn || c === crit; }).map((el) => el.textContent);
        const chart = svg ? Array.from(svg.querySelectorAll("stop.st-warn, stop.st-crit, circle.warn, circle.crit, line.thr.on")).map((el) => el.tagName + "." + el.getAttribute("class")) : [];
        return { label: row.querySelector(".lab").textContent, id: pr.id, kind, text: Array.from(pr.children).map((el) => el.textContent), colored, chart,
          top: row.getBoundingClientRect().top, height: row.getBoundingClientRect().height };
      });
      return { rows, scope: document.getElementById("pscope").getBoundingClientRect().height, page: document.body.getBoundingClientRect().height,
        after: Array.from(document.querySelectorAll("#pscope ~ *")).map((x) => x.className || x.tagName).slice(0, 3) };
    });
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width: 356, height: 900 });
      await page.goto(url("popover.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const at = "popover " + scheme + ": ";
      const calm = await rowsLook();
      check(at + "the rows read CPU, GPU, Memory, Disk, Network, Energy, top to bottom",
        calm.rows.map((r) => r.label).join(", ") === ORDER.join(", ") && calm.rows.every((r, i) => i === 0 || r.top > calm.rows[i - 1].top), JSON.stringify(calm.rows.map((r) => [r.label, r.top])));
      check(at + "each row has its own chart (CPU stacked, GPU and Energy one line, Memory a level, Disk and Network mirrored)",
        calm.rows.map((r) => r.label + " " + r.id + " " + r.kind).join(", ") === "CPU r-cpu stack, GPU r-gpu single, Memory r-mem level, Disk r-disk mirror, Network r-net mirror, Energy r-energy single",
        calm.rows.map((r) => r.label + " " + r.id + " " + r.kind).join(", "));
      const says = (r, re) => r.text.some((t) => re.test(t));
      check(at + "each row has its own numbers (User / Sys under CPU, cores under GPU, RAM and Swap under Memory, ...)",
        says(calm.rows[0], /^User .* · Sys /) && says(calm.rows[1], /^14 cores$/) && says(calm.rows[2], /^RAM /) && says(calm.rows[2], /^Swap /) && says(calm.rows[2], /% used$/) &&
        says(calm.rows[3], /read$/) && says(calm.rows[3], / free$/) && says(calm.rows[4], / in$/) && says(calm.rows[4], / out$/) && says(calm.rows[5], / W for Mac$/),
        JSON.stringify(calm.rows.map((r) => r.text)));
      check(at + "six rows of 52 px, the drop-down as long as before the rows moved (601 px with the sample feed), Memory by app still under them",
        calm.rows.length === 6 && calm.rows.every((r) => r.height === 52) && calm.scope === 312 && calm.page === 601 && calm.after.join(",") === "paxis,sec,DIV", JSON.stringify([calm.rows.map((r) => r.height), calm.scope, calm.page, calm.after]));
      // memory and swap strained, then critical: the amber / red is on the Memory row, chart and numbers, and nowhere else
      const tense = {};
      for (const [word, code] of [["warn", 1], ["crit", 2]]) {
        const s = strained(base, word === "crit" ? 90 : 72, word, code); s.strain.swap = word;
        await page.evaluate((s) => window.Vitals.update(s), s);
        tense[word] = await rowsLook();
      }
      const mem = (look) => look.rows.filter((r) => r.label === "Memory")[0], others = (look) => look.rows.filter((r) => r.label !== "Memory");
      check(at + "strained memory and swap color the Memory row: its number, its swap line, its chart",
        mem(tense.warn).colored.length === 3 && /% used$/.test(mem(tense.warn).colored[0]) && /^Swap /.test(mem(tense.warn).colored[2]) && mem(tense.warn).chart.some((c) => /stop\.st-warn/.test(c)) && mem(tense.warn).chart.some((c) => /circle\..*warn/.test(c)) &&
        mem(tense.crit).colored.length === 3 && mem(tense.crit).chart.some((c) => /stop\.st-crit/.test(c)) && mem(tense.crit).chart.some((c) => /circle\..*crit/.test(c)),
        JSON.stringify([mem(tense.warn).colored, mem(tense.warn).chart, mem(tense.crit).colored, mem(tense.crit).chart]));
      check(at + "...and no other row: CPU, GPU, Disk, Network and Energy stay uncolored",
        others(tense.warn).length === 5 && others(tense.warn).concat(others(tense.crit)).every((r) => r.colored.length === 0 && r.chart.length === 0),
        JSON.stringify(others(tense.warn).concat(others(tense.crit)).map((r) => [r.label, r.colored, r.chart])));
      await page.evaluate((s) => window.Vitals.update(s), strained(base, 40, "ok", 0));
      const easy = await rowsLook();
      check(at + "with nothing strained no row is colored, Memory included",
        easy.rows.length === 6 && easy.rows.every((r) => r.colored.length === 0 && r.chart.length === 0), JSON.stringify(easy.rows.map((r) => [r.label, r.colored, r.chart])));
    }
    await page.emulateMedia({ colorScheme: null });
    await page.setViewportSize({ width: 1280, height: 880 });

    /* ---------- window: its chart rows are in the same order as the drop-down's ---------- */
    // Each row is wired by its name here too: its own chart, readout and hover label, at every chart range, and only
    // the Memory row is ever colored by strain.
    const winRows = () => page.evaluate(() => {
      const css = (v) => { const i = document.createElement("i"); i.style.color = "var(" + v + ")"; document.body.appendChild(i); const c = getComputedStyle(i).color; i.remove(); return c; };
      const warn = css("--warn"), crit = css("--crit");
      return Array.from(document.querySelectorAll("#scope .ch")).map((row) => {
        const svg = row.querySelector(".plot svg"), ro = row.querySelector(".ro"), tag = row.querySelector(".plot .htag");
        const kind = Array.from(svg.querySelectorAll("path")).map((x) => (/f-(\w+)-a/.exec(x.getAttribute("class") || "") || [])[1]).filter(Boolean)[0] || "";
        const colored = Array.from(ro.querySelectorAll(".big, dd")).filter((el) => { const c = getComputedStyle(el).color; return c === warn || c === crit; })
          .map((el) => (el.previousElementSibling && el.tagName === "DD" ? el.previousElementSibling.textContent : "big"));
        const chart = Array.from(svg.querySelectorAll("stop.st-warn, stop.st-crit, circle.warn, circle.crit, line.thr.on")).map((el) => el.tagName + "." + el.getAttribute("class"));
        const tagColor = tag && tag.style.display !== "none" ? getComputedStyle(tag).color : null;
        return { label: row.querySelector(".nm b").textContent, id: row.id, kind, colored, chart, top: row.getBoundingClientRect().top, height: row.getBoundingClientRect().height,
          first: (ro.querySelector("dt") || {}).textContent || "", tag: tag && tag.style.display !== "none" ? tag.textContent : null, tagColored: tagColor === warn || tagColor === crit,
          scale: Array.from(row.querySelectorAll(".plot .sc")).map((x) => x.textContent).join(" / ") };
      });
    });
    const hoverMid = (frac) => page.evaluate((frac) => {
      const plot = document.querySelector("#ch-cpu .plot"), r = plot.getBoundingClientRect();
      document.getElementById("scope").dispatchEvent(new MouseEvent("mousemove", { clientX: r.left + frac * plot.clientWidth, clientY: r.top + 5, bubbles: true }));
    }, frac);
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      await page.goto(url("window.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const at = "window " + scheme + ": ";
      const calm = await winRows();
      check(at + "the chart rows read CPU, GPU, Memory, Disk, Network, Energy, top to bottom, like the drop-down",
        calm.map((r) => r.label).join(", ") === ORDER.join(", ") && calm.every((r, i) => i === 0 || r.top > calm[i - 1].top), JSON.stringify(calm.map((r) => [r.label, r.top])));
      check(at + "each row has its own chart, scale and first stat, and its height (GPU 44 px, the others 68)",
        calm.map((r) => [r.id, r.kind, r.first, r.height].join(" ")).join(", ") === "ch-cpu stack User 68, ch-gpu single Pixels 44, ch-mem level Pressure 68, ch-disk mirror Read today 68, ch-net mirror Packets in/s 68, ch-energy single Battery 68" &&
        /^100% \/ 0$/.test(calm[0].scale) && /^100% \/ 0$/.test(calm[2].scale) && /B\/s \/ .*B\/s$/.test(calm[3].scale) && /W \/ 0$/.test(calm[5].scale),
        JSON.stringify(calm.map((r) => [r.id, r.kind, r.first, r.height, r.scale])));
      // strained, then critical memory and swap: the Memory row's big number, Pressure, Swap and chart, and no other row
      const tense = {};
      for (const [word, code] of [["warn", 1], ["crit", 2]]) {
        const s = strained(base, word === "crit" ? 90 : 72, word, code); s.strain.swap = word;
        await page.evaluate((s) => window.Vitals.update(s), s);
        await hoverMid(0.9);
        tense[word] = await winRows();
      }
      const all = tense.warn.concat(tense.crit), memRows = all.filter((r) => r.id === "ch-mem"), rest = all.filter((r) => r.id !== "ch-mem");
      check(at + "strained memory and swap color the Memory row: its number, Pressure, Swap, its chart and its hover label",
        memRows.length === 2 && memRows.every((r) => r.colored.join(",") === "big,Pressure,Swap" && r.tagColored) &&
        memRows[0].chart.some((c) => /stop\.st-warn/.test(c)) && memRows[1].chart.some((c) => /stop\.st-crit/.test(c)), JSON.stringify(memRows.map((r) => [r.colored, r.chart, r.tag, r.tagColored])));
      check(at + "...and no other row: CPU, GPU, Disk, Network and Energy stay uncolored, hover labels too",
        rest.length === 10 && rest.every((r) => r.colored.length === 0 && r.chart.length === 0 && !r.tagColored), JSON.stringify(rest.map((r) => [r.label, r.colored, r.chart, r.tagColored])));
      // hover: every row's label is its own kind of value, at each chart range
      await page.evaluate((s) => window.Vitals.update(s), base);
      const tags = {};
      for (const rg of ["5m", "1h", "12h"]) {
        await page.evaluate((rg) => window.Vitals.setRange(rg), rg);
        await hoverMid(0.97);
        tags[rg] = (await winRows()).map((r) => r.tag);
      }
      await page.evaluate(() => { document.getElementById("scope").dispatchEvent(new MouseEvent("mouseleave")); window.Vitals.setRange("5m"); });
      const own = (t) => t.length === 6 && /^\d+%$/.test(t[0]) && /^\d+%$/.test(t[1]) && /^\d+%$/.test(t[2]) && /B\/s · .*B\/s|– · –/.test(t[3]) && /B\/s · .*B\/s|– · –/.test(t[4]) && /^[\d.]+ W$/.test(t[5]);
      check(at + "hovering shows each row its own value (%, %, %, read · write, in · out, watts) at 5 min, 1 hour and 12 hours",
        own(tags["5m"]) && own(tags["1h"]) && own(tags["12h"]), JSON.stringify(tags));
    }
    await page.emulateMedia({ colorScheme: null });

    /* ---------- a 2 s tick only touches what changed ---------- */
    // The same snapshot again adds or removes no element on either page (the drop-down's "Memory by app" used to be
    // rebuilt every tick: its innerHTML never read back the way it was written). In the window, a tick where one
    // process's CPU changes keeps every row and changes that one cell; selecting a row keeps the rows too.
    const churn = (feed) => page.evaluate(async (feed) => {
      let changed = 0;
      const mo = new MutationObserver((l) => l.forEach((m) => { if (m.type === "childList") changed += m.addedNodes.length + m.removedNodes.length; }));
      mo.observe(document.body, { subtree: true, childList: true });
      window.Vitals.update(JSON.parse(feed));
      await new Promise((r) => setTimeout(r, 0));
      mo.disconnect();
      return changed;
    }, JSON.stringify(feed));
    for (const p of ["popover.html", "window.html"]) {
      await page.goto(url(p));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const again = await churn(base);
      check(p.replace(".html", "") + ": the same snapshot again adds or removes nothing on the page", again === 0, again + " nodes added or removed");
    }
    const rowsBefore = await page.evaluate(() => { window.__rows = Array.from(document.querySelectorAll("#pb tr[data-id]")); window.__bars = Array.from(document.querySelectorAll("#cores u")); return window.__rows.length; });
    const oneCpu = JSON.parse(JSON.stringify(base));
    oneCpu.processes.find((p) => p.name === "Finder").cpuPct = 7.7;
    oneCpu.cpu.cores[0].pct = 3;
    await page.evaluate((s) => window.Vitals.update(s), oneCpu);
    const patched = await page.evaluate(() => {
      const rows = Array.from(document.querySelectorAll("#pb tr[data-id]")), bars = Array.from(document.querySelectorAll("#cores u"));
      return { same: rows.length === window.__rows.length && rows.every((r, i) => r === window.__rows[i]), finder: document.querySelector('#pb tr[data-id="pid:640"] td:nth-child(3)').textContent,
        bars: bars.length === window.__bars.length && bars.every((b, i) => b === window.__bars[i]), bar0: bars[0].style.height };
    });
    check("window: a tick keeps the table's rows and the core bars, and changes only what changed", rowsBefore > 10 && patched.same && patched.finder === "7.7" && patched.bars && patched.bar0 === "3%", JSON.stringify(patched));
    await page.click('tr[data-id="pid:640"]');
    const picked = await page.evaluate(() => {
      const rows = Array.from(document.querySelectorAll("#pb tr[data-id]"));
      return { same: rows.every((r, i) => r === window.__rows[i]), sel: rows.filter((r) => r.classList.contains("sel")).map((r) => r.dataset.id) };
    });
    check("window: selecting a row keeps the rows and marks that one", picked.same && picked.sel.join() === "pid:640", JSON.stringify(picked));
    // scrolled or re-sorted, the rows in view are new and right
    await page.evaluate(() => { document.querySelector('#ph th[data-k="name"]').click(); });
    const byName = await page.evaluate(() => Array.from(document.querySelectorAll("#pb tr[data-id] td:first-child .t")).slice(0, 3).map((t) => t.textContent));
    check("window: sorting rebuilds the rows in the new order", byName.join(",") === "bluetoothd,Claude,Claude Code", byName.join(","));

    /* ---------- window: a value macOS won't give ("–") sorts last, whichever way the column is sorted ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const hidden = JSON.parse(JSON.stringify(base));
    hidden.processes = [rowOf("pid:9001", 9001, "big", "vinnie", 5e9), Object.assign(rowOf("pid:9002", 9002, "rootA", "root", null), { cpuPct: null }),
      rowOf("pid:9003", 9003, "small", "vinnie", 1e9), Object.assign(rowOf("pid:9004", 9004, "rootB", "root", null), { cpuPct: null })];
    hidden.processes[0].cpuPct = 0.5; hidden.processes[2].cpuPct = 9;
    await page.evaluate((s) => window.Vitals.update(s), hidden);
    const order = () => page.evaluate(() => Array.from(document.querySelectorAll("#pb tr[data-id] .t")).map((t) => t.textContent).join(","));
    const sorted = { memDown: await order() };
    await page.click('#ph th[data-k="memBytes"]'); sorted.memUp = await order();
    await page.click('#ph th[data-k="cpuPct"]'); sorted.cpuDown = await order();
    await page.click('#ph th[data-k="cpuPct"]'); sorted.cpuUp = await order();
    check("window: rows with no number sort last, small to large and large to small",
      sorted.memDown === "big,small,rootA,rootB" && sorted.memUp === "small,big,rootA,rootB" && sorted.cpuDown === "small,big,rootA,rootB" && sorted.cpuUp === "big,small,rootA,rootB", JSON.stringify(sorted));

    /* ---------- hundreds of model dots and very long names: the name stays, only whole dots show ---------- */
    const crowd = JSON.parse(JSON.stringify(base));
    const cc = crowd.processes.find((p) => p.id === "group:claude-code");
    while (cc.children.length < 240) cc.children.push(Object.assign({}, cc.children[cc.children.length % 8], { id: "pid:crowd" + cc.children.length }));
    cc.memBytes = 50 * G;   // first in "Memory by app"
    const longName = "Very Long Application Name That Goes On And On Helper (Renderer)";
    crowd.processes.push(Object.assign(rowOf("pid:9101", 9101, longName, "vinnie", 20 * G), { startedBy: "Claude Code · a-folder-with-a-long-name" }));
    crowd.processes.push(rowOf("pid:9102", 9102, "מעבד תמלילים ארוך מאוד עם שם ארוך מאוד מאוד מאוד", "vinnie", 19 * G));
    const nameLook = (sel) => page.evaluate((sel) => {
      const out = {};
      document.querySelectorAll(sel).forEach((row) => {
        const name = row.querySelector(".tn > span, .nmc .t"), box = row.getBoundingClientRect(), dots = Array.from(row.querySelectorAll(".dots .mdot"));
        const holder = row.querySelector(".dots"), hb = holder ? holder.getBoundingClientRect() : null;
        const seen = dots.filter((d) => { const b = d.getBoundingClientRect(); return hb && b.top < hb.bottom && b.left >= hb.left - 0.5 && b.right <= hb.right + 0.5; });
        const half = dots.filter((d) => { const b = d.getBoundingClientRect(); return hb && b.top < hb.bottom && b.left < hb.right && b.right > hb.right + 0.5; });
        out[name.textContent.slice(0, 12)] = { nameW: Math.round(name.getBoundingClientRect().width), full: name.scrollWidth <= name.clientWidth, cut: name.scrollWidth > name.clientWidth,
          dir: getComputedStyle(name).direction, dots: dots.length, seen: seen.length, half: half.length, inside: name.getBoundingClientRect().right <= box.right };
      });
      return out;
    }, sel);
    await page.setViewportSize({ width: 356, height: 900 });
    await page.goto(url("popover.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    await page.evaluate((s) => window.Vitals.update(s), crowd);
    const popNames = await nameLook(".top");
    const popCode = popNames["Claude Code"], popLong = popNames["Very Long Ap"], popRtl = Object.keys(popNames).map((k) => popNames[k]).filter((x) => x.dir === "rtl")[0];
    const popLen = await page.evaluate(() => document.body.getBoundingClientRect().height);
    check("popover: 240 model dots leave \"Claude Code\" whole and show only whole dots",
      popCode && popCode.full && popCode.dots === 240 && popCode.seen >= 10 && popCode.seen < 240 && popCode.half === 0, JSON.stringify(popCode));
    check("popover: a very long name is cut with \"…\" inside its row, a right-to-left one reads right to left, the drop-down keeps its length",
      popLong && popLong.cut && popLong.inside && popRtl && popRtl.cut && popRtl.inside && popLen === 601, JSON.stringify([popLong, popRtl, popLen]));
    await page.setViewportSize({ width: 1100, height: 880 });
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    await page.evaluate((s) => window.Vitals.update(s), crowd);
    const winNames = await nameLook("#pb tr[data-id]");
    const winCode = winNames["Claude Code"], winRtl = Object.keys(winNames).map((k) => winNames[k]).filter((x) => x.dir === "rtl")[0];
    check("window 1100: 240 model dots leave \"Claude Code\" whole and show only whole dots; long and right-to-left names stay in their cell",
      winCode && winCode.full && winCode.seen >= 10 && winCode.half === 0 && winNames["Very Long Ap"].inside && winRtl && winRtl.inside, JSON.stringify(winNames));
    await page.setViewportSize({ width: 1280, height: 880 });

    /* ---------- window: names line up; the controls say what they are ---------- */
    for (const width of [1100, 1280]) {
      await page.setViewportSize({ width, height: 880 });
      await page.goto(url("window.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      await page.click('#pb .chev[data-id="group:safari"]');
      await page.click('#pb .chev[data-id="group:claude-code"]');
      const lines = await page.evaluate(() => {
        const left = (el) => { const r = document.createRange(); r.selectNodeContents(el); return Math.round(r.getBoundingClientRect().left * 10) / 10; };
        const names = (sel) => Array.from(document.querySelectorAll(sel)).map((t) => left(t));
        return { head: left(document.querySelector('#ph th[data-k="name"]').firstChild), chart: left(document.querySelector("#ch-cpu .nm b")),
          top: Array.from(new Set(names("#pb tr[data-id]:not(.kid) .t"))), helpers: Array.from(new Set(names('#pb tr.kid[data-id^="pid:12"] .t, #pb tr.kid[data-id="pid:611"] .t'))),
          sessions: Array.from(new Set(names("#pb tr.kid .mdot + .t"))) };
      });
      check("window " + width + ": process names start on the line of the \"Process\" header and the chart names; a helper's or session's name 18 px in",
        lines.top.length === 1 && Math.abs(lines.top[0] - lines.head) <= 0.5 && Math.abs(lines.head - lines.chart) <= 0.5 && lines.helpers.length === 1 && lines.sessions.length === 1 &&
        Math.abs(lines.helpers[0] - lines.top[0] - 18) <= 0.5 && lines.sessions[0] === lines.helpers[0], JSON.stringify(lines));
    }
    await page.setViewportSize({ width: 1280, height: 880 });
    const a11y = await page.evaluate(() => {
      const q = document.getElementById("q"), box = q.closest(".search");
      const ring0 = getComputedStyle(box).boxShadow; q.focus(); const ring1 = getComputedStyle(box).boxShadow; q.blur();
      const pressed = () => Array.from(document.querySelectorAll("#range button")).map((b) => b.getAttribute("aria-pressed")).join(",");
      const before = pressed(); window.Vitals.setRange("1h"); const after = pressed(); window.Vitals.setRange("5m");
      const sortOf = () => Array.from(document.querySelectorAll("#ph th[aria-sort]")).map((t) => t.dataset.k + " " + t.getAttribute("aria-sort")).join(",");
      const s0 = sortOf(); document.querySelector('#ph th[data-k="memBytes"]').click(); const s1 = sortOf(); document.querySelector('#ph th[data-k="memBytes"]').click();
      return { label: q.getAttribute("aria-label"), ring: ring0 !== ring1, before, after, s0, s1 };
    });
    check("window: the search field has a name and a ring while typing; the range switch and the sorted column say their state",
      a11y.label === "Search processes" && a11y.ring && a11y.before === "true,false,false" && a11y.after === "false,true,false" && a11y.s0 === "memBytes descending" && a11y.s1 === "memBytes ascending", JSON.stringify(a11y));

    /* ---------- window: type to search; Escape clears it; arrows move from the search field into the list ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    await page.click('tr[data-id="pid:640"]');
    await page.keyboard.type("safar");
    const typed = await page.evaluate(() => ({ q: document.getElementById("q").value, focus: document.activeElement.id,
      rows: Array.from(document.querySelectorAll("#pb tr[data-id]:not(.kid) .t")).map((t) => t.textContent) }));
    await page.keyboard.press("ArrowDown");
    const down = await page.evaluate(() => ({ focus: document.activeElement.id, sel: (document.querySelector("#pb tr.sel") || {}).dataset }));
    await page.keyboard.press("Escape");   // deselects
    await page.keyboard.press("Meta+f");
    await page.keyboard.press("Escape");   // clears the search
    const cleared = await page.evaluate(() => ({ q: document.getElementById("q").value, n: document.querySelectorAll("#pb tr[data-id]").length, focus: document.activeElement.id }));
    await page.keyboard.press("Meta+1");   // a shortcut is not typed into the search
    const shortcut = await page.evaluate(() => document.getElementById("q").value);
    check("window: typing a letter in the list starts a search; ↓ goes back to the list; Escape clears; ⌘ keys are not typed",
      typed.q === "safar" && typed.focus === "q" && typed.rows.join() === "Safari" && down.focus !== "q" && down.sel && down.sel.id === "group:safari" &&
      cleared.q === "" && cleared.n > 10 && cleared.focus !== "q" && shortcut === "", JSON.stringify([typed, down, cleared, shortcut]));

    /* ---------- any field may be null (DATA.md): no page throws, whatever is missing ---------- */
    // Each block missing, each field of each block null, every chart series empty (the first sample after launch),
    // no processes, and a process row with nothing but its id. Vitals.update catches a page's error and logs it,
    // so the console is what is read here.
    const holes = [];
    const blank = (f) => { const s = JSON.parse(JSON.stringify(base)); f(s); return s; };
    ["host", "memory", "strain", "cpu", "gpu", "energy", "disk", "network", "live", "long", "totals", "processes"].forEach((k) => {
      holes.push(["no " + k, blank((s) => { s[k] = null; })]);
      if (base[k] && typeof base[k] === "object" && !Array.isArray(base[k])) holes.push(["every " + k + " field null", blank((s) => { Object.keys(s[k]).forEach((f) => { s[k][f] = null; }); })]);
    });
    holes.push(["every chart series empty", blank((s) => { Object.keys(s.live).forEach((k) => { if (k !== "stepSec") s.live[k] = []; }); Object.keys(s.long).forEach((k) => { if (k !== "stepSec") s.long[k] = []; }); })]);
    holes.push(["no processes", blank((s) => { s.processes = []; s.totals = { processes: 0, threads: 0 }; })]);
    holes.push(["a process and a session with only an id, null loads", blank((s) => { s.processes.push({ id: "pid:1234" }); s.processes[1].children.push({ id: "pid:1235", kind: "session" }); s.cpu.load = [null, null, null]; })]);
    const logged = [];
    page.on("console", (m) => { if (m.type() === "error") logged.push(m.text()); });
    const broke = [];
    for (const p of ["window.html", "popover.html", "help.html"]) {
      await page.goto(url(p));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      for (const [name, s] of holes) {
        logged.length = 0; const errs = errors.length;
        for (const rg of p === "window.html" ? ["5m", "12h"] : ["5m"]) {
          await page.evaluate(([s, rg]) => { if (window.Vitals.setRange) window.Vitals.setRange(rg); window.Vitals.update(s); }, [s, rg]);
          if (p === "window.html") {   // hover, select and search with it too
            await page.evaluate(() => {
              const plot = document.querySelector("#ch-cpu .plot"), r = plot.getBoundingClientRect();
              document.getElementById("scope").dispatchEvent(new MouseEvent("mousemove", { clientX: r.left + plot.clientWidth / 2, clientY: r.top + 5, bubbles: true }));
              const tr = document.querySelector("#pb tr[data-id]"); if (tr) tr.click();
              const q = document.getElementById("q"); q.value = "a"; q.dispatchEvent(new Event("input")); q.value = ""; q.dispatchEvent(new Event("input"));
              document.getElementById("scope").dispatchEvent(new MouseEvent("mouseleave"));
              window.Vitals.setRange("5m");
            });
          }
        }
        await page.waitForTimeout(30);   // console messages arrive a moment after the call that logged them
        if (logged.length || errors.length > errs) broke.push(p + " / " + name + ": " + logged.concat(errors.slice(errs)).join(" | "));
        errors.length = errs;
      }
    }
    check("pages: no page throws when a block, a field or a chart series is missing, or there are no processes", broke.length === 0, broke.join("; "));

    /* ---------- window.html?range=12h opens on 12 hours (previews and screenshots) ---------- */
    await page.goto(url("window.html") + "&range=12h");
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const asked = await page.evaluate(() => ({ on: document.querySelector("#range button.on").dataset.r, axis: document.getElementById("axis").textContent.slice(0, 4),
      foot: document.getElementById("footR").textContent }));
    check("window: ?range=12h opens on the 12-hour charts", asked.on === "12h" && asked.axis === "12 h" && /12 hours/.test(asked.foot), JSON.stringify(asked));

    /* ---------- sample.js (the browser's fake feed) has the real feed's fields, as DATA.md lists them ---------- */
    const FEED = {
      host: "model chip pCores eCores gpuCores memBytes os uptimeSec user",
      memory: "totalBytes usedBytes appBytes wiredBytes compressedBytes cachedBytes freeBytes pressurePct level swapUsedBytes swapTotalBytes swapOutBytesSinceBoot",
      strain: "memory swap cpu gpu heat disk", cpu: "totalPct userPct systemPct idlePct cores load", gpu: "pct rendererPct tilerPct memBytes",
      energy: "batteryPct pluggedIn charging fullyCharged adapterWatts cycles healthPct minutesLeft thermal fanRPM impact watts batteryW",
      disk: "volume totalBytes usedBytes freeBytes readBps writeBps readTodayBytes writtenTodayBytes",
      network: "iface inBps outBps packetsInPs packetsOutPs inTodayBytes outTodayBytes",
      live: "stepSec pressurePct swapUsedBytes memUsedPct memStrain cpuUserPct cpuSystemPct gpuPct diskReadBps diskWriteBps netInBps netOutBps energyImpact powerW",
      long: "stepSec pressurePct swapUsedBytes memUsedPct memStrain cpuUserPct cpuSystemPct gpuPct diskReadBps diskWriteBps netInBps netOutBps energyImpact powerW",
      totals: "processes threads",
    };
    const PROC = "id pid name kind user memBytes cpuPct cpuTimeSec threads energy diskReadBps diskWriteBps netInBps netOutBps started", PROC_MAY = "model note startedBy children";
    const drift = [];
    Object.keys(FEED).forEach((k) => {
      const want = FEED[k].split(" ").sort().join(" "), got = Object.keys(base[k] || {}).sort().join(" ");
      if (want !== got) drift.push(k + ": sample has '" + got + "', DATA.md lists '" + want + "'");
    });
    const allProcs = []; (function walk(list) { (list || []).forEach((p) => { allProcs.push(p); walk(p.children); }); })(base.processes);
    allProcs.forEach((p) => {
      const keys = Object.keys(p), missing = PROC.split(" ").filter((k) => keys.indexOf(k) < 0), extra = keys.filter((k) => (PROC + " " + PROC_MAY).split(" ").indexOf(k) < 0);
      if (missing.length || extra.length) drift.push(p.name + ": missing " + missing.join(",") + " extra " + extra.join(","));
    });
    const topKeys = Object.keys(base).sort().join(" ");
    check("sample feed: every block and process row has the fields DATA.md lists, and no others",
      drift.length === 0 && topKeys === "cpu disk energy gpu host live long memory network processes strain time totals", drift.concat([topKeys]).join("; "));

    /* ---------- window: the hover time on the axis never sits on an axis label ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    const axisAt = (frac) => page.evaluate((frac) => {
      const plot = document.querySelector("#ch-cpu .plot"), r = plot.getBoundingClientRect();
      if (frac == null) document.getElementById("scope").dispatchEvent(new MouseEvent("mouseleave"));
      else document.getElementById("scope").dispatchEvent(new MouseEvent("mousemove", { clientX: r.left + frac * plot.clientWidth, clientY: r.top + 5, bubbles: true }));
      const ht = document.getElementById("htime"), hb = ht.getBoundingClientRect(), seen = (el) => getComputedStyle(el).visibility !== "hidden";
      const labs = Array.from(document.querySelectorAll("#axis span:not(.htime)"));
      return { time: ht.style.display === "none" ? null : ht.textContent, shown: labs.filter(seen).length, all: labs.length,
        hit: labs.filter((l) => { const b = l.getBoundingClientRect(); return seen(l) && b.right > hb.left && b.left < hb.right; }).map((l) => l.textContent),
        baseline: Math.abs(hb.top - labs[1].getBoundingClientRect().top) };
    }, frac);
    const axisLook = [];
    for (const f of [0.62, 0.6, 0.4, 0.2, 0.01, 0.99]) axisLook.push(await axisAt(f));
    const axisOff = await axisAt(null);
    check("window: the hover time hides the axis labels under it, sits on their line, and they all come back",
      axisLook.every((a) => a.time && a.hit.length === 0 && a.shown < a.all && a.baseline < 0.5) && axisOff.time === null && axisOff.shown === axisOff.all, JSON.stringify(axisLook.concat([axisOff])));

    /* ---------- window: ⌘⌫ in the search field deletes text, not a process; Tab stays on the Quit sheet ---------- */
    await page.goto(url("window.html"));
    await page.waitForFunction(() => window.Vitals && window.Vitals.last);
    await page.click('tr[data-id="pid:733"]');   // Messages: the user's own, so it can be quit
    await page.keyboard.press("Meta+f");
    await page.keyboard.type("mess");
    await page.keyboard.press("Meta+Backspace");
    const inField = await page.evaluate(() => ({ sheet: !document.getElementById("veil").hidden }));
    await page.keyboard.press("Escape");
    await page.keyboard.press("Meta+Backspace");   // from the list it asks
    const askedQuit = await page.evaluate(() => ({ sheet: !document.getElementById("veil").hidden, focus: document.activeElement.id }));
    const tabs = [];
    for (let i = 0; i < 3; i++) { await page.keyboard.press("Tab"); tabs.push(await page.evaluate(() => document.activeElement.id)); }
    await page.keyboard.press("Escape");
    const closed = await page.evaluate(() => document.getElementById("veil").hidden);
    check("window: ⌘⌫ in the search field never asks to quit; from the list it does, and Tab stays on the sheet's buttons",
      !inField.sheet && askedQuit.sheet && askedQuit.focus === "qYes" && tabs.join() === "qNo,qYes,qNo" && closed, JSON.stringify([inField, askedQuit, tabs, closed]));

    /* ---------- the Dock row: there only while the dock is plugged in, in the drop-down and the window ---------- */
    // Stats only, grayscale, amber only where a number is under what the hardware can do (a display under its top rate, a cable that
    // linked under 1 Gb/s), no dots or badges. States: today (no cable, own charger, 0 devices, 144 of 144 Hz), busy (3 devices, 1 Gb/s,
    // the dock charging at 90 W), look (60 of 144 Hz, 100 Mb/s). The same four as `Vitals --fake-dock` and sample.js's ?dock=.
    const DOCK = {
      today: dockOf({}),
      busy: dockOf({ ethernet: { linkUp: true, mbps: 1000, fullDuplex: true, maker: "Realtek" }, power: { source: "dock", watts: 90 }, usb: { devices: 3 } }),
      look: dockOf({ display: { name: "KG271U N3", width: 2560, height: 1440, hz: 60, maxHz: 144, onDock: true },
        ethernet: { linkUp: true, mbps: 100, fullDuplex: true, maker: "Realtek" }, usb: { devices: 1 } }),
    };
    const nb = (t) => t.replace(/\u00a0/g, " ");
    const WANT_POP = {
      today: ["KG271U N3 · 144 Hz", "No cable", "Own charger", "0 devices"], busy: ["KG271U N3 · 144 Hz", "1 Gb/s", "Charging Mac, 90 W", "3 devices"],
      look: ["KG271U N3 · 60 of 144 Hz", "100 Mb/s", "Own charger", "1 device"] };
    const WANT_WIN = {
      today: ["144 Hz|KG271U N3 · 2560×1440", "No cable|Wi-Fi is carrying traffic", "Own charger|96 W, not through the dock", "0 devices|Dock link 10 Gb/s"],
      busy: ["144 Hz|KG271U N3 · 2560×1440", "1 Gb/s|Full duplex · Realtek", "Charging Mac|90 W in", "3 devices|Dock link 10 Gb/s"],
      look: ["60 Hz of 144|KG271U N3 · 2560×1440", "100 Mb/s|Full duplex · Realtek", "Own charger|96 W, not through the dock", "1 device|Dock link 10 Gb/s"] };
    const WANT_AMBER = { today: [], busy: [], look: ["pop: · 60 of 144 Hz|100 Mb/s", "win:60|100"] };
    const withDock = (d) => { const x = JSON.parse(JSON.stringify(base)); if (d) x.dock = JSON.parse(JSON.stringify(d)); return x; };
    const dockLook = (sel) => page.evaluate((sel) => {
      const css = (v) => { const i = document.createElement("i"); i.style.color = "var(" + v + ")"; document.body.appendChild(i); const c = getComputedStyle(i).color; i.remove(); return c; };
      const warn = css("--warn"), crit = css("--crit"), root = document.querySelector(sel);
      return { hidden: root.hidden || root.getBoundingClientRect().height === 0, height: root.getBoundingClientRect().height,
        amber: Array.from(root.querySelectorAll("*")).filter((e) => getComputedStyle(e).color === warn && !e.querySelector("*")).map((e) => e.textContent),
        red: Array.from(root.querySelectorAll("*")).filter((e) => getComputedStyle(e).color === crit).length,
        marks: root.querySelectorAll("i, .mdot, .badge, svg, img, canvas").length,
        pop: Array.from(root.querySelectorAll(".ls .v")).map((e) => e.textContent),
        win: Array.from(root.querySelectorAll(".st")).map((c) => Array.from(c.querySelector(".v").children).map((e) => e.textContent).join(" ") + "|" + c.querySelector(".s").textContent),
        link: (root.querySelector("#dock-link") || root.querySelector(".nm span") || {}).textContent };
    }, sel);
    for (const scheme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: scheme });
      const at = "dock " + scheme + ": ";
      // --- drop-down ---
      await page.setViewportSize({ width: 356, height: 900 });
      await page.goto(url("popover.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      const noDock = await dockLook("#p-dock"), pageH = (await page.evaluate(() => document.body.getBoundingClientRect().height));
      check(at + "drop-down: no Dock row without a dock (the sample feed has none), and the drop-down is 601 px", noDock.hidden && pageH === 601, JSON.stringify([noDock.hidden, pageH]));
      for (const st of ["today", "busy", "look"]) {
        await page.evaluate((x) => window.Vitals.update(x), withDock(DOCK[st]));
        const d = await dockLook("#p-dock"), h = await page.evaluate(() => document.body.getBoundingClientRect().height);
        check(at + "drop-down " + st + ": the four lines say " + WANT_POP[st].join(" / "), !d.hidden && d.pop.map(nb).join(" / ") === WANT_POP[st].join(" / ") && d.link === "USB-C 10 Gb/s", JSON.stringify(d.pop));
        const wantAmber = WANT_AMBER[st].filter((x) => x.startsWith("pop:")).map((x) => x.slice(4)).join("|");
        check(at + "drop-down " + st + ": amber only where a number is under its best (" + (wantAmber || "nowhere") + "), never red, no dots or badges",
          d.amber.map(nb).join("|") === wantAmber && d.red === 0 && d.marks === 0, JSON.stringify([d.amber, d.red, d.marks]));
        check(at + "drop-down " + st + ": the panel adds the same 92 px each time", h - pageH === 92, String(h - pageH));
      }
      // it goes away again when the dock is unplugged (the next snapshot has no `dock`), and a half-empty object doesn't throw
      await page.evaluate((x) => window.Vitals.update(x), withDock(null));
      check(at + "drop-down: unplugging the dock hides the row at the next update, without a reload", (await dockLook("#p-dock")).hidden);
      await page.evaluate((x) => window.Vitals.update(x), withDock({}));
      const empty = await dockLook("#p-dock");
      check(at + "drop-down: a `dock` with no fields shows dashes, not an error", !empty.hidden && empty.pop.join("|") === "No display|–|Own charger|–", JSON.stringify(empty.pop));
      // on battery (MagSafe pulled while docked, the dock not charging the Mac) reads "On battery", never "Own charger" or "undefined"
      const onBat = JSON.parse(JSON.stringify(DOCK.today)); onBat.power = { source: "battery", watts: null };
      await page.evaluate((x) => window.Vitals.update(x), withDock(onBat));
      const bat = await dockLook("#p-dock");
      check(at + "drop-down: a dock with the Mac on battery says On battery", bat.pop[2] === "On battery" && bat.pop.join("|").indexOf("undefined") < 0 && bat.amber.length === 0, JSON.stringify(bat.pop));
      // widest values fit: the Hz part and the key always show whole, a long monitor name gives way with "…"
      for (const form of ["wide", "big"]) {
        await page.evaluate((x) => window.Vitals.update(x), withDock(WIDEST_DOCK[form]));
        const fit = await page.evaluate(() => {
          const out = [], panel = document.getElementById("p-dock").getBoundingClientRect(), r = document.createRange();
          document.querySelectorAll("#p-dock .ls > div").forEach((line) => {
            const k = line.querySelector(".k"), v = line.querySelector(".v"), say = k.textContent + " '" + v.textContent + "'";
            // element boxes, not the text's range: a name cut with "…" still has all of its text in the range
            const vb = v.getBoundingClientRect(), kb = k.getBoundingClientRect(), lb = line.getBoundingClientRect();
            if (vb.right > lb.right + 0.5 || vb.right > panel.right - 8) out.push(say + " reaches the panel's edge");
            if (vb.left - kb.right < 8) out.push(say + " is " + (vb.left - kb.right).toFixed(1) + " px from its key");
            v.querySelectorAll(":scope > :not(.n)").forEach((x) => {
              if (x.scrollWidth > x.clientWidth || x.getBoundingClientRect().right > vb.right + 0.5) out.push(say + ": '" + x.textContent + "' is cut off");
            });
          });
          const n = document.querySelector("#p-dock .v .n");
          return { out, nameCut: n && n.scrollWidth > n.clientWidth, name: n && n.textContent, height: panel.height, lines: Array.from(document.querySelectorAll("#p-dock .ls .v")).map((e) => e.textContent.replace(/\u00a0/g, " ")) };
        });
        check(at + "drop-down " + form + ": the widest values fit, keep 8 px from their keys" + (form === "big" ? " and the long name ends in …" : ""),
          fit.out.length === 0 && (form === "wide" || fit.nameCut === true), JSON.stringify(fit));
        if (form === "big") check(at + "drop-down big: the widest lines read as they should", fit.lines.join(" / ") === "Dell UltraSharp U4025QW Curved Thunderbolt Hub Monitor · 120 of 240 Hz / 2.5 Gb/s / Charging Mac, 240 W / 127 devices", fit.lines.join(" / "));
      }
      // --- window ---
      await page.setViewportSize({ width: 1280, height: 880 });
      await page.goto(url("window.html"));
      await page.waitForFunction(() => window.Vitals && window.Vitals.last);
      check(at + "window: no Dock row without a dock", (await dockLook("#dock")).hidden);
      for (const st of ["today", "busy", "look"]) {
        await page.evaluate((x) => window.Vitals.update(x), withDock(DOCK[st]));
        const d = await dockLook("#dock"), wantAmber = WANT_AMBER[st].filter((x) => x.startsWith("win:")).map((x) => x.slice(4)).join("|");
        check(at + "window " + st + ": the four stats say " + WANT_WIN[st].map((x) => x.split("|")[0]).join(" / "), !d.hidden && d.win.join(" // ") === WANT_WIN[st].join(" // ") && d.link === "Anker · USB-C 10 Gb/s", JSON.stringify([d.win, d.link]));
        check(at + "window " + st + ": amber only on the number that is under its best (" + (wantAmber || "nowhere") + "), never red, no dots or badges",
          d.amber.join("|") === wantAmber && d.red === 0 && d.marks === 0, JSON.stringify([d.amber, d.red, d.marks]));
        const p = await dockProblems(false);
        check(at + "window " + st + ": nothing is cut off or crowded", p.length === 0, p.join("; "));
      }
      // the Dock row sits under Energy, inside the same block, with the charts' own rows in the order they had
      const order = await page.evaluate(() => Array.from(document.querySelectorAll("#scope > .ch, #scope > .dk")).map((x) => x.id.replace("ch-", "")).join(","));
      check(at + "window: the Dock row is under Energy, after the six chart rows", order === "cpu,gpu,mem,disk,net,energy,dock", order);
      await page.evaluate((x) => window.Vitals.update(x), withDock(onBat));
      const winBat = await dockLook("#dock");
      check(at + "window: a dock with the Mac on battery says On battery", winBat.win[2] && winBat.win[2].indexOf("On battery") === 0 && winBat.win.join("|").indexOf("undefined") < 0 && winBat.amber.length === 0, JSON.stringify(winBat.win));
      await page.evaluate((x) => window.Vitals.update(x), withDock(null));
      check(at + "window: unplugging the dock hides the row at the next update", (await dockLook("#dock")).hidden);
      // the row on the sample feed itself: ?dock=today / busy / look is the same object as the states above
      const feeds = {};
      for (const st of ["none", "today", "busy", "look"]) {
        await page.goto(url("window.html") + "&dock=" + st);
        await page.waitForFunction(() => window.Vitals && window.Vitals.last);
        feeds[st] = await page.evaluate(() => window.VitalsSample.snapshot.dock || null);
      }
      check(at + "sample feed: ?dock= gives no dock, and the three states the pages are checked with",
        feeds.none === null && JSON.stringify(feeds.today) === JSON.stringify(DOCK.today) && JSON.stringify(feeds.busy) === JSON.stringify(DOCK.busy) && JSON.stringify(feeds.look) === JSON.stringify(DOCK.look), JSON.stringify(feeds));
    }
    await page.emulateMedia({ colorScheme: null });
    await page.setViewportSize({ width: 1280, height: 880 });

    /* ---------- every page still loads cleanly with the sample feed ---------- */
    for (const p of ["window.html", "popover.html", "help.html"]) {
      await page.goto(url(p));
      await page.waitForTimeout(150);
    }
    check("pages: no script errors", errors.length === 0, errors.join(" | "));
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "test-pages: all passed" : "test-pages: " + failures + " failed");
  process.exit(failures === 0 ? 0 : 1);
})().catch((e) => { console.error(e); process.exit(1); });
