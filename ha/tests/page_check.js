// Runs the picks page (ha/custom_components/nevermore_picks/www/picks.js) in jsdom - no browser, no Home Assistant -
// against a stand-in hass whose websocket answers are fixtures here, the way the panel loads it, and fails when
// anything errors, when the page does not show the file's sources and groups, or when a tick, a rename, a move and
// Save to GitHub do not reach the house as the TV's rules say. tools\deploy_ha.py runs this before writing anything.
//
//   npm install --prefix Z:\Personal\NevermoreIPTV\ha\tests        once (jsdom)
//   node Z:\Personal\NevermoreIPTV\ha\tests\page_check.js
const path = require("path");
const fs = require("fs");
const { JSDOM, VirtualConsole } = require("jsdom");

const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const JS = path.join(__dirname, "..", "custom_components", "nevermore_picks", "www", "picks.js");

const picks = {
  sources: [{ id: "s1", kind: "xtream", name: "Provider" }, { id: "s2", kind: "m3u", name: "Free" }],
  selections: {
    s1: { groups: { "5": true }, channels: { "102": { on: false } }, group_order: [], channel_order: [], group_names: {} },
    s2: { groups: {}, channels: { "uk/bbc-one": { on: true, name: "BBC 1" } }, group_order: [], channel_order: [], group_names: {} },
  },
  group_order: ["s1:5"],
  epg: ["UK", "NO"],
};
const guideFiles = [{ code: "UK", name: "UK" }, { code: "NO", name: "Norway" }, { code: "SE", name: "Sweden" }, { code: "DK", name: "Denmark" }, { code: "FI", name: "Finland" }];
const lists = {
  s1: { read: "2026-12-06T18:00:00Z", skipped: 0,
    groups: [{ id: "5", name: "Sport", order: 0 }, { id: "6", name: "News", order: 1 }],
    channels: [{ key: "101", name: "Sky Sports F1", group: "5", order: 0 }, { key: "102", name: "Sky Sports Golf", group: "5", order: 1 },
               { key: "103", name: "Sky News", group: "6", order: 2 }] },
  s2: { read: "2026-12-06T18:00:00Z", skipped: 1,
    groups: [{ id: "UK", name: "UK", order: 0 }],
    channels: [{ key: "uk/bbc-one", name: "BBC One Ⓖ", group: "UK", order: 0 }, { key: "uk/bbc-two", name: "BBC Two", group: "UK", order: 1 }] },
};

