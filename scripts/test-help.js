#!/usr/bin/env node
/* Help page checks in headless Chromium with fake snapshots (no app, no window on screen):
     node scripts/test-help.js
   Needs Playwright (local or global npm install) and its Chromium. Prints PASS / FAIL per check; exit 1 on any FAIL.
   What it guards: no script errors (light and dark); every sidebar and in-page link lands on a real section; every
   section id the Swift code or the pages can ask for exists; the "Yours:" values fill in from the sample feed and read
   "–" (never undefined / NaN / null) when a field is missing; the "On your menu bar now" card follows the feed's
   strain block; nothing runs off the side at the Help window's real width and at its minimum; both menu bar pictures
   load and are the size the cut-outs are measured for. */
"use strict";
const fs = require("fs");
const path = require("path");

function loadPlaywright() {
  try { return require("playwright"); } catch (e) { /* fall back to a global install */ }
  const root = require("child_process").execSync("npm root -g").toString().trim();
  return require(path.join(root, "playwright"));
}

const ROOT = path.resolve(__dirname, "..");
const RES = path.join(ROOT, "Resources");
const url = (q) => "file://" + path.join(RES, "help.html") + "?still" + (q || "");
let failures = 0;
function check(name, ok, detail) {
  if (!ok) failures++;
  console.log((ok ? "PASS" : "FAIL") + "  " + name + (ok ? "" : "  (" + detail + ")"));
}

/* ---------- what the code can ask Help for, read from the code itself ---------- */
function read(p) { try { return fs.readFileSync(p, "utf8"); } catch (e) { return ""; } }
const swiftDir = path.join(ROOT, "Sources", "Vitals");
const swift = fs.readdirSync(swiftDir).filter((f) => f.endsWith(".swift")).map((f) => read(path.join(swiftDir, f))).join("\n");
const pages = ["window.html", "popover.html", "app.js"].map((f) => read(path.join(RES, f))).join("\n");
// The Help window size: AppDelegate.openHelp makes it 760 wide (contentRect) with a 520 minimum (minSize).
const helpSrc = (/func openHelp[\s\S]*?\n {4}}/.exec(swift) || [""])[0];
const winW = +((/contentRect: NSRect\(x: 0, y: 0, width: (\d+), height: (\d+)\)/.exec(helpSrc) || [])[1] || 0);
const winH = +((/contentRect: NSRect\(x: 0, y: 0, width: (\d+), height: (\d+)\)/.exec(helpSrc) || [])[2] || 0);
const minW = +((/minSize = NSSize\(width: (\d+), height: (\d+)\)/.exec(helpSrc) || [])[1] || 0);
const minH = +((/minSize = NSSize\(width: (\d+), height: (\d+)\)/.exec(helpSrc) || [])[2] || 0);
const asked = new Set();
for (const re of [/openHelp\(section:\s*"([^"]+)"/g, /scrollHelp\(to:\s*"([^"]+)"/g, /data-section="([^"]+)"/g,
  /help\.html#([A-Za-z0-9_-]+)/g, /openHelp["']\s*,\s*\{\s*section:\s*["']([^"']+)/g]) {
  let m; const src = swift + "\n" + pages;
  while ((m = re.exec(src))) asked.add(m[1]);
}
// The ids Help has always had, plus the ones added in the 2026-12 revamp: a link from outside may use any of them.
const KEEP = ["icon", "menu", "window", "procs", "numbers", "tight", "keys", "menus", "about"];

