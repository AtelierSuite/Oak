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

  function refFor(el) {
    let ref = refByElement.get(el);
    if (!ref) {
      ref = "e" + (nextRef++);
      refByElement.set(el, ref);
      elementByRef.set(ref, new WeakRef(el));
    }
    return ref;
  }

  function resolve(ref) {
    const weak = elementByRef.get(String(ref));
    const el = weak && weak.deref();
    if (!el || !el.isConnected) {
      if (weak) { elementByRef.delete(String(ref)); }
      return null;
    }
    return el;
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

  function collect(options) {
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
      const interesting = role && (INTERACTIVE_ROLES.has(role) || LANDMARK_ROLES.has(role) || isHeading);
      if (!interesting || !visible(el, style)) { return { depth, pointer }; }
      const rect = rectOf(el);
      const inView = inViewport(rect);
      const zeroSize = rect.width === 0 && rect.height === 0;
      if (zeroSize && !LANDMARK_ROLES.has(role)) { return { depth, pointer }; }
      if (options.viewportOnly && !inView && !LANDMARK_ROLES.has(role)) { return { depth, pointer }; }
      const name = accessibleName(el);
      if (role === "clickable" && !name) { return { depth, pointer }; }
      const item = {
        ref: refFor(el), role, name, depth,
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
      if (isHeading) { item.level = parseInt(el.getAttribute("aria-level") || el.tagName.slice(1), 10) || 2; }
      if (role === "link" && options.includeHref) { item.href = clip(el.getAttribute("href"), 80); }
      if (isSecretField(el)) { item.secret = true; }
      out.push(item);
      return { depth: depth + 1, pointer };
    }

    function walk(root, depth, parentPointer) {
      // root: Document, ShadowRoot or Element whose children we visit.
      for (let c = root.firstElementChild; c; c = c.nextElementSibling) {
        if (visited > MAX_NODES) { return; }
        visit(c, depth, parentPointer);
      }
    }

    function visit(el, depth, parentPointer) {
      const tag = el.tagName;
      if (tag === "SCRIPT" || tag === "STYLE" || tag === "NOSCRIPT" || tag === "TEMPLATE" || tag === "HEAD") { return; }
      const r = consider(el, depth, parentPointer);
      if (r.skip) { return; }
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
    const header = [
      "Page: " + JSON.stringify(clip(document.title, 120)) + " " + location.href,
      "Viewport " + window.innerWidth + "x" + window.innerHeight +
        ", scroll " + Math.round(se.scrollLeft) + "," + Math.round(se.scrollTop) +
        " of " + se.scrollWidth + "x" + se.scrollHeight,
    ];
    if (options.dialog) { header.push("Pending dialog: " + options.dialog); }
    if (compact) { header.push("(compact: viewport only)"); }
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
      text: header.concat(lines).join("\n"),
      elements: elements,
      url: location.href,
      title: document.title,
      viewport: { width: window.innerWidth, height: window.innerHeight },
    };
  }

  // MARK: Text -----------------------------------------------------------------

  function cleanText(s) {
    return String(s || "")
      .replace(/[ \t ]+/g, " ")
      .split("\n").map(l => l.trim()).filter(Boolean).join("\n");
  }

  function readText(ref, maxChars) {
    let el;
    if (ref) {
      el = resolve(ref);
      if (!el) { throw new Error("No element with ref " + ref + " (take a new snapshot)"); }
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
    // Descend into open shadow roots and same-origin iframes.
    for (;;) {
      if (el && el.shadowRoot) {
        const inner = el.shadowRoot.elementFromPoint(x, y);
        if (inner && inner !== el) { el = inner; continue; }
      }
      if (el && el.tagName === "IFRAME") {
        try {
          const off = rectOf(el);
          const doc = el.contentDocument;
          if (doc) {
            const inner = doc.elementFromPoint(x - off.x - el.clientLeft, y - off.y - el.clientTop);
            if (inner) { el = inner; continue; }
          }
        } catch (e) {}
      }
      break;
    }
    if (!el) { return null; }
    return { ref: refFor(el), tag: el.tagName.toLowerCase(), name: accessibleName(el), role: el.getAttribute("role") || implicitRole(el) };
  }

  Object.defineProperty(window, "__oak", {
    value: Object.freeze({
      version: 1,
      refFor, resolve, rectOf, inViewport, accessibleName, implicitRole, isSecretField,
      deepActiveElement, deepQuery, snapshot, readText, checkAny, elementAtPoint, clip,
    }),
    writable: false, configurable: false, enumerable: false,
  });
})();