(async () => {
  const errors = [];
  const sent = [];
  const vc = new VirtualConsole();
  vc.on("jsdomError", (e) => errors.push(`jsdom: ${e.message}`));
  vc.on("error", (...a) => errors.push(`console.error: ${a.join(" ")}`));
  const dom = new JSDOM("<!doctype html><html><body></body></html>", { runScripts: "outside-only", virtualConsole: vc });
  const { window } = dom;
  window.confirm = () => true;
  window.eval(fs.readFileSync(JS, "utf8"));
  const hass = {
    callWS: async (msg) => {
      sent.push(msg);
      if (msg.type === "nevermore_picks/get" || msg.type === "nevermore_picks/load") {
        return { setup: { repo: "o/r", path: "nevermore-picks.json", label: "o/r/nevermore-picks.json" }, file: { sha: "s0", at: "2026-12-06T18:00:00Z" }, guide_files: guideFiles, picks: JSON.parse(JSON.stringify(picks)), lists: {} };
      }
      if (msg.type === "nevermore_picks/list") return lists[msg.source];
      if (msg.type === "nevermore_picks/save") return { sha: "s1", at: "2026-12-06T18:05:00Z", epg: ["UK", "NO", "SE", "FI"] };
      throw new Error("unexpected " + msg.type);
    },
  };
  const el = window.document.createElement("nevermore-picks");
  window.document.body.appendChild(el);
  el.hass = hass;
  await wait(200);
  const root = el.shadowRoot;
  const text = () => root.textContent.replace(/\s+/g, " ");
  const fail = (what) => errors.push(what);
  const expect = (cond, what) => { if (!cond) fail(what); };

  expect(text().includes("o/r/nevermore-picks.json"), "the file's label is not shown");
  expect(text().includes("Provider") && text().includes("Free"), "the sources are not shown");
  expect(text().includes("Sport") && text().includes("News") && text().includes("UK"), "the groups are not shown");
  expect(text().includes("2 groups, 3 channels"), "the provider's counts are not shown: " + text().slice(0, 300));
  expect(text().includes("1 group ticked, 1 channel showing"), "the provider's ticked counts are wrong: " + text().slice(0, 400));
  // the guide order (the second section; Guide files is the first): Sport (ticked, with a channel showing) and UK (one
  // channel on by itself) are categories
  const cats = [...root.querySelectorAll("section")][1].textContent;
  expect(cats.includes("Sport") && cats.includes("UK") && !cats.includes("News"), "the guide order rows are wrong: " + cats.replace(/\s+/g, " "));
  expect(root.querySelector('button[data-a="save"]').disabled, "Save is not disabled before an edit");

  // tick News on the provider
  const news = root.querySelector('input[data-f="group"][data-s="s1"][data-g="6"]');
  expect(news && !news.checked, "the News group's tick is wrong");
  news.checked = true;
  news.dispatchEvent(new window.Event("change", { bubbles: true }));
  await wait(20);
  expect(text().includes("2 groups ticked, 2 channels showing"), "ticking a group did not count: " + text().slice(0, 400));
  expect(!root.querySelector('button[data-a="save"]').disabled, "Save is still disabled after an edit");

  // the guide files: UK and Norway ticked from the file; tick Finland
  expect(text().includes("Guide files") && text().includes("Finland"), "the guide files are not shown");
  const fi = root.querySelector('input[data-f="epg"][data-c="FI"]');
  expect(fi && !fi.checked && root.querySelector('input[data-f="epg"][data-c="NO"]').checked, "the guide files' ticks are wrong");
  fi.checked = true;
  fi.dispatchEvent(new window.Event("change", { bubbles: true }));
  await wait(20);
  expect(root.querySelector('input[data-f="epg"][data-c="FI"]').checked, "Finland did not stay ticked");

  // open Sport, set Golf back to "as the group", rename F1, move Golf up
  root.querySelector('button[data-a="open"][data-s="s1"][data-g="5"]').click();
  await wait(20);
  const golf = root.querySelector('select[data-f="ch"][data-k="102"]');
  expect(golf && golf.value === "off", "Golf is not shown as off");
  golf.value = "";
  golf.dispatchEvent(new window.Event("change", { bubbles: true }));
  await wait(20);
  const f1 = root.querySelector('input[data-f="cname"][data-k="101"]');
  f1.value = "  F1 live ";
  f1.dispatchEvent(new window.Event("change", { bubbles: true }));
  await wait(20);
  root.querySelector('button[data-a="cup"][data-k="102"]').click();
  await wait(20);
  const order = [...root.querySelectorAll('.channels select[data-f="ch"]')].map((s) => s.dataset.k);
  expect(order.join(",") === "102,101", "Golf did not move up: " + order.join(","));
  // move News above Sport, and the guide's UK category above Sport
  root.querySelector('button[data-a="gup"][data-s="s1"][data-g="6"]').click();
  await wait(20);
  const groups = [...root.querySelectorAll('input[data-f="group"][data-s="s1"]')].map((i) => i.dataset.g);
  expect(groups.join(",") === "6,5", "News did not move up: " + groups.join(","));
  // the guide's rows follow the TV's rule: the placed category (Sport) first, then the rest in source order (News, UK)
  const catNames = () => [...[...root.querySelectorAll("section")][1].querySelectorAll(".row")].map((r) => r.querySelector(".name").textContent);
  expect(catNames().join(",") === "Sport,News,UK", "the guide rows before the move are wrong: " + catNames().join(","));
  const moveUp = async (name) => {
    const rows = [...[...root.querySelectorAll("section")][1].querySelectorAll(".row")];
    rows.find((r) => r.querySelector(".name").textContent === name).querySelector('button[data-a="catup"]').click();
    await wait(20);
  };
  await moveUp("UK");
  expect(catNames().join(",") === "Sport,UK,News", "UK did not move above News: " + catNames().join(","));
  await moveUp("UK");
  expect(catNames().join(",") === "UK,Sport,News", "UK did not move to the top: " + catNames().join(","));

  // search on the playlist
  const q = root.querySelector('input[data-f="query"][data-s="s2"]');
  q.value = "bbc";
  q.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
  await wait(20);
  expect(text().includes("Channels found (2"), "the search did not find the BBC channels: " + text().slice(-400));

  root.querySelector('button[data-a="save"]').click();
  await wait(50);
  const save = sent.find((m) => m.type === "nevermore_picks/save");
  expect(!!save, "nothing was saved");
  if (save) {
    expect(save.sha === "s0", "the save does not name the loaded sha");
    const s1 = save.selections.s1;
    expect(JSON.stringify(s1.groups) === JSON.stringify({ "5": true, "6": true }), "the groups saved are wrong: " + JSON.stringify(s1.groups));
    expect(!("102" in s1.channels), "Golf should follow its group again: " + JSON.stringify(s1.channels));
    expect(s1.channels["101"] && s1.channels["101"].name === "F1 live", "the rename was not saved: " + JSON.stringify(s1.channels));
    expect(JSON.stringify(s1.channel_order) === JSON.stringify(["102", "101"]), "the channel order saved is wrong: " + JSON.stringify(s1.channel_order));
    expect(JSON.stringify(s1.group_order) === JSON.stringify(["6", "5"]), "the group order saved is wrong: " + JSON.stringify(s1.group_order));
    expect(JSON.stringify(save.group_order) === JSON.stringify(["s2:UK", "s1:5", "s1:6"]), "the guide order saved is wrong: " + JSON.stringify(save.group_order));
    expect(JSON.stringify(save.epg) === JSON.stringify(["UK", "NO", "FI"]), "the guide files saved are wrong: " + JSON.stringify(save.epg));
    expect(JSON.stringify(save.selections.s2.channels) === JSON.stringify({ "uk/bbc-one": { on: true, name: "BBC 1" } }), "the playlist's picks changed: " + JSON.stringify(save.selections.s2));
  }
  expect(text().includes("Saved to GitHub"), "the save was not announced: " + text().slice(0, 200));
  // the house added Sweden for the channels showing: the page says so and ticks it
  expect(text().includes("Guide files added for the channels showing: Sweden"), "the added guide file was not announced: " + text().slice(0, 400));
  expect(root.querySelector('input[data-f="epg"][data-c="SE"]').checked, "Sweden is not ticked after the save");
  expect(root.querySelector('button[data-a="save"]').disabled, "Save is not disabled after saving");

  // Load throws the edits away: the page asks again
  root.querySelector('button[data-a="load"]').click();
  await wait(100);
  expect(sent.filter((m) => m.type === "nevermore_picks/load").length === 1, "Load did not read the file again");
  expect(text().includes("1 group ticked"), "Load did not take the file's picks back: " + text().slice(0, 400));

  if (errors.length) {
    console.error("page check FAILED:\n  " + errors.join("\n  "));
    process.exit(1);
  }
  console.log(`page check ok: ${sent.length} calls to the house, the file shown, a tick, a rename, two moves, a search and a save as the TV's rules say`);
  process.exit(0);
})().catch((err) => { console.error("page check FAILED: " + (err.stack || err)); process.exit(1); });
