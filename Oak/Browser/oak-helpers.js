// oak-helpers.js
// Injected at document start into the isolated "oak" WKContentWorld on every frame.
// Page scripts run in a different world and cannot see or replace anything defined here.
// Swift calls these helpers via callAsyncJavaScript, always passing data as arguments.
(function () {
  "use strict";
  if (window.__oak) { return; }

  const MAX_NODES = 25000;
  const NAME_MAX = 80;
  const VALUE_MAX = 60;

  // MARK: Refs ---------------------------------------------------------------

  const refByElement = new WeakMap();
  const elementByRef = new Map(); // ref -> WeakRef<Element>
  let nextRef = 1;

  // Fingerprints let a ref follow its element when a framework re-renders it (#48).
  const fingerprints = new Map(); // ref -> { tag, role, name, context }
  let reresolved = [];

  function refFor(el, role, name) {
    let ref = refByElement.get(el);
    if (!ref) {
      ref = "e" + (nextRef++);
      refByElement.set(el, ref);
      elementByRef.set(ref, new WeakRef(el));
      fingerprints.set(ref, fingerprint(el, role, name));
    } else if (role !== undefined || name !== undefined) {
      fingerprints.set(ref, fingerprint(el, role, name));
    }
    return ref;
  }

  // `strict` skips re-resolution (secret filling must hit the exact element it was given).
  function resolve(ref, strict) {
    ref = String(ref);
    const weak = elementByRef.get(ref);
    const el = weak && weak.deref();
    if (el && el.isConnected) { return el; }
    const found = strict ? null : refind(ref);
    if (!found) { return null; }
    elementByRef.set(ref, new WeakRef(found));
    if (!refByElement.has(found)) { refByElement.set(found, ref); }
    if (reresolved.indexOf(ref) === -1) { reresolved.push(ref); }
    return found;
  }

  function missing(ref) {
    return fingerprints.has(String(ref))
      ? "Element " + ref + " is gone (the page re-rendered or removed it) and no unique match was found; take a new snapshot"
      : "No element with ref " + ref + "; take a new snapshot";
  }

  function takeReresolved() {
    const out = reresolved;
    reresolved = [];
    return out;
  }

  function fingerprint(el, role, name) {
    return {
      tag: el.tagName,
      role: role || el.getAttribute("role") || implicitRole(el),
      name: name != null ? name : accessibleName(el),
      context: contextOf(el),
    };
  }

  // The text of the nearest ancestor that says more than the element itself (a list row, a card),
  // to tell apart elements with the same role and name.
  function contextOf(el) {
    const own = boundedText(el, 200);
    let p = el.parentElement;
    for (let i = 0; p && i < 4; i++, p = p.parentElement) {
      const t = boundedText(p, 200);
      if (t !== own) { return t; }
    }
    return "";
  }

  function boundedText(node, limit) {
    let s = "";
    const walker = (node.ownerDocument || document).createTreeWalker(node, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n && s.length < limit; n = walker.nextNode()) {
      const p = n.parentNode && n.parentNode.nodeName;
      if (p === "SCRIPT" || p === "STYLE") { continue; }
      s += n.data + " ";
    }
    return s.replace(/\s+/g, " ").trim().slice(0, limit);
  }

  function eachDeep(root, selector, fn) {
    for (const el of root.querySelectorAll(selector)) { fn(el); }
    for (const host of root.querySelectorAll("*")) {
      if (host.shadowRoot) { eachDeep(host.shadowRoot, selector, fn); }
      if (host.tagName === "IFRAME") {
        try { if (host.contentDocument) { eachDeep(host.contentDocument, selector, fn); } } catch (e) {}
      }
    }
  }

  function refind(ref) {
    const fp = fingerprints.get(ref);
    if (!fp || (!fp.name && !fp.context)) { return null; }
    const matches = [];
    eachDeep(document, fp.tag, (el) => {
      if (!el.getClientRects().length) { return; }
      if ((el.getAttribute("role") || implicitRole(el)) !== fp.role) { return; }
      if (accessibleName(el) !== fp.name) { return; }
      matches.push(el);
    });
    if (matches.length === 1) { return matches[0]; }
    if (matches.length > 1) {
      // The surrounding text may have changed too (a row now says "(done)"), so pick the clearly
      // most similar one.
      const scored = matches.map(el => ({ el, score: similarity(contextOf(el), fp.context) }))
        .sort((a, b) => b.score - a.score);
      if (scored[0].score >= 0.5 && scored[0].score > scored[1].score) { return scored[0].el; }
    }
    return null;
  }

  function similarity(a, b) {
    const words = s => new Set(s.toLowerCase().split(/\s+/).filter(Boolean));
    const x = words(a), y = words(b);
    if (!x.size && !y.size) { return 1; }
    let shared = 0;
    for (const w of x) { if (y.has(w)) { shared++; } }
    return shared / (x.size + y.size - shared);
  }

  // MARK: Activity (#47) --------------------------------------------------------
  // oak-activity.js (page world) reports fetch/XHR starts and ends as DOM events. Starts are a
  // stack of timestamps: long-lived requests (polling) sit at the bottom and stay older than
  // any action, so they don't hold up `quiet`.

  let changeMark = null;
  const pendingRequests = [];
  let lastActivity = 0;
  const touch = () => { lastActivity = performance.now(); };
  document.addEventListener("oak:netstart", () => { pendingRequests.push(performance.now()); touch(); }, true);
  document.addEventListener("oak:netend", () => { pendingRequests.pop(); touch(); }, true);
  function noteMutations(records) {
    // Inline style churn (animations, carousels) isn't content changing.
    if (records.some(r => r.type !== "attributes" || r.attributeName !== "style")) { touch(); }
    if (changeMark && changeMark.nodes.length < 300) {
      for (const r of records) {
        if (r.type === "childList") { for (const n of r.addedNodes) { changeMark.nodes.push(n); } }
        else if (r.type === "characterData") { changeMark.nodes.push(r.target); }
      }
    }
  }
  const mutationObserver = new MutationObserver(noteMutations);
  mutationObserver.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });

  function busyIndicator() {
    for (const el of document.querySelectorAll("[aria-busy=true]")) {
      if (el.getClientRects().length) { return true; }
    }
    return false;
  }

  // Resolves once no request started since `since` is in flight, nothing visible is aria-busy
  // and the DOM hasn't changed for `idleMs`, or after `maxMs`. `since` is a performance.now()
  // from `pageState`; `origin` tells whether it came from this document.
  function quiet(since, origin, idleMs, maxMs) {
    const t0 = performance.now();
    const from = origin === performance.timeOrigin && since != null ? Math.min(Number(since), t0) : 0;
    const idle = idleMs || 300, max = maxMs || 3000;
    return new Promise((done) => {
      const tick = () => {
        const now = performance.now();
        const requests = pendingRequests.filter(t => t >= from).length;
        const busy = busyIndicator();
        const idleFor = now - Math.max(lastActivity, from);
        if (!requests && !busy && idleFor >= idle) {
          done({ quiet: true, waited: Math.round(now - t0) });
        } else if (now - t0 >= max) {
          done({ quiet: false, waited: Math.round(now - t0), requests, busy, changing: idleFor < idle });
        } else {
          setTimeout(tick, 50);
        }
      };
      tick();
    });
  }

  // MARK: Geometry -------------------------------------------------------------

  // The offset of a (same-origin) frame's viewport within the top-level viewport.
  function frameOffset(win) {
    let x = 0, y = 0;
    let w = win;
    while (w && w !== window.top && w.frameElement) {
      const fe = w.frameElement;
      const r = fe.getBoundingClientRect();
      x += r.left + fe.clientLeft;
      y += r.top + fe.clientTop;
      w = w.parent;
    }
    return { x, y };
  }

  // The element's rect in top-level viewport CSS px.
  function rectOf(el) {
    const r = el.getBoundingClientRect();
    const off = frameOffset(el.ownerDocument.defaultView);
    return { x: r.left + off.x, y: r.top + off.y, width: r.width, height: r.height };
  }

  function inViewport(rect) {
    const vw = window.innerWidth, vh = window.innerHeight;
    return rect.width > 0 && rect.height > 0 &&
      rect.x + rect.width > 0 && rect.y + rect.height > 0 && rect.x < vw && rect.y < vh;
  }

  // MARK: Semantics ------------------------------------------------------------

  const LANDMARKS = { NAV: "navigation", MAIN: "main", HEADER: "banner", FOOTER: "contentinfo",
    ASIDE: "complementary", FORM: "form", DIALOG: "dialog" };

  function implicitRole(el) {
    const tag = el.tagName;
    switch (tag) {
      case "A": return el.hasAttribute("href") ? "link" : null;
      case "BUTTON": return "button";
      case "TABLE": return "table";
      case "UL": case "OL": return "list";
      case "SUMMARY": return "button";
      case "SELECT": return el.multiple ? "listbox" : "combobox";
      case "TEXTAREA": return "textbox";
      case "IMG": return null;
      case "H1": case "H2": case "H3": case "H4": case "H5": case "H6": return "heading";
      case "INPUT": {
        const t = (el.getAttribute("type") || "text").toLowerCase();
        switch (t) {
          case "hidden": return null;
          case "checkbox": return "checkbox";
          case "radio": return "radio";
          case "button": case "submit": case "reset": case "image": return "button";
          case "range": return "slider";
          case "number": return "spinbutton";
          case "search": return "searchbox";
          case "file": return "file";
          default: return "textbox";
        }
      }
    }
    if (LANDMARKS[tag]) { return LANDMARKS[tag]; }
    if (el.isContentEditable && (!el.parentElement || !el.parentElement.isContentEditable)) { return "textbox"; }
    return null;
  }

  const INTERACTIVE_ROLES = new Set(["link", "button", "textbox", "searchbox", "checkbox", "radio",
    "combobox", "listbox", "option", "menuitem", "menuitemcheckbox", "menuitemradio", "tab", "switch",
    "slider", "spinbutton", "file", "treeitem", "clickable"]);
  const LANDMARK_ROLES = new Set(["navigation", "main", "banner", "contentinfo", "complementary",
    "form", "dialog", "alertdialog", "search", "region"]);

  function clip(s, max) {
    s = String(s == null ? "" : s).replace(/\s+/g, " ").trim();
    return s.length > max ? s.slice(0, max - 1) + "…" : s;
  }

  function textOf(el) {
    // innerText respects CSS visibility; fall back to textContent for detached/shadow cases.
    const t = el.innerText;
    return t != null && t !== "" ? t : (el.textContent || "");
  }

  function isSecretField(el) {
    if (el.tagName === "INPUT" && (el.getAttribute("type") || "").toLowerCase() === "password") { return true; }
    return el.hasAttribute && el.hasAttribute("data-oak-secret");
  }

  function accessibleName(el) {
    const labelledBy = el.getAttribute("aria-labelledby");
    if (labelledBy) {
      const doc = el.getRootNode && el.getRootNode().getElementById ? el.getRootNode() : el.ownerDocument;
      const parts = labelledBy.split(/\s+/).map(id => doc.getElementById(id)).filter(Boolean).map(textOf);
      if (parts.length) { return clip(parts.join(" "), NAME_MAX); }
    }
    const aria = el.getAttribute("aria-label");
    if (aria) { return clip(aria, NAME_MAX); }
    const tag = el.tagName;
    if (tag === "INPUT" || tag === "SELECT" || tag === "TEXTAREA") {
      if (el.labels && el.labels.length) {
        const l = Array.from(el.labels).map(textOf).join(" ");
        if (l.trim()) { return clip(l, NAME_MAX); }
      }
      const t = (el.getAttribute("type") || "").toLowerCase();
      if ((t === "submit" || t === "button" || t === "reset") && el.value) { return clip(el.value, NAME_MAX); }
      if (t === "image" && el.alt) { return clip(el.alt, NAME_MAX); }
      if (el.placeholder) { return clip(el.placeholder, NAME_MAX); }
      if (el.title) { return clip(el.title, NAME_MAX); }
      return "";
    }
    let text = clip(textOf(el), NAME_MAX);
    if (!text) {
      const img = el.querySelector && el.querySelector("img[alt], svg[aria-label], [title]");
      if (img) { text = clip(img.getAttribute("alt") || img.getAttribute("aria-label") || img.getAttribute("title"), NAME_MAX); }
    }
    if (!text && el.title) { text = clip(el.title, NAME_MAX); }
    return text;
  }

  function deepActiveElement() {
    let a = document.activeElement;
    for (;;) {
      if (a && a.shadowRoot && a.shadowRoot.activeElement) { a = a.shadowRoot.activeElement; continue; }
      if (a && (a.tagName === "IFRAME" || a.tagName === "FRAME")) {
        try {
          const inner = a.contentDocument && a.contentDocument.activeElement;
          if (inner && inner !== a.contentDocument.body) { a = inner; continue; }
        } catch (e) { /* cross-origin */ }
      }
      return a;
    }
  }

  function valueOf(el) {
    const tag = el.tagName;
    if (tag === "SELECT") {
      const opts = Array.from(el.selectedOptions || []).map(o => clip(o.label || o.text, 40));
      return opts.join(", ");
    }
    if (tag === "INPUT" || tag === "TEXTAREA") {
      const t = (el.getAttribute("type") || "").toLowerCase();
      if (t === "checkbox" || t === "radio" || t === "submit" || t === "button" || t === "reset" || t === "image") { return null; }
      if (isSecretField(el)) { return el.value ? "•••" : ""; }
      return clip(el.value, VALUE_MAX);
    }
    if (el.isContentEditable && el.hasAttribute("data-oak-secret")) { return "•••"; }
    return null;
  }

  function visible(el, style) {
    if (style.visibility === "hidden" || style.visibility === "collapse" || style.display === "none") { return false; }
    if (parseFloat(style.opacity) === 0) { return false; }
    return true;
  }

  // MARK: Snapshot -------------------------------------------------------------

  function collect(options, onItem) {
    let stopped = false;
    const out = [];
    const active = deepActiveElement();
    let visited = 0;

    function consider(el, depth, parentPointer) {
      visited++;
      const style = el.ownerDocument.defaultView.getComputedStyle(el);
      if (style.display === "none") { return { depth, skip: true, pointer: parentPointer }; }
      const pointer = style.cursor === "pointer";
      let role = el.getAttribute("role") || implicitRole(el);
      if (role === "presentation" || role === "none") { role = null; }
      if (el.tagName === "INPUT" && (el.getAttribute("type") || "").toLowerCase() === "hidden") { role = null; }
      if (!role && (el.hasAttribute("onclick") || (pointer && !parentPointer))) {
        // Clickable non-semantic element (common in SPAs). Require some label.
        if (el.tagName !== "BODY" && el.tagName !== "HTML" && el.tagName !== "LABEL") { role = "clickable"; }
      }
      const isHeading = role === "heading";
      if (options.filterRole && role !== options.filterRole && !LANDMARK_ROLES.has(role)) { return { depth, pointer }; }
      const containerMatch = options.filterRole === role && ["table", "list", "grid", "treegrid"].includes(role);
      const interesting = role && (containerMatch || INTERACTIVE_ROLES.has(role) || LANDMARK_ROLES.has(role) || isHeading);
      if (!interesting || !visible(el, style)) { return { depth, pointer }; }
      const rect = rectOf(el);
      const inView = inViewport(rect);
      const zeroSize = rect.width === 0 && rect.height === 0;
      if (zeroSize && !LANDMARK_ROLES.has(role)) { return { depth, pointer }; }
      if (options.viewportOnly && !inView && !LANDMARK_ROLES.has(role)) { return { depth, pointer }; }
      const name = accessibleName(el);
      if (role === "clickable" && !name) { return { depth, pointer }; }
      const ref = onItem ? null : refFor(el, role, name);
      const item = {
        ref, role, name, depth,
        tag: el.tagName.toLowerCase(),
        rect: { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.width), height: Math.round(rect.height) },
        inViewport: inView,
      };
      if (LANDMARK_ROLES.has(role)) { item.landmark = true; }
      const type = el.getAttribute("type");
      if (type && el.tagName === "INPUT") { item.type = type.toLowerCase(); }
      const value = valueOf(el);
      if (value != null && value !== "") { item.value = value; }
      if (el.disabled || el.getAttribute("aria-disabled") === "true") { item.disabled = true; }
      if (el.checked === true || el.getAttribute("aria-checked") === "true") { item.checked = true; }
      const expanded = el.getAttribute("aria-expanded");
      if (expanded != null) { item.expanded = expanded === "true"; }
      if (el === active) { item.focused = true; }
      if (el.getAttribute("aria-invalid") === "true") { item.invalid = true; }
      if (isHeading) { item.level = parseInt(el.getAttribute("aria-level") || el.tagName.slice(1), 10) || 2; }
      if (role === "link" && options.includeHref) { item.href = clip(el.getAttribute("href"), 80); }
      if (isSecretField(el)) { item.secret = true; }
      if (onItem) { stopped = onItem(item, el) === false; } else { out.push(item); }
      return { depth: depth + 1, pointer };
    }

    function walk(root, depth, parentPointer) {
      // root: Document, ShadowRoot or Element whose children we visit.
      for (let c = root.firstElementChild; c; c = c.nextElementSibling) {
        if (stopped || visited > MAX_NODES) { return; }
        visit(c, depth, parentPointer);
      }
    }

    const SKIP_SVG_TAGS = new Set([
      "PATH", "CIRCLE", "RECT", "LINE", "POLYGON", "POLYLINE", "ELLIPSE",
      "DEFS", "CLIPPATH", "MASK", "LINEARGRADIENT", "RADIALGRADIENT", "STOP", "SYMBOL", "USE",
    ]);

    function visit(el, depth, parentPointer) {
      const tag = el.tagName;
      if (tag === "SCRIPT" || tag === "STYLE" || tag === "NOSCRIPT" || tag === "TEMPLATE" || tag === "HEAD") { return; }
      if (SKIP_SVG_TAGS.has(tag.toUpperCase()) && !el.hasAttribute("role") && !el.hasAttribute("onclick")) { return; }
      const r = consider(el, depth, parentPointer);
      if (stopped || r.skip) { return; }
      if (el.shadowRoot) { walk(el.shadowRoot, r.depth, r.pointer); }
      if (tag === "IFRAME" || tag === "FRAME") {
        try {
          const doc = el.contentDocument;
          if (doc && doc.documentElement) { visit(doc.documentElement, r.depth, false); }
        } catch (e) { /* cross-origin: not observable */ }
        return;
      }
      if (tag === "SLOT") {
        for (const n of el.assignedElements()) { visit(n, r.depth, r.pointer); }
      }
      walk(el, r.depth, r.pointer);
    }

    visit(document.documentElement, 0, false);
    return { elements: out, truncatedWalk: visited > MAX_NODES };
  }

  function formatItem(it, options) {
    let line = "  ".repeat(it.depth) + "[" + it.ref + "] " + it.role;
    if (it.level) { line += " h" + it.level; }
    if (it.name) { line += " " + JSON.stringify(it.name); }
    if (it.type && it.role === "textbox" && it.type !== "text") { line += " type=" + it.type; }
    if (it.value != null) { line += " value=" + JSON.stringify(it.value); }
    const flags = [];
    if (it.disabled) { flags.push("disabled"); }
    if (it.checked) { flags.push("checked"); }
    if (it.expanded === true) { flags.push("expanded"); }
    if (it.expanded === false) { flags.push("collapsed"); }
    if (it.focused) { flags.push("focused"); }
    if (it.invalid) { flags.push("invalid"); }
    if (it.secret) { flags.push("secret"); }
    if (!it.inViewport && !it.landmark) { flags.push("offscreen"); }
    if (flags.length) { line += " (" + flags.join(", ") + ")"; }
    if (it.href) { line += " -> " + it.href; }
    if (options.includeRects && !it.landmark) {
      const r = it.rect;
      line += " @" + r.x + "," + r.y + " " + r.width + "x" + r.height;
    }
    return line;
  }

  // Filter before snapshot formatting/truncation. Use only snapshot-safe names and masked values.
  function find(filters, limit) {
    const lines = [], ancestors = [], seen = new Set();
    const role = (filters.role || "").toLowerCase();
    const name = (filters.name || "").toLowerCase();
    const text = (filters.text || "").toLowerCase();
    collect({ viewportOnly: false, filterRole: role }, (item, el) => {
      ancestors.length = item.depth;
      const context = ancestors.findLast(parent => parent && parent.landmark);
      ancestors.push(item);
      if (item.landmark && !role) { return; }
      if (role && item.role !== role) { return; }
      const label = (item.name || "").toLowerCase();
      if (name && !label.includes(name)) { return; }
      if (text && !label.includes(text) && !String(item.value || "").toLowerCase().includes(text)) { return; }
      if (seen.has(el)) { return; }
      seen.add(el);
      item.ref = refFor(el, item.role, item.name);
      let line = formatItem({ ...item, depth: 0 }, {});
      if (context) { line += " in " + context.role + " " + JSON.stringify(clip(context.name || "", 60)); }
      lines.push(line);
      return lines.length < limit;
    });
    return { frameKey, lines };
  }

  function snapshot(options) {
    options = options || {};
    const compact = options.mode !== "full";
    const opts = {
      viewportOnly: compact,
      includeHref: !compact,
      includeRects: !compact,
      maxChars: options.maxChars || (compact ? 6000 : 32000),
    };
    const { elements, truncatedWalk } = collect(opts);
    const se = document.scrollingElement || document.documentElement;
    const header = options.bare ? [] : [
      "Page: " + JSON.stringify(clip(document.title, 120)) + " " + location.href,
      "Viewport " + window.innerWidth + "x" + window.innerHeight +
        ", scroll " + Math.round(se.scrollLeft) + "," + Math.round(se.scrollTop) +
        " of " + se.scrollWidth + "x" + se.scrollHeight,
    ];
    if (options.dialog) { header.push("Pending dialog: " + options.dialog); }
    if (compact && !options.bare) { header.push("(compact: viewport only)"); }
    const lines = [];
    let used = header.join("\n").length;
    let omitted = 0;
    for (const it of elements) {
      if (compact && it.landmark && it.role !== "dialog") { continue; }
      const line = formatItem(compact ? Object.assign({}, it, { depth: Math.min(it.depth, 4) }) : it, opts);
      if (used + line.length + 1 > opts.maxChars) { omitted++; continue; }
      used += line.length + 1;
      lines.push(line);
    }
    if (omitted) { lines.push("… " + omitted + " more elements omitted (scroll, or use mode=full)"); }
    if (truncatedWalk) { lines.push("… page too large; walk stopped early"); }
    if (!elements.length) { lines.push("(no interactive elements found)"); }
    return {
      frameKey,
      text: header.concat(lines).join("\n"),
      elements: options.textOnly ? [] : elements,
      url: location.href,
      title: document.title,
      viewport: { width: window.innerWidth, height: window.innerHeight },
    };
  }

  // MARK: Changes (#49) ----------------------------------------------------------
  // `markChanges` records the visible elements before an action; `changes` lists what appeared,
  // changed or disappeared, plus text added to the page, once it has settled.

  function changeItems() {
    const items = new Map();
    for (const it of collect({ viewportOnly: true }).elements) {
      if (it.landmark && it.role !== "dialog" && it.role !== "alertdialog") { continue; }
      items.set(it.ref, formatItem(Object.assign({}, it, { depth: 0, focused: false }), {}));
    }
    return items;
  }

  function markChanges() {
    changeMark = { items: changeItems(), nodes: [] };
    return true;
  }

  function addedText(mark, listed) {
    const elements = new Set();
    for (const n of mark.nodes) {
      const el = n.nodeType === 1 ? n : n.parentElement;
      if (el && el.isConnected) { elements.add(el); }
    }
    const out = [];
    for (const el of elements) {
      // Report only the outermost changed element.
      let outer = false;
      for (let p = el.parentElement; p; p = p.parentElement) { if (elements.has(p)) { outer = true; break; } }
      if (outer || !el.getClientRects().length) { continue; }
      if (el.querySelector && (el.matches("[data-oak-secret], input[type=password]") ||
          el.querySelector("[data-oak-secret], input[type=password]"))) { continue; }
      const text = clip(cleanText(el.innerText).replace(/\n/g, " · "), 120);
      if (!text || listed.some(l => l.includes(JSON.stringify(text)))) { continue; }
      if (out.indexOf(text) === -1) { out.push(text); }
      if (out.length >= 5) { break; }
    }
    return out.map(t => "+ text " + JSON.stringify(t));
  }

  function changes(maxLines) {
    const mark = changeMark;
    changeMark = null;
    if (!mark) { return null; }
    noteMutationsFrom(mark);
    const after = changeItems();
    const added = [], changed = [], removed = [];
    for (const [ref, line] of after) {
      const before = mark.items.get(ref);
      if (before === undefined) { added.push("+ " + line); }
      else if (before !== line) { changed.push("~ " + line); }
    }
    for (const [ref, line] of mark.items) { if (!after.has(ref)) { removed.push("- " + line); } }
    const listed = added.concat(changed, removed);
    const lines = added.concat(changed, addedText(mark, listed), removed);
    const max = maxLines || 20;
    if (lines.length > max) {
      const more = lines.length - max;
      return lines.slice(0, max).concat(["… and " + more + " more changes; take a snapshot"]);
    }
    return lines;
  }

  function noteMutationsFrom(mark) {
    const pending = mutationObserver.takeRecords();
    const saved = changeMark;
    changeMark = mark;
    noteMutations(pending);
    changeMark = saved;
  }

  // MARK: Text -----------------------------------------------------------------

  function cleanText(s) {
    return String(s || "")
      .replace(/[ \t ]+/g, " ")
      .split("\n").map(l => l.trim()).filter(Boolean).join("\n");
  }

  // Keep complete rows so pagination never cuts a JSON string or a URL in half.
  function extract(ref, kind, offset, limit) {
    const root = ref ? resolve(ref) : document.body;
    reresolved = [];
    if (!root) { throw new Error(ref ? missing(ref) : "No page body"); }
    if (root.closest("[data-oak-secret]") || secretGuard(null).hasSecret) {
      throw new Error("Extraction blocked in a container with a secret field");
    }
    const shown = el => el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true });
    const first = (parent, selector) => parent.matches(selector) ? parent :
      Array.from(parent.querySelectorAll(selector)).find(shown);
    const tableSelector = "table,[role=table],[role=grid],[role=treegrid]";
    const rowSelector = "tr,[role=row]";
    const listSelector = "ul,ol,[role=list]";
    let entries;
    if (kind === "table") {
      const table = first(root, tableSelector);
      entries = table ? Array.from(table.querySelectorAll(rowSelector))
        .filter(row => row.closest(tableSelector) === table && shown(row)) : [];
    } else if (kind === "links") {
      entries = Array.from(root.querySelectorAll("a[href]")).filter(shown);
      if (root.matches("a[href]") && shown(root)) { entries.unshift(root); }
    } else {
      function listEntries(scope) {
        const container = first(scope, listSelector) || scope;
        const children = Array.from(container.children).filter(shown);
        if (container.matches(listSelector)) {
          return children.filter(el => el.matches("li,[role=listitem]"));
        }
        // Cards and similar repeated siblings. Ignore one-off wrappers and headings.
        const groups = new Map();
        for (const el of children) {
          const key = el.tagName + ":" + (el.getAttribute("role") || "");
          if (!groups.has(key)) { groups.set(key, []); }
          groups.get(key).push(el);
        }
        const largest = Array.from(groups.values()).sort((a, b) => b.length - a.length)[0];
        return largest && largest.length > 1 ? largest : [];
      }
      const main = !ref && first(root, "main,[role=main]");
      entries = listEntries(main || root);
      if (main && !entries.length) { entries = listEntries(root); }
    }

    function rowData(row) {
      if (kind === "table") {
        const cells = Array.from(row.querySelectorAll("th,td,[role=cell],[role=gridcell],[role=columnheader],[role=rowheader]"))
          .filter(cell => cell.closest(rowSelector) === row && shown(cell));
        const values = cells.slice(0, 12).map(cell => clip(cell.innerText, 160));
        if (cells.length > 12) { values.push("…" + (cells.length - 12) + " more"); }
        return values;
      }
      const item = { text: clip(row.innerText, 240) };
      const link = first(row, "a[href]");
      if (link && /^https?:$/.test(link.protocol) && !link.username && !link.password && link.href.length <= 1024) {
        item.href = link.href;
      }
      const image = first(row, "img[alt]");
      if (image && image.alt) { item.alt = clip(image.alt, 100); }
      return item;
    }

    const rows = [];
    let size = 0;
    for (const entry of entries.slice(offset, offset + limit)) {
      const row = rowData(entry);
      size += JSON.stringify(row).length + 1;
      if (rows.length && size > 8000) { break; }
      rows.push(row);
    }
    const next = offset + rows.length;
    const result = { rows };
    if (entries.length > next) {
      result.remaining = "…" + (entries.length - next) + " more";
      result.next_offset = next;
    }
    return result;
  }

  function readText(ref, maxChars) {
    let el;
    if (ref) {
      el = resolve(ref);
      reresolved = [];
      if (!el) { throw new Error(missing(ref)); }
    } else {
      el = document.querySelector("main, [role=main], article") || document.body;
    }
    const clone = el;
    let text = cleanText(clone.innerText != null ? clone.innerText : clone.textContent);
    const max = maxChars || 4000;
    let truncated = false;
    if (text.length > max) { text = text.slice(0, max); truncated = true; }
    return { text, truncated };
  }

  // MARK: Conditions -----------------------------------------------------------

  function deepQuery(selector, root) {
    root = root || document;
    const direct = root.querySelector(selector);
    if (direct) { return direct; }
    const all = root.querySelectorAll("*");
    for (const el of all) {
      if (el.shadowRoot) {
        const f = deepQuery(selector, el.shadowRoot);
        if (f) { return f; }
      }
      if (el.tagName === "IFRAME") {
        try { if (el.contentDocument) { const f = deepQuery(selector, el.contentDocument); if (f) { return f; } } } catch (e) {}
      }
    }
    return null;
  }

  function check(cond) {
    switch (cond.kind) {
      case "selectorExists": return !!deepQuery(cond.value);
      case "selectorGone": return !deepQuery(cond.value);
      case "urlMatches": return new RegExp(cond.value).test(location.href);
      case "textAppears": return (document.body ? document.body.innerText : "").indexOf(cond.value) !== -1;
      case "jsTrue": return !!(new Function("return (" + cond.value + ");"))();
      default: return false;
    }
  }

  // Returns the index of the first condition that holds, or -1.
  function checkAny(conds) {
    for (let i = 0; i < conds.length; i++) {
      try { if (check(conds[i])) { return i; } } catch (e) { /* invalid selector/regex: treat as false */ }
    }
    return -1;
  }

  // MARK: Points ---------------------------------------------------------------

  function elementAtPoint(x, y) {
    let el = document.elementFromPoint(x, y);
    // Descend into open shadow roots and same-origin iframes; x and y follow into each frame.
    for (;;) {
      if (el && el.shadowRoot) {
        const inner = el.shadowRoot.elementFromPoint(x, y);
        if (inner && inner !== el) { el = inner; continue; }
      }
      if (el && el.tagName === "IFRAME") {
        try {
          const off = el.getBoundingClientRect();
          const doc = el.contentDocument;
          if (doc) {
            const fx = x - off.left - el.clientLeft, fy = y - off.top - el.clientTop;
            const inner = doc.elementFromPoint(fx, fy);
            if (inner) { el = inner; x = fx; y = fy; continue; }
          }
        } catch (e) {}
      }
      break;
    }
    return describe(el);
  }

  // MARK: Input (#5) -------------------------------------------------------------
  // iOS has no public API for native touch/key synthesis, so these dispatch DOM events.
  // They are isTrusted == false; sites that check isTrusted need a handoff to the user (#10).
  // Typing uses execCommand('insertText'), which does produce trusted beforeinput/input events.

  function describe(el) {
    if (!el) { return null; }
    return { ref: refFor(el), tag: el.tagName.toLowerCase(), name: accessibleName(el), role: el.getAttribute("role") || implicitRole(el) };
  }

  function isAncestorOrSelf(a, b) {
    // True if a contains b, crossing shadow roots and same-origin frames.
    for (let n = b; n; ) {
      if (n === a) { return true; }
      if (n.parentNode) { n = n.parentNode; }
      else if (n.host) { n = n.host; }
      else if (n.defaultView && n.defaultView.frameElement) { n = n.defaultView.frameElement; }
      else { return false; }
    }
    return false;
  }

  function labelTarget(hit) {
    // A click on a <label> activates its control.
    const label = hit && hit.closest && hit.closest("label");
    return label && label.control ? label.control : null;
  }

  function frameDocAt(x, y) {
    // The innermost document under (x, y) plus the point in its coordinates.
    let doc = document, px = x, py = y;
    for (;;) {
      const el = doc.elementFromPoint(px, py);
      if (el && el.tagName === "IFRAME") {
        try {
          const r = el.getBoundingClientRect();
          if (el.contentDocument) { px -= r.left + el.clientLeft; py -= r.top + el.clientTop; doc = el.contentDocument; continue; }
        } catch (e) {}
      }
      return { doc, x: px, y: py };
    }
  }

  function hitTest(x, y) {
    const f = frameDocAt(x, y);
    let el = f.doc.elementFromPoint(f.x, f.y);
    while (el && el.shadowRoot) {
      const inner = el.shadowRoot.elementFromPoint(f.x, f.y);
      if (!inner || inner === el) { break; }
      el = inner;
    }
    return el;
  }

  // Resolves a target to an element and a point (top viewport CSS px) at its centre,
  // scrolling it into view first. Reports an element covering that point.
  function prepare(target) {
    let el = null;
    if (target.ref) {
      el = resolve(target.ref);
      if (!el) { return { ok: false, error: missing(target.ref) }; }
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
      const r = rectOf(el);
      if (r.width === 0 && r.height === 0) { return { ok: false, error: "Element " + target.ref + " is not visible" }; }
      // Use a point inside the visible part of the element.
      const vx1 = Math.max(r.x, 0), vy1 = Math.max(r.y, 0);
      const vx2 = Math.min(r.x + r.width, window.innerWidth), vy2 = Math.min(r.y + r.height, window.innerHeight);
      if (vx2 <= vx1 || vy2 <= vy1) { return { ok: false, error: "Element " + target.ref + " is outside the viewport" }; }
      const x = (vx1 + vx2) / 2, y = (vy1 + vy2) / 2;
      const hit = hitTest(x, y);
      if (hit && !isAncestorOrSelf(el, hit) && !isAncestorOrSelf(hit, el) && labelTarget(hit) !== el) {
        return { ok: false, covered: true, x, y, target: describe(el), covering: describe(hit),
                 error: "Element " + target.ref + " is covered by " + summarize(describe(hit)) };
      }
      return { ok: true, x, y, target: describe(el) };
    }
    const x = Number(target.x), y = Number(target.y);
    if (!(x >= 0 && y >= 0 && x <= window.innerWidth && y <= window.innerHeight)) {
      return { ok: false, error: "Point (" + x + ", " + y + ") is outside the viewport" };
    }
    el = hitTest(x, y);
    if (!el) { return { ok: false, error: "No element at (" + x + ", " + y + ")" }; }
    return { ok: true, x, y, target: describe(el) };
  }

  function summarize(d) {
    if (!d) { return "another element"; }
    return "[" + d.ref + "] " + (d.role || d.tag) + (d.name ? " " + JSON.stringify(d.name) : "");
  }

  function elementForAction(target, x, y) {
    if (target && target.ref) { return resolve(target.ref); }
    return hitTest(x, y);
  }

  function localPoint(el, x, y) {
    const off = frameOffset(el.ownerDocument.defaultView);
    return { x: x - off.x, y: y - off.y };
  }

  function mouseInit(el, x, y, button, buttons, detail) {
    const p = localPoint(el, x, y);
    const view = el.ownerDocument.defaultView;
    return { bubbles: true, cancelable: true, composed: true, view, clientX: p.x, clientY: p.y,
             screenX: p.x, screenY: p.y, button, buttons, detail, pointerId: 1, pointerType: "mouse", isPrimary: true };
  }

  function fire(el, Type, type, init) {
    const view = el.ownerDocument.defaultView;
    const Ctor = view[Type] || window[Type];
    return el.dispatchEvent(new Ctor(type, init));
  }

  function hover(target) {
    const p = prepare(target);
    if (!p.ok && !p.covered) { return p; }
    const el = elementForAction(target, p.x, p.y);
    const init = mouseInit(el, p.x, p.y, 0, 0, 0);
    fire(el, "PointerEvent", "pointerover", init);
    fire(el, "PointerEvent", "pointerenter", Object.assign({}, init, { bubbles: false }));
    fire(el, "MouseEvent", "mouseover", init);
    fire(el, "MouseEvent", "mouseenter", Object.assign({}, init, { bubbles: false }));
    fire(el, "PointerEvent", "pointermove", init);
    fire(el, "MouseEvent", "mousemove", init);
    return { ok: true, x: p.x, y: p.y, target: describe(el) };
  }

  function click(target, button, clickCount) {
    const p = prepare(target);
    if (!p.ok) { return p; }
    const el = elementForAction(target, p.x, p.y);
    const btn = button === "right" ? 2 : button === "middle" ? 1 : 0;
    const btns = btn === 2 ? 2 : btn === 1 ? 4 : 1;
    const count = Math.max(1, clickCount || 1);
    hover(target.ref ? target : { x: p.x, y: p.y });
    for (let i = 1; i <= count; i++) {
      const down = mouseInit(el, p.x, p.y, btn, btns, i);
      const up = mouseInit(el, p.x, p.y, btn, 0, i);
      const pdOK = fire(el, "PointerEvent", "pointerdown", down);
      const mdOK = pdOK ? fire(el, "MouseEvent", "mousedown", down) : false;
      if (mdOK) {
        const focusable = el.closest("a[href], button, input, select, textarea, [tabindex], [contenteditable]") || el;
        if (typeof focusable.focus === "function") { focusable.focus({ preventScroll: true }); }
      }
      fire(el, "PointerEvent", "pointerup", up);
      fire(el, "MouseEvent", "mouseup", up);
      if (btn === 0) {
        try { fire(el, "MouseEvent", "click", up); }
        catch (e) { if (typeof el.click === "function") { el.click(); } }
      } else if (btn === 2) {
        fire(el, "MouseEvent", "contextmenu", up);
      } else {
        fire(el, "MouseEvent", "auxclick", up);
      }
    }
    if (count === 2 && btn === 0) { fire(el, "MouseEvent", "dblclick", mouseInit(el, p.x, p.y, 0, 0, 2)); }
    return { ok: true, x: p.x, y: p.y, target: describe(el) };
  }

  function editableOf(el) {
    if (!el) { return null; }
    if (el.tagName === "INPUT" || el.tagName === "TEXTAREA") { return el; }
    if (el.isContentEditable) { return el; }
    const inner = el.querySelector && el.querySelector("input, textarea, [contenteditable]");
    return inner || null;
  }

  function nativeSetValue(el, value) {
    const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const view = el.ownerDocument.defaultView;
    const realProto = el.tagName === "TEXTAREA" ? view.HTMLTextAreaElement.prototype : view.HTMLInputElement.prototype;
    const desc = Object.getOwnPropertyDescriptor(realProto, "value") || Object.getOwnPropertyDescriptor(proto, "value");
    desc.set.call(el, value);
    el.dispatchEvent(new view.Event("input", { bubbles: true }));
    el.dispatchEvent(new view.Event("change", { bubbles: true }));
  }

  function valueText(el) { return el.isContentEditable ? el.textContent : el.value; }

  function type(ref, text, clearFirst, submit) {
    let el;
    if (ref) {
      const p = prepare({ ref });
      if (!p.ok && !p.covered) { return p; }
      el = editableOf(resolve(ref));
      if (!el) { return { ok: false, error: "Element " + ref + " is not editable" }; }
      el.focus({ preventScroll: true });
    } else {
      el = editableOf(deepActiveElement());
      if (!el) { return { ok: false, error: "No focused editable element; pass a ref" }; }
    }
    const doc = el.ownerDocument;
    if (clearFirst) {
      if (el.select) { el.select(); } else { doc.execCommand("selectAll", false); }
      if (valueText(el)) { doc.execCommand("delete", false); }
      if (valueText(el) && !el.isContentEditable) { nativeSetValue(el, ""); }
    } else if (el.setSelectionRange && typeof el.value === "string") {
      try { el.setSelectionRange(el.value.length, el.value.length); } catch (e) { /* type=email etc. */ }
    }
    const before = valueText(el) || "";
    let method = "insertText";
    let ok = false;
    try { ok = doc.execCommand("insertText", false, text); } catch (e) { ok = false; }
    if (!ok || (valueText(el) || "") === before && text.length) {
      method = "nativeSetter";
      if (el.isContentEditable) { el.textContent = before + text; el.dispatchEvent(new InputEvent("input", { bubbles: true })); }
      else { nativeSetValue(el, before + text); }
    }
    let effect = null;
    if (submit) {
      const pr = press({ key: "Enter", ctrl: false, alt: false, shift: false, meta: false });
      effect = pr.effect || "pressed Enter";
    }
    return { ok: true, method, effect, target: describe(el) };
  }

  // The current value of a field (or the focused one), for checking what typing left (#50).
  function fieldValue(ref) {
    const base = ref ? resolve(ref) : deepActiveElement();
    reresolved = [];
    if (!base) { return { ok: false }; }
    if (base.tagName === "SELECT") {
      const o = base.selectedOptions && base.selectedOptions[0];
      return { ok: true, kind: "select", label: o ? (o.label || o.text) : "", value: base.value };
    }
    const el = editableOf(base);
    if (!el) { return { ok: false }; }
    const v = valueText(el) || "";
    if (isSecretField(el) || el.hasAttribute("data-oak-secret")) { return { ok: true, kind: "text", secret: true, length: v.length }; }
    return { ok: true, kind: "text", value: v.length > 500 ? v.slice(-500) : v };
  }

  const KEY_CODES = {
    Enter: "Enter", Tab: "Tab", Escape: "Escape", Backspace: "Backspace", Delete: "Delete", Space: "Space",
    ArrowUp: "ArrowUp", ArrowDown: "ArrowDown", ArrowLeft: "ArrowLeft", ArrowRight: "ArrowRight",
    Home: "Home", End: "End", PageUp: "PageUp", PageDown: "PageDown",
  };

  function focusables(doc) {
    return Array.from(doc.querySelectorAll("a[href], button, input, select, textarea, [tabindex], [contenteditable]"))
      .filter(e => !e.disabled && e.tabIndex >= 0 && e.getClientRects().length && (e.type || "") !== "hidden");
  }

  function press(combo) {
    // combo: {key, ctrl, alt, shift, meta}
    const el = deepActiveElement() || document.body;
    const view = el.ownerDocument.defaultView;
    const key = combo.key === "Space" ? " " : combo.key;
    const code = KEY_CODES[combo.key] || (key.length === 1 ? (/[a-z]/i.test(key) ? "Key" + key.toUpperCase() : /[0-9]/.test(key) ? "Digit" + key : "") : key);
    const init = { key, code, bubbles: true, cancelable: true, composed: true,
                   ctrlKey: !!combo.ctrl, altKey: !!combo.alt, shiftKey: !!combo.shift, metaKey: !!combo.meta };
    const notCancelled = el.dispatchEvent(new view.KeyboardEvent("keydown", init));
    if (key.length === 1 && !combo.ctrl && !combo.meta) { el.dispatchEvent(new view.KeyboardEvent("keypress", init)); }
    let effect = null;
    if (notCancelled) {
      const mod = combo.ctrl || combo.meta;
      const doc = el.ownerDocument;
      if (combo.key === "Enter" && !mod) {
        if (el.tagName === "TEXTAREA" || el.isContentEditable) { doc.execCommand("insertLineBreak"); effect = "newline"; }
        else if (el.form && el.tagName !== "BUTTON") {
          if (typeof el.form.requestSubmit === "function") { el.form.requestSubmit(); } else { el.form.submit(); }
          effect = "submitted form";
        } else if (el.tagName === "A" || el.tagName === "BUTTON" || el.getAttribute("role") === "button") { el.click(); effect = "activated"; }
      } else if (combo.key === "Tab") {
        const list = focusables(doc);
        const i = list.indexOf(el);
        const next = list[(i + (combo.shift ? -1 : 1) + list.length) % list.length];
        if (next) { next.focus(); effect = "focus moved"; }
      } else if (mod && key.toLowerCase() === "a") {
        if (el.select) { el.select(); } else { doc.execCommand("selectAll"); }
        effect = "selected all";
      } else if (combo.key === "Backspace" || combo.key === "Delete") {
        doc.execCommand(combo.key === "Backspace" ? "delete" : "forwardDelete"); effect = "deleted";
      } else if (combo.key === "Space" && (el.tagName === "BUTTON" || el.type === "checkbox" || el.type === "radio")) {
        el.click(); effect = "activated";
      } else if (key.length === 1 && !mod && editableOf(el) === el) {
        doc.execCommand("insertText", false, key); effect = "inserted";
      }
    }
    el.dispatchEvent(new view.KeyboardEvent("keyup", init));
    return { ok: true, effect, target: describe(el) };
  }

  function scrollAction(ref, dx, dy) {
    let el = ref ? resolve(ref) : null;
    if (ref && !el) { return { ok: false, error: missing(ref) }; }
    if (!el) { el = document.scrollingElement || document.documentElement; }
    else {
      // Scroll the nearest scrollable ancestor of the element.
      let n = el;
      while (n && n !== document.body && !(n.scrollHeight > n.clientHeight + 1 && /(auto|scroll)/.test(getComputedStyle(n).overflowY)) &&
             !(n.scrollWidth > n.clientWidth + 1 && /(auto|scroll)/.test(getComputedStyle(n).overflowX))) {
        n = n.parentElement;
      }
      el = n && n !== document.body ? n : (document.scrollingElement || document.documentElement);
    }
    const bx = el.scrollLeft, by = el.scrollTop;
    el.scrollBy({ left: dx, top: dy, behavior: "instant" });
    return { ok: true, moved: el.scrollLeft !== bx || el.scrollTop !== by, scrollX: Math.round(el.scrollLeft), scrollY: Math.round(el.scrollTop) };
  }

  function matchOption(el, option) {
    const want = String(option).trim().toLowerCase();
    const opts = Array.from(el.options);
    return opts.find(o => o.value === option) || opts.find(o => (o.label || o.text).trim().toLowerCase() === want) ||
      opts.find(o => (o.label || o.text).trim().toLowerCase().includes(want));
  }

  function selectOption(ref, option) {
    const el = resolve(ref);
    if (!el) { return { ok: false, error: missing(ref) }; }
    if (el.tagName !== "SELECT") { return { ok: false, error: "Element " + ref + " is not a <select>; click it instead" }; }
    const opts = Array.from(el.options);
    const match = matchOption(el, option);
    if (!match) {
      return { ok: false, error: "No option matching " + JSON.stringify(option) + ". Options: " +
        opts.slice(0, 30).map(o => JSON.stringify(o.label || o.text)).join(", ") };
    }
    el.focus({ preventScroll: true });
    const view = el.ownerDocument.defaultView;
    const desc = Object.getOwnPropertyDescriptor(view.HTMLSelectElement.prototype, "value");
    desc.set.call(el, match.value);
    el.dispatchEvent(new view.Event("input", { bubbles: true }));
    el.dispatchEvent(new view.Event("change", { bubbles: true }));
    return { ok: true, selected: match.label || match.text, target: describe(el) };
  }

  // MARK: Confirmation checks (#15) ----------------------------------------------
  // `actionInfo` describes what an input action would trigger; Swift decides whether to ask.

  const CONTROLS = "a, button, summary, option, select, textarea, input:not([type=hidden]), [onclick], " +
    ["button", "link", "menuitem", "menuitemcheckbox", "menuitemradio", "option", "tab", "switch", "checkbox", "radio", "treeitem"]
      .map(r => "[role=" + r + "]").join(", ");
  const BUTTONS = "button, input[type=submit], input[type=image], input[type=button], [role=button]";
  const AFFIRMATIVE = /^(ok|okay|yes|sure|continue|confirm|submit|proceed|done|next|はい|続ける|次へ|実行|确定|確定|继续|繼續|是)$/i;
  const SEARCH = /(^|[^\p{L}])(q|query|search|searches|find|filter|keywords?|lookup)([^\p{L}]|$)|検索|探す|絞り込|搜索|搜尋|查找|검색|buscar|suche|recherche|cerca/iu;
  const HINT_NOISE = new Set(["btn", "button", "icon", "icons", "svg", "img", "image", "css", "the", "link", "item", "action", "actions"]);

  function attr(el, name) { return Element.prototype.getAttribute.call(el, name) || ""; }

  function isTextField(el) {
    if (el.tagName === "TEXTAREA") { return true; }
    if (el.tagName === "INPUT") { return ["textbox", "searchbox", "spinbutton"].includes(implicitRole(el)); }
    return el.isContentEditable && !el.matches("a, button, [role=button]");
  }

  function closestDeep(el, selector) {
    for (let n = el; n; n = n.getRootNode().host) {
      const found = n.closest(selector);
      if (found) { return found; }
    }
    return null;
  }

  function pointerAncestor(el) {
    let out = null;
    for (let n = el; n && n.tagName !== "BODY" && n.tagName !== "HTML"; n = n.parentElement || n.getRootNode().host) {
      if (n.ownerDocument.defaultView.getComputedStyle(n).cursor !== "pointer") { break; }
      out = n;
    }
    return out;
  }

  function words(s) {
    return s.replace(/([a-z])([A-Z])/g, "$1 $2").replace(/[^\p{L}]+/gu, " ").trim();
  }

  // What the markup of an icon-only control says about it.
  function markupHints(el) {
    const parts = [];
    for (const n of [el, ...Array.from(el.querySelectorAll("*")).slice(0, 12)]) {
      for (const a of ["id", "class", "name", "title", "data-testid", "data-test", "data-action", "data-icon", "href", "xlink:href"]) {
        if (n === el && a === "href") { continue; }
        parts.push(attr(n, a));
      }
      if (n.tagName.toLowerCase() === "title") { parts.push(n.textContent); }
    }
    return words(parts.join(" ")).split(" ").filter(w => w.length > 2 && !HINT_NOISE.has(w.toLowerCase())).join(" ");
  }

  function inputsOf(form, root) {
    return Array.from(root.querySelectorAll("input, textarea, select")).filter(i => !form || i.form === form);
  }

  function hasPaymentFields(form, root) {
    return inputsOf(form, root).some(i => (i.getAttribute("type") || "").toLowerCase() !== "hidden" &&
      (/\bcc-(number|csc|exp)/.test(attr(i, "autocomplete")) || /card.?(number|num|no)\b|cvc|cvv|security.?code/i.test(attr(i, "name") + " " + i.id)));
  }

  function isSearchField(el) {
    const role = attr(el, "role");
    return attr(el, "type").toLowerCase() === "search" || ["searchbox", "combobox", "listbox"].includes(role) ||
      !!attr(el, "aria-autocomplete") || !!closestDeep(el, "[role=search], search") ||
      SEARCH.test([attr(el, "name"), el.id, attr(el, "placeholder"), accessibleName(el)].map(words).join(" "));
  }

  function isSearchForm(form) {
    return !!closestDeep(form, "[role=search], search") ||
      inputsOf(form, form.getRootNode()).some(i => isTextField(i) && isSearchField(i));
  }

  function formOf(el) { return el.form && el.form.nodeType === 1 ? el.form : el.closest("form"); }

  function submits(el) {
    const type = el.tagName === "BUTTON" ? (attr(el, "type").toLowerCase() || "submit") : el.tagName === "INPUT" ? attr(el, "type").toLowerCase() : "";
    return type === "submit" || type === "image";
  }

  // The link, button or clickable area that a click on `el` activates.
  function describeControl(el, out) {
    let control = closestDeep(el, CONTROLS);
    if (control && (control.tagName === "BODY" || control.tagName === "HTML")) { control = null; }
    const semantic = !!control;
    control = control || pointerAncestor(el);
    const node = control || el;
    if (isTextField(node) || isTextField(el) || node.tagName === "SELECT") { return; }
    if (!control && textOf(node).trim().length > NAME_MAX) { return; }
    const buttonLike = node.matches(BUTTONS + ", summary, [role=menuitem]");
    const names = [accessibleName(node), node.title];
    if (buttonLike) { names.push(clip(textOf(node), 300), node.tagName === "INPUT" ? node.value : ""); }
    out.names.push(...names);

    const href = attr(node, "href"), form = formOf(node);
    if (node.tagName === "A" && href) { out.urls.push(href); }
    if (form && submits(node)) {
      out.urls.push(attr(node, "formaction") || attr(form, "action"));
      if (hasPaymentFields(form, form.getRootNode())) { out.payment = true; }
    }
    const affirmative = AFFIRMATIVE.test(names[0].trim());
    if (affirmative && !form && hasPaymentFields(null, node.getRootNode())) { out.payment = true; }
    const dialog = closestDeep(node, "dialog, [role=dialog], [role=alertdialog], [aria-modal=true]");
    if (affirmative && dialog && textOf(dialog).length <= 400) { out.context.push(textOf(dialog)); }

    const bare = names.every(n => /^[x×✕✖✗⨯⌫\s]*$/i.test(n || ""));
    if (!bare) { return; }
    if (!semantic && !(node.tagName.includes("-") && !node.shadowRoot)) { return; }
    if (["checkbox", "radio", "range", "file", "color"].includes(attr(node, "type").toLowerCase()) || node.tagName === "OPTION") { return; }
    const hints = markupHints(node);
    if (hints) { out.names.push(hints); return; }
    const closesDialog = names.some(n => (n || "").trim()) && dialog;
    if ((node.tagName === "A" && href) || closesDialog || (form && submits(node) && isSearchForm(form))) { return; }
    out.unclear = true;
  }

  // What Enter in a field would submit: the form's default button, or without a form the buttons beside it.
  function describeSubmission(el, out, newlineOnly) {
    const multiline = el.tagName === "TEXTAREA" || el.isContentEditable;
    if (multiline && newlineOnly) { return; }
    const form = formOf(el), root = el.getRootNode();
    let buttons = [];
    if (form) {
      const all = Array.from(root.querySelectorAll(BUTTONS)).filter(b => formOf(b) === form);
      const first = all.find(submits);
      buttons = first ? [first] : all;
      out.urls.push(attr(form, "action"));
      if (hasPaymentFields(form, root)) { out.payment = true; }
    } else {
      for (let n = el.parentElement, i = 0; n && n.tagName !== "BODY" && i < 5 && !buttons.length; n = n.parentElement, i++) {
        buttons = Array.from(n.querySelectorAll(BUTTONS));
      }
    }
    for (const b of buttons.slice(0, 8)) { describeControl(b, out); }
    if (isSearchField(el) || (form && isSearchForm(form))) { out.unclear = false; return; }
    if (buttons.length || multiline) { return; }
    const plainGet = form && attr(form, "action") && (attr(form, "method") || "get").toLowerCase() === "get";
    out.names.push(accessibleName(el));
    if (!plainGet) { out.unclear = true; }
  }

  // A frame whose document this one can't read; Swift continues in that frame.
  function isOpaqueFrame(el) {
    if (!["IFRAME", "FRAME", "OBJECT", "EMBED"].includes(el.tagName)) { return false; }
    try { return !el.contentDocument; } catch (e) { return true; }
  }

  function frameBox(el, x, y) {
    const r = rectOf(el), s = el.ownerDocument.defaultView.getComputedStyle(el);
    const px = v => parseFloat(v) || 0;
    const sx = r.width / el.offsetWidth || 1, sy = r.height / el.offsetHeight || 1;
    const box = { width: el.clientWidth - px(s.paddingLeft) - px(s.paddingRight), height: el.clientHeight - px(s.paddingTop) - px(s.paddingBottom) };
    if (x !== undefined) {
      box.x = (x - r.x) / sx - el.clientLeft - px(s.paddingLeft);
      box.y = (y - r.y) / sy - el.clientTop - px(s.paddingTop);
    }
    return box;
  }

  // action: { kind: click|submit|newline|enter|space|delete|character|option, ref | x, y, option, box }
  function actionInfo(action) {
    const box = action.box;
    if (box && (Math.abs(window.innerWidth - box.width) > 2 || Math.abs(window.innerHeight - box.height) > 2)) { return { skip: true }; }
    const out = { names: [], context: [], urls: [], payment: false, unclear: false, deletes: false, shortcut: false };
    let el = null, point = null;
    if (action.ref) {
      el = resolve(action.ref);
      if (!el) { return out; }
      const p = prepare({ ref: action.ref });
      if (p.ok) { point = p; }
    } else if (action.x !== undefined) {
      point = { x: action.x, y: action.y };
    } else {
      el = deepActiveElement();
    }
    const hit = point && hitTest(point.x, point.y);

    if (action.kind === "option") {
      const option = el && el.tagName === "SELECT" && matchOption(el, action.option);
      if (option) { out.names.push(option.label || option.text); }
      return out;
    }
    if (action.kind === "click") {
      for (const e of new Set([el, hit, labelTarget(hit), labelTarget(el)])) {
        if (!e) { continue; }
        if (!isOpaqueFrame(e)) { describeControl(e, out); }
        else if (point) { out.frame = frameBox(e, point.x, point.y); }
        else { out.unclear = true; }
      }
      return out;
    }

    el = el || hit;
    if (el && isOpaqueFrame(el)) { out.frame = point ? frameBox(el, point.x, point.y) : frameBox(el); return out; }
    const idle = !el || ["BODY", "HTML", "IFRAME"].includes(el.tagName);
    const field = !idle && isTextField(el);
    switch (action.kind) {
      case "submit": case "newline": {
        const target = !idle && editableOf(el);
        if (target) { describeSubmission(target, out, action.kind === "newline"); }
        break;
      }
      case "enter":
        if (idle) { break; }
        if (field || (el.form && el.tagName !== "BUTTON")) { describeSubmission(el, out, false); }
        if (!field && !["checkbox", "radio"].includes(el.type)) { describeControl(el, out); }
        break;
      case "space": if (!idle && !field) { describeControl(el, out); } break;
      case "delete": out.deletes = !field; break;
      case "character":
        out.shortcut = !field && !(el && (el.tagName === "SELECT" || ["listbox", "combobox", "option"].includes(attr(el, "role"))));
        break;
    }
    return out;
  }

  // A cheap signature of the page used to detect "no effect" actions (#9 no-progress).
  function pageState() {
    const body = document.body;
    const text = body ? body.innerText : "";
    const a = deepActiveElement();
    return {
      url: location.href,
      t: performance.now(),
      origin: performance.timeOrigin,
      sig: text.length + ":" + document.getElementsByTagName("*").length + ":" +
        (text ? hashString(text.slice(0, 20000)) : 0) + ":" + hashString(formValues()),
      focused: a && a !== document.body ? describe(a) : null,
    };
  }

  // Batched pre-action snapshot: marks DOM state for change diffing and returns pageState in one IPC.
  function beginAction() {
    markChanges();
    return pageState();
  }

  // Batched post-action settle + diff: awaits quiet, then returns after-state, changes, and reresolved refs in one IPC.
  async function finishAction(since, origin, beforeSig, idleMs, maxMs, maxChangeLines) {
    const q = await quiet(since, origin, idleMs, maxMs);
    const after = pageState();
    const domChanged = beforeSig != null && after.sig !== beforeSig;
    const changeLines = (domChanged && origin === after.origin) ? (changes(maxChangeLines) || []) : [];
    const reresolvedRefs = takeReresolved();
    return { quiet: q, after, changes: changeLines, reresolved: reresolvedRefs };
  }

  function formValues() {
    let s = "";
    for (const f of document.querySelectorAll("input, textarea, select")) {
      s += (f.type === "checkbox" || f.type === "radio") ? (f.checked ? "1" : "0") : (isSecretField(f) ? String(f.value.length) : f.value);
      s += "|";
    }
    return s;
  }

  function hashString(s) {
    let h = 5381;
    for (let i = 0; i < s.length; i++) { h = ((h << 5) + h + s.charCodeAt(i)) | 0; }
    return h;
  }

  // MARK: Secrets (#11) ---------------------------------------------------------
  // The secret arrives as a callAsyncJavaScript argument and is never returned.

  function secretTargetInfo(ref) {
    const el = resolve(ref, true);
    if (!el) { return { ok: false, error: "No element with ref " + ref + " (take a new snapshot)" }; }
    const editable = editableOf(el);
    if (!editable || editable.isContentEditable) { return { ok: false, error: "Element " + ref + " is not a text input" }; }
    return { ok: true, host: location.host, hostname: location.hostname, type: (editable.getAttribute("type") || "text").toLowerCase() };
  }

  function fillSecret(ref, secret, submitRef, expectedHost) {
    if (location.host !== expectedHost) { return { ok: false, error: "The page changed before the secret could be filled" }; }
    const target = resolve(ref, true);
    const el = target && editableOf(target);
    if (!el || el.isContentEditable) { return { ok: false, error: "The input is no longer on the page" }; }
    el.scrollIntoView({ block: "center", behavior: "instant" });
    el.focus({ preventScroll: true });
    el.setAttribute("data-oak-secret", "");
    if (el.select) { el.select(); }
    const doc = el.ownerDocument;
    let ok = false;
    try { ok = doc.execCommand("insertText", false, secret); } catch (e) { ok = false; }
    if (!ok || el.value !== secret) { nativeSetValue(el, secret); }
    let submitted = false;
    if (submitRef) {
      const btn = resolve(submitRef, true);
      if (btn) {
        const r = click({ ref: submitRef }, "left", 1);
        submitted = !!r.ok;
        if (!submitted && typeof btn.click === "function") { btn.click(); submitted = true; }
      }
    }
    secret = null;
    return { ok: true, submitted };
  }

  // Whether a filled secret is on the page, and whether `ref` contains one (or is inside its form).
  function secretGuard(ref) {
    const filled = [];
    const scan = (root) => {
      for (const el of root.querySelectorAll("[data-oak-secret]")) {
        if ((el.value || el.textContent || "").length > 0) { filled.push(el); }
      }
      for (const host of root.querySelectorAll("*")) {
        if (host.shadowRoot) { scan(host.shadowRoot); }
        if (host.tagName === "IFRAME" || host.tagName === "FRAME") {
          // Frame access can throw during navigation. Keep scanning the other roots.
          try {
            const doc = host.contentDocument;
            if (doc) { scan(doc); }
          } catch (error) {
            if (error.name !== "SecurityError") { throw error; }
          }
        }
      }
    };
    scan(document);
    const out = { hasSecret: filled.length > 0, targetContainsSecret: false, visibleNonPassword: false };
    for (const el of filled) {
      const isPassword = (el.getAttribute("type") || "").toLowerCase() === "password";
      if (!isPassword && inViewport(rectOf(el))) { out.visibleNonPassword = true; }
    }
    if (ref) {
      const t = resolve(ref, true);
      if (t) {
        out.targetContainsSecret = filled.some(el => isAncestorOrSelf(t, el) || (el.form && (t === el.form || isAncestorOrSelf(t, el.form))));
      }
    } else {
      // Page-level read: innerText skips input values, but contenteditable secrets would show.
      out.targetContainsSecret = filled.some(el => el.isContentEditable);
    }
    return out;
  }

  // MARK: Frames (#52) ----------------------------------------------------------
  // A frame its parent can't reach into (cross-origin) registers with the app, which then runs
  // helpers in it directly. Only the oak world can see the `oakFrame` handler. `frameKey` tells
  // the same frame's registrations apart from a new document's.

  const frameKey = Math.random().toString(36).slice(2) + Date.now().toString(36);

  function frameIsReachable() {
    if (window === window.top) { return true; }
    try { void window.parent.document.documentElement; return true; } catch (e) { return false; }
  }

  function frameState() {
    return { key: frameKey, url: location.href, origin: location.origin, title: document.title };
  }

  if (!frameIsReachable()) {
    try { window.webkit.messageHandlers.oakFrame.postMessage({ key: frameKey, url: location.href }); } catch (e) {}
  }

  function selectedTextIn(win) {
    try {
      const doc = win.document;
      const active = deepActiveElement(doc);
      if (active && (active.tagName === "INPUT" || active.tagName === "TEXTAREA")) {
        if (isSecretField(active) || active.hasAttribute("data-oak-secret")) { return ""; }
        const start = active.selectionStart, end = active.selectionEnd;
        if (typeof start === "number" && typeof end === "number" && end > start) {
          return String(active.value || "").slice(start, end);
        }
      }
      const sel = win.getSelection ? win.getSelection() : null;
      if (sel && !sel.isCollapsed) {
        const anchor = sel.anchorNode && (sel.anchorNode.nodeType === 1 ? sel.anchorNode : sel.anchorNode.parentElement);
        if (anchor && anchor.closest && anchor.closest("[data-oak-secret], input[type=password]")) { return ""; }
        const text = sel.toString();
        if (text && text.trim()) { return text; }
      }
      const frames = doc.querySelectorAll("iframe, frame");
      for (const f of frames) {
        try {
          if (f.contentWindow) {
            const inner = selectedTextIn(f.contentWindow);
            if (inner && inner.trim()) { return inner; }
          }
        } catch (e) {}
      }
    } catch (e) {}
    return "";
  }

  function selectedText(maxChars) {
    const limit = maxChars || 2000;
    const raw = selectedTextIn(window).replace(/\r\n/g, "\n").trim();
    if (!raw) { return { text: "", truncated: false }; }
    const truncated = raw.length > limit;
    return { text: truncated ? raw.slice(0, limit) : raw, truncated };
  }

  Object.defineProperty(window, "__oak", {
    value: Object.freeze({
      version: 1,
      refFor, resolve, rectOf, inViewport, accessibleName, implicitRole, isSecretField,
      deepActiveElement, deepQuery, snapshot, find, extract, readText, selectedText, checkAny, elementAtPoint, clip,
      prepare, hover, click, type, press, scroll: scrollAction, selectOption, pageState, quiet, markChanges, changes, takeReresolved, beginAction, finishAction, fieldValue, frameState, describe,
      secretTargetInfo, fillSecret, secretGuard,
    }),
    writable: false, configurable: false, enumerable: false,
  });
})();
