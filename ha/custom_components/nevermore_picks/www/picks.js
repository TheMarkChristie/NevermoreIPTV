/* IPTV picks: a Home Assistant page (an admin's login, no sidebar entry) at /iptv-picks on the house that hosts it.
 * The household's picks file (the TVs' Settings > GitHub) read from the private repository, every source's full
 * channel list as the TV would show it (the house reads the lists from the providers), the groups ticked, renamed
 * and ordered, the channels ticked (or unticked against their group), renamed and ordered within their group, the
 * guide's category order across the sources; Save to GitHub writes the file as a commit, Load from GitHub reads it
 * again and throws the page's edits away. A TV whose own picks are unchanged takes a new file by itself at its next
 * start; otherwise Load from GitHub on the TV.
 * The rules of what shows are the TV's (lib/core/model.dart): a channel shows when its own "on" says so, else when
 * its group is ticked; orders list the explicitly ordered first, then the provider's order.
 * Plain custom element, no build step; nothing private in this file (the logins never leave the house). */
(() => {
  const esc = (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const clock = (iso) => {
    if (!iso) return "";
    const d = new Date(iso);
    return isNaN(d) ? "" : d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  };
  const count = (n) => String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",");

  // ---- the TV's rules (model.dart) -------------------------------------------------------------------------------
  const withoutMarks = (s) => String(s || "").replace(/[Ⓐ-ⓩ]/g, "").replace(/\s{2,}/g, " ").trim();
  const normalSelection = (d) => {
    d = d && typeof d === "object" ? d : {};
    const channels = {};
    for (const [k, own] of Object.entries(d.channels || {})) {
      if (!own || typeof own !== "object") continue;
      const e = {};
      if ("on" in own && own.on != null) e.on = own.on === true;
      for (const f of ["name", "guide"]) { const v = String(own[f] || "").trim(); if (v) e[f] = v; }
      if (Object.keys(e).length) channels[k] = e;
    }
    const names = {};
    for (const [k, v] of Object.entries(d.group_names || {})) { const n = String(v || "").trim(); if (n) names[k] = n; }
    return {
      groups: Object.fromEntries(Object.entries(d.groups || {}).filter(([, v]) => v === true)),
      channels,
      group_order: Array.isArray(d.group_order) ? d.group_order.map(String) : [],
      channel_order: Array.isArray(d.channel_order) ? d.channel_order.map(String) : [],
      group_names: names,
    };
  };
  const isShown = (ch, sel) => {
    const own = sel.channels[ch.key];
    if (own && "on" in own) return own.on === true;
    return sel.groups[ch.group] === true;
  };
  const ownState = (ch, sel) => { const own = sel.channels[ch.key]; return own && "on" in own ? (own.on ? "on" : "off") : ""; };
  const displayName = (ch, sel) => ((sel.channels[ch.key] || {}).name || "").trim() || ch.name;
  const groupName = (g, sel) => (sel.group_names[g.id] || "").trim() || g.name;
  /** Items in their explicit order first (as listed), then the rest in their own order. */
  const ordered = (items, key, order, explicit) => {
    const pos = new Map(explicit.map((k, i) => [k, i]));
    return items.map((it, i) => [i, it]).sort((a, b) => {
      const pa = pos.get(key(a[1])), pb = pos.get(key(b[1]));
      const ra = pa === undefined ? 1 : 0, rb = pb === undefined ? 1 : 0;
      if (ra !== rb) return ra - rb;
      const va = pa === undefined ? order(a[1]) : pa, vb = pb === undefined ? order(b[1]) : pb;
      if (va !== vb) return va - vb;
      return a[0] - b[0];
    }).map((x) => x[1]);
  };
  const orderedGroups = (cat, sel) => ordered(cat.groups, (g) => g.id, (g) => g.order, sel.group_order);
  const orderedChannels = (cat, sel, gid) => ordered(cat.byGroup.get(gid) || [], (c) => c.key, (c) => c.order, sel.channel_order);
  // the edits, as the TV's applyChanges makes them
  const setGroup = (sel, gid, on) => { if (on) sel.groups[gid] = true; else delete sel.groups[gid]; };
  const renameGroup = (sel, gid, name) => { name = String(name || "").trim(); if (name) sel.group_names[gid] = name; else delete sel.group_names[gid]; };
  const setOwn = (sel, key, field, value) => {
    const own = Object.assign({}, sel.channels[key] || {});
    if (value == null || value === "") delete own[field]; else own[field] = value;
    if (Object.keys(own).length) sel.channels[key] = own; else delete sel.channels[key];
  };
  /** One group's channels in a new order: they move to the end of the list in that order, which leaves every other
   * group's order as it was (order only counts between channels of the same group). */
  const reorderChannels = (sel, keys) => { const moved = new Set(keys); sel.channel_order = sel.channel_order.filter((k) => !moved.has(k)).concat(keys); };
  const swap = (list, i, j) => { if (i < 0 || j < 0 || i >= list.length || j >= list.length) return false; [list[i], list[j]] = [list[j], list[i]]; return true; };

  const CSS = `
  :host { display: block; min-height: 100%; background: #001628; color: #fff; font-family: Montserrat, "Segoe UI", Roboto, system-ui, sans-serif; }
  * { box-sizing: border-box; }
  .top { position: sticky; top: 0; z-index: 2; background: #0b2740; border-bottom: 3px solid #e9072b; }
  .top .in { max-width: 1100px; margin: 0 auto; padding: 12px 18px; display: flex; align-items: center; gap: 12px; flex-wrap: wrap; }
  .brand { display: inline-flex; border-radius: 6px; overflow: hidden; font-weight: 900; font-size: 18px; }
  .brand b { background: #e9072b; padding: 5px 10px; } .brand i { font-style: normal; background: #fff; color: #0b2740; padding: 5px 8px; }
  .grow { flex: 1; min-width: 0; }
  .file { font-size: 13px; color: #a8c6d2; } .file b { color: #fff; font-weight: 600; }
  .status { font-size: 14px; color: #99d9d9; font-weight: 600; } .status.err { color: #ff8c9a; }
  button { font: inherit; font-weight: 700; font-size: 14px; border: 0; border-radius: 10px; padding: 8px 13px; cursor: pointer; background: #355464; color: #fff; white-space: nowrap; }
  button.red { background: #e9072b; } button.ghost { background: transparent; border: 2px solid #355464; }
  button.small { padding: 5px 9px; font-size: 13px; }
  button:disabled { opacity: 0.45; cursor: default; }
  button:focus-visible, input:focus-visible, select:focus-visible { outline: 3px solid #fff; outline-offset: 2px; }
  main { max-width: 1100px; margin: 0 auto; padding: 18px; }
  section { background: #0b2740; border-radius: 16px; padding: 16px 18px; margin-bottom: 18px; }
  h2 { margin: 0 0 4px; font-size: 20px; display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
  h2 .kind { font-size: 12px; font-weight: 600; color: #99d9d9; letter-spacing: 0.08em; text-transform: uppercase; }
  h3 { margin: 14px 0 6px; font-size: 13px; letter-spacing: 0.1em; text-transform: uppercase; color: #99d9d9; }
  p.note { margin: 0 0 10px; color: #a8c6d2; font-size: 14px; line-height: 1.5; }
  .row { display: flex; align-items: center; gap: 8px; padding: 6px 8px; border-radius: 10px; }
  .row:nth-child(odd) { background: #062039; }
  .row .name { flex: 1; min-width: 120px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .row .name.off { color: #7f9bab; font-weight: 500; }
  .row .where { font-size: 12px; color: #99d9d9; white-space: nowrap; }
  .row .count { font-size: 12px; color: #a8c6d2; white-space: nowrap; min-width: 70px; text-align: right; }
  .row.open { background: #123a5c; }
  .chips { display: flex; flex-wrap: wrap; gap: 8px 22px; padding: 4px 8px; }
  .chips label { display: flex; align-items: center; gap: 6px; cursor: pointer; font-weight: 600; }
  .channels { margin: 4px 0 10px 28px; border-left: 2px solid #355464; padding-left: 8px; }
  input[type=checkbox] { width: 20px; height: 20px; accent-color: #e9072b; flex: none; }
  input.rename { width: 160px; background: #001628; color: #fff; border: 1px solid #355464; border-radius: 8px; padding: 5px 8px; font: inherit; font-size: 13px; }
  input.rename::placeholder { color: #557585; }
  select { background: #001628; color: #fff; border: 1px solid #355464; border-radius: 8px; padding: 5px 6px; font: inherit; font-size: 13px; }
  .find { display: flex; gap: 8px; align-items: center; margin: 6px 0 10px; }
  .find input { flex: 1; min-width: 160px; background: #001628; color: #fff; border: 1px solid #355464; border-radius: 10px; padding: 8px 12px; font: inherit; }
  .empty { color: #a8c6d2; font-size: 14px; padding: 8px; }
  @media (max-width: 640px) { input.rename { width: 110px; } .row .count { display: none; } }
  `;

  class NevermorePicks extends HTMLElement {
    constructor() {
      super();
      this.attachShadow({ mode: "open" });
      this.state = { loaded: false, setup: null, file: null, sources: [], selections: {}, groupOrder: [], epg: [], guideFiles: [], lists: {}, open: {}, query: {}, status: "", error: "", dirty: false, busy: false };
      this.shadowRoot.addEventListener("click", (e) => this.onClick(e));
      this.shadowRoot.addEventListener("change", (e) => this.onChange(e));
      this.shadowRoot.addEventListener("keydown", (e) => {
        if (e.key === "Enter" && e.target.dataset && e.target.dataset.f === "query") { e.preventDefault(); this.find(e.target.dataset.s, e.target.value); }
      });
      this._leaving = (e) => { if (this.state.dirty) { e.preventDefault(); e.returnValue = ""; } };
    }

    connectedCallback() { window.addEventListener("beforeunload", this._leaving); }
    disconnectedCallback() { window.removeEventListener("beforeunload", this._leaving); }

    set hass(h) {
      const first = !this._hass;
      this._hass = h;
      if (first) this.load();
    }
    set narrow(_) {}
    set panel(_) {}
    set route(_) {}

    ws(msg) { return this._hass.callWS(msg); }

    /** The file from the house (which read it from GitHub), then every source's list. */
    async load(reload) {
      const s = this.state;
      s.error = ""; s.status = reload ? "Reading the file from GitHub..." : "Reading...";
      this.render();
      try {
        this.take(await this.ws(reload ? { type: "nevermore_picks/load" } : { type: "nevermore_picks/get" }));
      } catch (err) {
        s.error = `Could not read the picks: ${err.message || err.code || err}`;
        s.status = "";
        this.render();
        return;
      }
      s.loaded = true;
      s.dirty = false;
      s.status = s.file ? `Loaded from GitHub ${clock(s.file.at)}` : "";
      this.render();
      for (const src of s.sources) await this.readList(src.id, false);
    }

    take(r) {
      const s = this.state;
      s.setup = r.setup || null;
      s.file = r.file || null;
      const picks = r.picks || null;
      s.sources = picks ? picks.sources || [] : [];
      s.selections = {};
      for (const src of s.sources) s.selections[src.id] = normalSelection((picks.selections || {})[src.id]);
      s.groupOrder = picks ? (picks.group_order || []).map(String) : [];
      s.epg = picks ? (picks.epg || []).map(String) : [];
      s.guideFiles = r.guide_files || [];
      for (const src of s.sources) if (!s.lists[src.id]) s.lists[src.id] = { state: "none" };
    }

    async readList(sid, refresh) {
      const s = this.state;
      const entry = s.lists[sid] || (s.lists[sid] = { state: "none" });
      entry.state = "reading"; entry.error = "";
      this.render();
      try {
        const r = await this.ws({ type: "nevermore_picks/list", source: sid, refresh: !!refresh });
        const byGroup = new Map();
        for (const c of r.channels || []) { if (!byGroup.has(c.group)) byGroup.set(c.group, []); byGroup.get(c.group).push(c); }
        Object.assign(entry, { state: "ready", read: r.read, groups: r.groups || [], channels: r.channels || [], byGroup, skipped: r.skipped || 0 });
      } catch (err) {
        entry.state = "error"; entry.error = err.message || err.code || String(err);
      }
      this.render();
    }

    dirty() { this.state.dirty = true; this.state.status = "Not saved yet"; }

    async save() {
      const s = this.state;
      if (!s.file || s.busy) return;
      s.busy = true; s.error = ""; s.status = "Saving to GitHub...";
      this.render();
      try {
        const r = await this.ws({ type: "nevermore_picks/save", selections: s.selections, group_order: s.groupOrder, epg: s.epg, sha: s.file.sha });
        const added = (r.epg || []).map(String).filter((c) => !s.epg.includes(c));
        if (r.epg) s.epg = r.epg.map(String);
        s.file = { sha: r.sha, at: r.at };
        s.dirty = false;
        const names = new Map(s.guideFiles.map((g) => [g.code, g.name]));
        s.status = `Saved to GitHub ${clock(r.at)}: a TV with unchanged picks takes it at its next start, else Load from GitHub there`
          + (added.length ? `. Guide files added for the channels showing: ${added.map((c) => names.get(c) || c).join(", ")}` : "");
      } catch (err) {
        s.error = `Not saved: ${err.message || err.code || err}`;
        s.status = "Not saved yet";
      }
      s.busy = false;
      this.render();
    }

    find(sid, text) { this.state.query[sid] = String(text || "").trim(); this.render(); }

    // ---- what the guide shows: the categories across the sources, in the TV's order --------------------------------
    categories() {
      const s = this.state;
      const entries = [];
      let missing = 0;
      for (const src of s.sources) {
        const list = s.lists[src.id];
        if (!list || list.state !== "ready") { missing++; continue; }
        const sel = s.selections[src.id];
        for (const g of orderedGroups(list, sel)) {
          if (!(list.byGroup.get(g.id) || []).some((c) => isShown(c, sel))) continue;
          entries.push({ uid: `${src.id}:${g.id}`, name: withoutMarks(groupName(g, sel)), source: src.name });
        }
      }
      const pos = new Map(s.groupOrder.map((k, i) => [k, i]));
      entries.map((e, i) => [i, e]).sort((a, b) => {
        const pa = pos.get(a[1].uid), pb = pos.get(b[1].uid);
        if (pa !== undefined && pb !== undefined) return pa - pb;
        if (pa !== undefined) return -1;
        if (pb !== undefined) return 1;
        return a[0] - b[0];
      }).forEach(([, e], i) => { e.at = i; });
      entries.sort((a, b) => a.at - b.at);
      const merged = new Map();
      for (const e of entries) {
        const k = e.name.toLowerCase();
        if (!merged.has(k)) merged.set(k, { name: e.name, members: [], sources: [] });
        const m = merged.get(k);
        m.members.push(e.uid);
        if (!m.sources.includes(e.source)) m.sources.push(e.source);
      }
      return { rows: [...merged.values()], missing };
    }

    // ---- events ------------------------------------------------------------------------------------------------------
    onChange(e) {
      const d = e.target.dataset || {};
      const s = this.state;
      if (!d.f || d.f === "query") return;
      if (d.f === "epg") {  // a guide file ticked or unticked: the codes kept in the catalogue's order
        const on = new Set(s.epg);
        if (e.target.checked) on.add(d.c); else on.delete(d.c);
        s.epg = s.guideFiles.map((g) => g.code).filter((c) => on.has(c));
        this.dirty();
        this.render();
        return;
      }
      const sel = s.selections[d.s];
      if (!sel) return;
      if (d.f === "group") setGroup(sel, d.g, e.target.checked);
      else if (d.f === "gname") renameGroup(sel, d.g, e.target.value);
      else if (d.f === "ch") setOwn(sel, d.k, "on", e.target.value === "" ? null : e.target.value === "on");
      else if (d.f === "cname") setOwn(sel, d.k, "name", e.target.value.trim());
      else return;
      this.dirty();
      this.render();
    }

    onClick(e) {
      const b = e.target.closest("[data-a]");
      if (!b) return;
      const d = b.dataset;
      const s = this.state;
      switch (d.a) {
        case "save": return this.save();
        case "load": if (!s.dirty || confirm("Throw away the changes on this page and read the file from GitHub?")) this.load(true); return;
        case "reread": return this.readList(d.s, true);
        case "find": { const input = this.shadowRoot.querySelector(`input[data-f="query"][data-s="${d.s}"]`); return this.find(d.s, input ? input.value : ""); }
        case "clear": return this.find(d.s, "");
        case "open": s.open[d.s] = s.open[d.s] === d.g ? null : d.g; return this.render();
        case "gup": case "gdown": {
          const list = s.lists[d.s], sel = s.selections[d.s];
          const ids = orderedGroups(list, sel).map((g) => g.id);
          const i = ids.indexOf(d.g);
          if (!swap(ids, i, d.a === "gup" ? i - 1 : i + 1)) return;
          sel.group_order = ids;
          break;
        }
        case "cup": case "cdown": {
          const list = s.lists[d.s], sel = s.selections[d.s];
          const keys = orderedChannels(list, sel, d.g).map((c) => c.key);
          const i = keys.indexOf(d.k);
          if (!swap(keys, i, d.a === "cup" ? i - 1 : i + 1)) return;
          reorderChannels(sel, keys);
          break;
        }
        case "catup": case "catdown": {
          const rows = this.categories().rows;
          const i = +d.i;
          if (!swap(rows, i, d.a === "catup" ? i - 1 : i + 1)) return;
          s.groupOrder = rows.flatMap((r) => r.members);
          break;
        }
        default: return;
      }
      this.dirty();
      this.render();
    }

    // ---- the page ----------------------------------------------------------------------------------------------------
    render() {
      const s = this.state;
      const top = `
        <div class="top"><div class="in">
          <span class="brand"><b>IPTV</b><i>picks</i></span>
          <div class="grow">
            <div class="file">${s.setup ? `<b>${esc(s.setup.label)}</b>${s.file ? ` - loaded ${esc(clock(s.file.at))}` : s.loaded ? " - GitHub has no picks file yet" : ""}` : ""}</div>
            <div class="status${s.error ? " err" : ""}">${esc(s.error || s.status)}</div>
          </div>
          <button class="ghost" data-a="load" ${s.busy ? "disabled" : ""}>Load from GitHub</button>
          <button class="red" data-a="save" ${s.dirty && s.file && !s.busy ? "" : "disabled"}>Save to GitHub</button>
        </div></div>`;
      let body = "";
      if (!s.loaded) body = `<p class="note">${esc(s.error || s.status || "")}</p>`;
      else if (!s.file) body = `<section><h2>No picks file yet</h2><p class="note">Save from a TV first: Settings &gt; GitHub &gt; Save to GitHub puts that TV's sources and picks in the repository; this page then shows them.</p></section>`;
      else body = this.renderGuideFiles() + this.renderCategories() + s.sources.map((src) => this.renderSource(src)).join("");
      this.shadowRoot.innerHTML = `<style>${CSS}</style>${top}<main>${body}</main>`;
    }

    renderGuideFiles() {
      const s = this.state;
      if (!s.guideFiles.length) return "";
      return `<section>
        <h2>Guide files</h2>
        <p class="note">The free epgshare01 country files every TV reads for the guide, beside each login's own guide. A save also ticks the files the channels showing call for, by their countries; a file ticked by hand stays. A TV takes a change at its next start.</p>
        <div class="chips">${s.guideFiles.map((g) => `<label><input type="checkbox" data-f="epg" data-c="${esc(g.code)}" ${s.epg.includes(g.code) ? "checked" : ""}> ${esc(g.name)}</label>`).join("")}</div>
      </section>`;
    }

    renderCategories() {
      const { rows, missing } = this.categories();
      return `<section>
        <h2>Guide order</h2>
        <p class="note">The categories on the guide's bar, in this order; a name that two sources share is one category.${missing ? ` ${missing} source${missing === 1 ? "'s list is" : "s' lists are"} not read yet, so its groups are not here.` : ""}</p>
        ${rows.length ? rows.map((r, i) => `<div class="row"><span class="name">${esc(r.name)}</span><span class="where">${esc(r.sources.join(", "))}</span>
          <button class="small ghost" data-a="catup" data-i="${i}" ${i === 0 ? "disabled" : ""}>Up</button>
          <button class="small ghost" data-a="catdown" data-i="${i}" ${i === rows.length - 1 ? "disabled" : ""}>Down</button></div>`).join("") : `<div class="empty">No group is ticked yet.</div>`}
      </section>`;
    }

    renderSource(src) {
      const s = this.state;
      const list = s.lists[src.id] || { state: "none" };
      const sel = s.selections[src.id];
      const kind = src.kind === "m3u" ? "Playlist" : "Provider login";
      let inner = "";
      if (list.state === "reading") inner = `<p class="note">Reading the list from the provider...</p>`;
      else if (list.state === "error") inner = `<p class="note">The list could not be read: ${esc(list.error)}</p><button class="ghost" data-a="reread" data-s="${esc(src.id)}">Try again</button>`;
      else if (list.state !== "ready") inner = `<button class="ghost" data-a="reread" data-s="${esc(src.id)}">Read the list</button>`;
      else {
        const shown = list.channels.filter((c) => isShown(c, sel)).length;
        const ticked = list.groups.filter((g) => sel.groups[g.id]).length;
        const q = s.query[src.id] || "";
        inner = `<p class="note">${count(list.groups.length)} groups, ${count(list.channels.length)} channels, read ${esc(clock(list.read))}; ${ticked} group${ticked === 1 ? "" : "s"} ticked, ${count(shown)} channel${shown === 1 ? "" : "s"} showing on the TV.
            <button class="small ghost" data-a="reread" data-s="${esc(src.id)}">Read the list again</button></p>
          <div class="find"><input data-f="query" data-s="${esc(src.id)}" value="${esc(q)}" placeholder="Find a group or a channel in ${esc(src.name)}"><button data-a="find" data-s="${esc(src.id)}">Find</button>${q ? `<button class="ghost" data-a="clear" data-s="${esc(src.id)}">Clear</button>` : ""}</div>`;
        inner += q ? this.renderFound(src, list, sel, q) : this.renderGroups(src, list, sel);
      }
      return `<section><h2>${esc(src.name || "Source")} <span class="kind">${kind}</span></h2>${inner}</section>`;
    }

    groupRow(src, list, sel, g, open) {
      const chans = list.byGroup.get(g.id) || [];
      const on = chans.filter((c) => isShown(c, sel)).length;
      const renamed = sel.group_names[g.id] || "";
      return `<div class="row${open ? " open" : ""}">
        <input type="checkbox" data-f="group" data-s="${esc(src.id)}" data-g="${esc(g.id)}" ${sel.groups[g.id] ? "checked" : ""} title="Every channel of the group on the TV">
        <span class="name${on ? "" : " off"}">${esc(withoutMarks(g.name))}</span>
        <input class="rename" data-f="gname" data-s="${esc(src.id)}" data-g="${esc(g.id)}" value="${esc(renamed)}" placeholder="Rename">
        <span class="count">${count(on)} of ${count(chans.length)}</span>
        <button class="small ghost" data-a="gup" data-s="${esc(src.id)}" data-g="${esc(g.id)}">Up</button>
        <button class="small ghost" data-a="gdown" data-s="${esc(src.id)}" data-g="${esc(g.id)}">Down</button>
        <button class="small" data-a="open" data-s="${esc(src.id)}" data-g="${esc(g.id)}">${open ? "Close" : "Channels"}</button>
      </div>`;
    }

    channelRow(src, sel, c, movable, where) {
      const state = ownState(c, sel);
      const groupOn = sel.groups[c.group] === true;
      const renamed = (sel.channels[c.key] || {}).name || "";
      return `<div class="row">
        <select data-f="ch" data-s="${esc(src.id)}" data-k="${esc(c.key)}" title="On the TV, off, or as its group">
          <option value="" ${state === "" ? "selected" : ""}>As the group (${groupOn ? "on" : "off"})</option>
          <option value="on" ${state === "on" ? "selected" : ""}>On</option>
          <option value="off" ${state === "off" ? "selected" : ""}>Off</option>
        </select>
        <span class="name${isShown(c, sel) ? "" : " off"}">${esc(withoutMarks(c.name))}${c.number != null ? ` <span class="where">${esc(c.number)}</span>` : ""}</span>
        ${where ? `<span class="where">${esc(where)}</span>` : ""}
        <input class="rename" data-f="cname" data-s="${esc(src.id)}" data-k="${esc(c.key)}" value="${esc(renamed)}" placeholder="Rename">
        ${movable ? `<button class="small ghost" data-a="cup" data-s="${esc(src.id)}" data-g="${esc(c.group)}" data-k="${esc(c.key)}">Up</button>
        <button class="small ghost" data-a="cdown" data-s="${esc(src.id)}" data-g="${esc(c.group)}" data-k="${esc(c.key)}">Down</button>` : ""}
      </div>`;
    }

    renderGroups(src, list, sel) {
      const open = this.state.open[src.id] || null;
      const rows = orderedGroups(list, sel).map((g) => {
        let html = this.groupRow(src, list, sel, g, open === g.id);
        if (open === g.id) {
          const chans = orderedChannels(list, sel, g.id);
          html += `<div class="channels">${chans.length ? chans.map((c) => this.channelRow(src, sel, c, true, "")).join("") : `<div class="empty">No channels in this group.</div>`}</div>`;
        }
        return html;
      });
      return `<h3>Groups</h3>${rows.join("") || `<div class="empty">The list has no groups.</div>`}`;
    }

    renderFound(src, list, sel, q) {
      const words = q.toLowerCase().split(/\s+/).filter(Boolean);
      const hit = (text) => { const t = text.toLowerCase(); return words.every((w) => t.includes(w)); };
      const names = new Map(list.groups.map((g) => [g.id, withoutMarks(groupName(g, sel))]));
      const groups = list.groups.filter((g) => hit(withoutMarks(groupName(g, sel))) || hit(withoutMarks(g.name)));
      const channels = list.channels.filter((c) => hit(withoutMarks(displayName(c, sel))) || hit(withoutMarks(c.name)) || (c.number != null && String(c.number) === q)).slice(0, 300);
      return `<h3>Groups found (${count(groups.length)})</h3>${groups.map((g) => this.groupRow(src, list, sel, g, false)).join("") || `<div class="empty">No group has that in its name.</div>`}
        <h3>Channels found (${count(channels.length)}${channels.length === 300 ? ", the first 300" : ""})</h3>${channels.map((c) => this.channelRow(src, sel, c, false, names.get(c.group) || c.group)).join("") || `<div class="empty">No channel has that in its name.</div>`}`;
    }
  }

  if (!customElements.get("nevermore-picks")) customElements.define("nevermore-picks", NevermorePicks);
})();