/* ---------- feeds ---------- */
function deepNull(v) {   // every value the feed could leave out, left out: numbers, strings and flags null
  if (Array.isArray(v)) return v.map(deepNull);
  if (v && typeof v === "object") { const o = {}; for (const k of Object.keys(v)) o[k] = deepNull(v[k]); return o; }
  return null;
}
const BAD = /undefined|NaN|null|Infinity|\[object/;

(async () => {
  const { chromium } = loadPlaywright();
  const browser = await chromium.launch({ headless: true });
  try {
    check("the Help window's size is found in AppDelegate.openHelp", winW > 0 && minW > 0 && minW < winW, `width ${winW}, min ${minW}`);

    for (const scheme of ["light", "dark"]) {
      const at = scheme + ": ";
      const page = await browser.newPage({ viewport: { width: winW || 760, height: winH || 860 }, colorScheme: scheme });
      const errors = [];
      page.on("pageerror", (e) => errors.push(String(e)));
      page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
      await page.goto(url());
      await page.waitForFunction(() => window.Vitals && window.Vitals.last && window.VitalsSample);
      await page.waitForTimeout(150);

      /* links and sections */
      const nav = await page.evaluate(() => {
        const ids = (sel) => [...document.querySelectorAll(sel)].map((a) => a.dataset.to);
        const side = ids(".side a[data-to]"), inPage = ids("main a[data-to]");
        const h2 = [...document.querySelectorAll("main h2[id]")].map((h) => h.id);
        const all = [...document.querySelectorAll("[id]")].map((e) => e.id);
        const dup = all.filter((id, i) => all.indexOf(id) !== i);
        return { side, inPage, h2, all, dup, hrefOk: [...document.querySelectorAll(".side a")].every((a) => a.getAttribute("href") === "#" + a.dataset.to) };
      });
      check(at + "every sidebar link has its section, in the page's order", nav.side.length > 0 && nav.side.join() === nav.h2.join(), "sidebar " + nav.side.join() + " / sections " + nav.h2.join());
      check(at + "sidebar links are real links (keyboard reachable) to their sections", nav.hrefOk, "a sidebar link's href is not #its-section");
      check(at + "every in-page link lands on something", nav.inPage.every((id) => nav.all.includes(id)), nav.inPage.filter((id) => !nav.all.includes(id)).join());
      check(at + "no id is used twice", nav.dup.length === 0, nav.dup.join());
      const missing = [...asked, ...KEEP].filter((id) => !nav.all.includes(id));
      check(at + "every section the code or the pages can ask for exists (" + [...asked].length + " asked in code, " + KEEP.length + " kept)", missing.length === 0, "missing: " + missing.join());

      // a jump the way Swift does it (Vitals.scrollTo) brings the section into view and marks it in the sidebar
      const jumps = await page.evaluate(async (ids) => {
        const main = document.getElementById("main"), out = [];
        main.style.scrollBehavior = "auto";
        for (const id of ids) {
          if (!document.getElementById(id)) continue;   // a missing id fails the check above
          Vitals.scrollTo(id);
          await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
          const el = document.getElementById(id), top = el.getBoundingClientRect().top - main.getBoundingClientRect().top;
          const atEnd = main.scrollTop + main.clientHeight >= main.scrollHeight - 2;
          const on = (document.querySelector(".side a.on") || {}).dataset;
          const sec = el.closest("section").querySelector("h2[id]").id;
          out.push({ id, ok: (top >= -2 && top < 60) || (atEnd && top >= 0 && top < main.clientHeight), marked: on && on.to === sec, top: Math.round(top) });
        }
        main.scrollTop = 0;
        main.style.scrollBehavior = "";
        return out;
      }, [...new Set([...nav.h2, ...asked])]);
      check(at + "Vitals.scrollTo(section) shows each section and marks it in the sidebar", jumps.every((j) => j.ok && j.marked), JSON.stringify(jumps.filter((j) => !j.ok || !j.marked)));

      /* the "Yours:" values with the sample feed */
      const yours = () => page.evaluate(() => [...document.querySelectorAll("[data-y]")].map((b) => [b.dataset.y, b.textContent]));
      const full = await yours();
      check(at + "the sample feed fills every \"Yours\" value (" + full.length + ")", full.length >= 25 && full.every(([, v]) => v && v !== "–" && !/–/.test(v) && !BAD.test(v)),
        JSON.stringify(full.filter(([, v]) => !v || /–/.test(v) || BAD.test(v))));
      const known = await page.evaluate(() => ({
        cpu: document.querySelector('[data-y="cpuTotal"]').textContent, mem: document.querySelector('[data-y="memUsed"]').textContent,
        pressure: document.querySelector('[data-y="pressure"]').textContent, disk: document.querySelector('[data-y="diskSpace"]').textContent,
        power: document.querySelector('[data-y="power"]').textContent, fan: document.querySelector('[data-y="fan"]').textContent,
        top: document.querySelector('[data-y="topEnergy"]').textContent, mac: document.getElementById("aboutMac").textContent,
        steps: document.getElementById("steps").textContent
      }));
      check(at + "values read as the sample's numbers", known.cpu === "34%" && known.mem === "92% · 16.6 of 18 GB" && known.pressure === "78%, strained" &&
        known.disk === "94.3 GB free (19%) of 494.4 GB" && known.power === "14.2 W" && known.fan === "Off" && known.top === "Claude's sandbox, 38.2" &&
        known.mac === "This Mac: MacBook Pro, Apple M3 Pro, 18 GB memory, 11-core CPU, 14-core GPU, macOS 26.0", JSON.stringify(known));
      check(at + "\"When memory is tight\" is built from what runs", /Quit Claude/.test(known.steps) && /You have 8/.test(known.steps) && /Safari/.test(known.steps) && /8 days 4 hours/.test(known.steps), known.steps);
      const sev = await page.evaluate(() => [...document.querySelectorAll(".term[data-sev]")].map((t) => [t.dataset.sev, t.className.replace(/^term ?/, "")]));
      check(at + "the sample's strained memory colors its two rows, nothing else", JSON.stringify(sev) === JSON.stringify([["memory", "sev-warn"], ["memory", "sev-warn"], ["swap", ""], ["disk", ""], ["heat", ""]]), JSON.stringify(sev));
      const sev2 = await page.evaluate((s) => {
        s = JSON.parse(JSON.stringify(s)); s.strain = { memory: "ok", swap: "crit", cpu: "warn", gpu: "warn", heat: "warn", disk: "crit" };
        window.Vitals.update(s);
        return [...document.querySelectorAll(".term[data-sev]")].map((t) => [t.dataset.sev, t.className.replace(/^term ?/, "")]);
      }, await page.evaluate(() => window.VitalsSample.snapshot));
      check(at + "swap, disk and heat rows take their own area's color from the feed", JSON.stringify(sev2) === JSON.stringify([["memory", ""], ["memory", ""], ["swap", "sev-crit"], ["disk", "sev-crit"], ["heat", "sev-warn"]]), JSON.stringify(sev2));

      /* the Dock row's words in "What the numbers mean": "Not plugged in" without a dock, the row's own words with one */
      const dockYours = async (dock) => {
        const s = JSON.parse(JSON.stringify(await page.evaluate(() => window.VitalsSample.snapshot)));
        if (dock) s.dock = dock;
        await page.evaluate((s) => window.Vitals.update(s), s);
        return page.evaluate(() => ["dockLink", "dockDisplay", "dockEthernet", "dockPower", "dockUsb"].map((k) => document.querySelector('[data-y="' + k + '"]').textContent).join(" / "));
      };
      const dk = { vendor: "Anker", linkGbps: 10, display: { name: "KG271U N3", width: 2560, height: 1440, hz: 60, maxHz: 144, onDock: true },
        ethernet: { linkUp: true, mbps: 1000, fullDuplex: true, maker: "Realtek" }, power: { source: "dock", watts: 90 }, usb: { devices: 3 } };
      const dockWords = [await dockYours(null), await dockYours(dk), await dockYours({ ...dk, display: null, ethernet: { linkUp: false, mbps: null, fullDuplex: null, maker: "Realtek" }, power: { source: "own", watts: null }, usb: { devices: 1 } })];
      check(at + "Help's Dock values read \"Not plugged in\", then the row's own words (60 of 144 Hz, 1 Gb/s, Charging Mac, 90 W, 3 devices), then No display / No cable / Own charger / 1 device",
        dockWords[0] === "Not plugged in / Not plugged in / Not plugged in / Not plugged in / Not plugged in" &&
        dockWords[1] === "USB-C 10 Gb/s / KG271U N3 · 60 of 144 Hz / 1 Gb/s / Charging Mac, 90 W / 3 devices" &&
        dockWords[2] === "USB-C 10 Gb/s / No display / No cable / Own charger / 1 device", JSON.stringify(dockWords));
      await page.evaluate((s) => window.Vitals.update(s), await page.evaluate(() => window.VitalsSample.snapshot));

      /* missing fields: "–", never undefined / NaN / null */
      const base = await page.evaluate(() => window.VitalsSample.snapshot);
      const feeds = { "an empty snapshot": {}, "every field null": deepNull(base) };
      for (const k of Object.keys(base)) { const s = JSON.parse(JSON.stringify(base)); delete s[k]; feeds["no " + k] = s; }
      const s2 = JSON.parse(JSON.stringify(base)); s2.cpu.cores = null; s2.cpu.load = [5.2, null]; s2.host.eCores = undefined; s2.memory.swapTotalBytes = null;
      s2.energy.pluggedIn = false; s2.energy.minutesLeft = null; s2.processes[0].memBytes = null; s2.processes[1].children.forEach((k) => { k.memBytes = null; });
      feeds["some fields null"] = s2;
      for (const [name, feed] of Object.entries(feeds)) {
        await page.evaluate((s) => window.Vitals.update(s), feed);
        const r = await page.evaluate(() => ({
          y: [...document.querySelectorAll("[data-y]")].map((b) => [b.dataset.y, b.textContent]),
          text: document.getElementById("main").innerText
        }));
        const bad = r.y.filter(([, v]) => !v || BAD.test(v));
        const allDash = r.y.every(([, v]) => v === "–");
        const okText = !BAD.test(r.text);
        if (name === "an empty snapshot" || name === "every field null") {
          check(at + name + ": every \"Yours\" value reads \"–\"", allDash && okText, JSON.stringify(r.y.filter(([, v]) => v !== "–")) + (okText ? "" : " page text: " + (BAD.exec(r.text) || [])[0]));
        } else {
          check(at + name + ": no value reads undefined, NaN or null", bad.length === 0 && okText, JSON.stringify(bad) + (okText ? "" : " page text has " + (BAD.exec(r.text) || [])[0]));
        }
      }
      const partial = await page.evaluate(() => ({
        load: document.querySelector('[data-y="load"]').textContent, swap: document.querySelector('[data-y="swap"]').textContent,
        tb: document.querySelector('[data-y="toBattery"]').textContent, cores: document.querySelector('[data-y="cores"]').textContent
      }));
      check(at + "a value with one part missing shows \"–\" for that part", partial.load === "5.2 · –" && partial.swap === "6.02 of – GB" &&
        partial.tb === "none, on battery" && partial.cores === "5 P + – E cores", JSON.stringify(partial));

      /* the menu bar card that is showing now */
      const nowFor = async (strain) => {
        const s = JSON.parse(JSON.stringify(base));
        if (strain === undefined) delete s.strain; else s.strain = strain;
        await page.evaluate((s) => window.Vitals.update(s), s);
        return page.evaluate(() => [...document.querySelectorAll(".state.on")].map((e) => e.dataset.state).join(","));
      };
      const ok = { memory: "ok", swap: "ok", cpu: "ok", gpu: "ok", heat: "ok", disk: "ok" };
      const cases = [
        [ok, "calm"], [{ ...ok, memory: "warn" }, "ram-warn"], [{ ...ok, memory: "crit", cpu: "warn" }, "ram-crit,busy"], [{ ...ok, gpu: "warn" }, "busy"],
        [{ ...ok, heat: "warn", memory: "warn" }, "hot"], [{ ...ok, heat: "crit", disk: "warn" }, "hot"], [{ ...ok, heat: "warn", disk: "crit" }, "disk-full"],
        [{ ...ok, disk: "warn" }, "disk-low"], [{ ...ok, disk: "crit" }, "disk-full"], [{ ...ok, heat: "warn", disk: "warn" }, "hot"], [undefined, ""]
      ];
      const got = [];
      for (const [st, want] of cases) got.push([JSON.stringify(st), want, await nowFor(st)]);
      check(at + "\"On your menu bar now\" marks the card the menu bar shows (heat wins a tie; nothing without a verdict)",
        got.every(([, w, g]) => w === g), JSON.stringify(got.filter(([, w, g]) => w !== g)));
      const badge = await page.evaluate(() => [...document.querySelectorAll(".state")].map((e) => getComputedStyle(e.querySelector(".now")).display !== "none" === e.classList.contains("on")).every(Boolean));
      check(at + "only a marked card shows its badge", badge, "a badge shows on an unmarked card or hides on a marked one");
      await page.evaluate((s) => window.Vitals.update(s), base);

      /* the menu bar pictures */
      const pics = await page.evaluate(() => {
        const imgs = [...document.querySelectorAll(".mb img")];
        const files = {};
        imgs.forEach((i) => { const f = i.getAttribute("src"); files[f] = files[f] || { n: 0, ok: true, w: i.naturalWidth, h: i.naturalHeight }; files[f].n++; files[f].ok = files[f].ok && i.complete && i.naturalWidth > 0; });
        const shown = [...document.querySelectorAll(".mb")].map((mb) => {
          const vis = [...mb.querySelectorAll("img")].filter((i) => getComputedStyle(i).display !== "none");
          const r = mb.getBoundingClientRect(), ir = vis[0] && vis[0].getBoundingClientRect();
          return { n: vis.length, cls: vis[0] && vis[0].className, covers: !!ir && ir.left <= r.left && ir.right >= r.right && ir.top <= r.top && ir.bottom >= r.bottom, i: mb.style.getPropertyValue("--i") };
        });
        return { files, shown };
      });
      const want = scheme === "dark" ? "dk" : "lt";
      check(at + "both menu bar pictures load", ["menubar-states-light.png", "menubar-states-dark.png"].every((f) => pics.files[f] && pics.files[f].ok), JSON.stringify(pics.files));
      check(at + "the pictures are 2208 x 198 px (9 states at 3x, what the cut-outs are measured for)",
        Object.values(pics.files).every((f) => f.w === 2208 && f.h === 198), JSON.stringify(pics.files));
      check(at + "each state shows one cut-out, from the " + scheme + " picture, filling its frame",
        pics.shown.length === 9 && pics.shown.every((s) => s.n === 1 && s.cls === want && s.covers) && pics.shown.map((s) => s.i).join() === "0,1,2,3,4,5,6,7,8" && pics.files["menubar-states-light.png"].n === 9,
        JSON.stringify(pics.shown));

      /* nothing runs off the side, at the real width and the minimum, with very long values */
      const huge = JSON.parse(JSON.stringify(base));
      huge.host.model = "MacBookProWithAVeryLongModelNameThatHasNoSpacesAtAll"; huge.host.os = "macOS 26.0 (25A5316i)";
      huge.processes.push({ id: "pid:9", pid: 9, name: "com.apple.WebKit.WebContent.xpc.AVeryLongProcessNameWithNoSpaces", kind: "process", user: "vinnie", memBytes: 1e9, energy: 999.9, children: [] });
      huge.memory.totalBytes = 128 * 1073741824; huge.memory.usedBytes = 127.9 * 1073741824; huge.memory.swapUsedBytes = 116.47 * 1073741824; huge.memory.swapTotalBytes = 117 * 1073741824;
      huge.disk.totalBytes = 7.92e12; huge.disk.freeBytes = 1.82e12; huge.disk.readTodayBytes = 12.3e12; huge.network.packetsInPs = 1234567; huge.totals = { processes: 123456, threads: 9876543 };
      for (const [w, h, what] of [[winW || 760, winH || 860, "the window's width"], [minW || 520, minH || 480, "the minimum width"]]) {
        await page.setViewportSize({ width: w, height: h });
        for (const [fname, feed] of [["the sample", base], ["very long values", huge]]) {
          await page.evaluate((s) => window.Vitals.update(s), feed);
          await page.waitForTimeout(50);
          const fit = await page.evaluate(() => {
            const main = document.getElementById("main"), side = document.getElementById("side");
            const mr = main.getBoundingClientRect(), cs = getComputedStyle(main);
            const right = mr.right - parseFloat(cs.paddingRight) + 1, left = mr.left + parseFloat(cs.paddingLeft) - 1;
            const out = [...main.querySelectorAll("*")].filter((e) => {
              if (!e.getClientRects().length || e.closest(".mb")) return false;   // the cut-outs' pictures are meant to be clipped
              const r = e.getBoundingClientRect();
              return r.width > 0 && (r.right > right || r.left < left);
            }).map((e) => (e.className || e.tagName) + ":" + (e.textContent || "").slice(0, 30));
            return {
              page: document.scrollingElement.scrollWidth <= innerWidth, main: main.scrollWidth <= main.clientWidth,
              side: side.scrollWidth <= side.clientWidth, out: out.slice(0, 6), n: out.length
            };
          });
          check(at + "at " + w + " px (" + what + "), " + fname + ": nothing runs off the side", fit.page && fit.main && fit.side && fit.n === 0, JSON.stringify(fit));
        }
      }
      await page.setViewportSize({ width: winW || 760, height: winH || 860 });
      await page.evaluate((s) => window.Vitals.update(s), base);

      /* words */
      const words = await page.evaluate(() => document.body.innerText);
      check(at + "no em-dashes in Help's text", !/—/.test(words), (words.match(/.{0,30}—.{0,30}/) || [""])[0]);

      check(at + "no script errors", errors.length === 0, errors.join(" | "));
      await page.close();
    }

    /* the sample's own low-disk states pick the DISK LOW / DISK FULL card */
    const p2 = await browser.newPage({ viewport: { width: winW || 760, height: winH || 860 } });
    const errs2 = []; p2.on("pageerror", (e) => errs2.push(String(e)));
    const low = {};
    for (const q of ["warn", "crit"]) {
      await p2.goto(url("&disk=" + q));
      await p2.waitForFunction(() => window.Vitals && window.Vitals.last);
      low[q] = await p2.evaluate(() => [[...document.querySelectorAll(".state.on")].map((e) => e.dataset.state).join(","),
        document.querySelector('.term[data-sev="disk"]').className]);
    }
    check("sample ?disk=warn / ?disk=crit: DISK LOW / DISK FULL marked, the disk row amber / red",
      low.warn[0] === "disk-low" && /sev-warn/.test(low.warn[1]) && low.crit[0] === "disk-full" && /sev-crit/.test(low.crit[1]) && errs2.length === 0, JSON.stringify(low) + errs2.join(" | "));
    await p2.close();
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "test-help: all passed" : "test-help: " + failures + " failed");
  process.exit(failures === 0 ? 0 : 1);
})().catch((e) => { console.error(e); process.exit(1); });
