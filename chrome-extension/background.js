// Tether for Chrome: lets the Tether app on this Mac open, read and use web pages when you ask from your phone.
// It talks only to that app. Tether checks risky clicks with you before they get here.

const HOST = "io.tethermac.chrome";
let port = null;

function connect() {
  if (port) return;
  try { port = chrome.runtime.connectNative(HOST); } catch { return; }
  port.onMessage.addListener(async (m) => {
    let r;
    try { r = await run(m); } catch (e) { r = { error: String(e?.message || e) }; }
    send({ id: m.id, ...r });
  });
  port.onDisconnect.addListener(() => { void chrome.runtime.lastError; port = null; });
}
function send(m) {
  let s = JSON.stringify(m);
  if (new TextEncoder().encode(s).length > 55000) m = { id: m.id, tab: m.tab, text: (m.text || "").slice(0, 12000) + "\n(Cut short.)" };
  port?.postMessage(m);
}
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.alarms.create("connect", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(connect);
connect();

const opened = async () => new Set((await chrome.storage.session.get("opened")).opened || []);
const remember = async (id) => { const o = await opened(); o.add(id); await chrome.storage.session.set({ opened: [...o] }); };
const isPage = (u) => /^https?:\/\//i.test(u || "");

async function current(id) {
  let t = id !== undefined ? await chrome.tabs.get(id).catch(() => null) : null;
  if (!t) [t] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!t) throw new Error("No page is open in Chrome.");
  if (!isPage(t.url)) throw new Error("That tab isn't a web page. Open one first.");
  return t;
}
async function settled(id, ms = 10000) {
  const end = Date.now() + ms;
  await new Promise((r) => setTimeout(r, 350));
  while (Date.now() < end) {
    const t = await chrome.tabs.get(id).catch(() => null);
    if (!t || t.status === "complete") break;
    await new Promise((r) => setTimeout(r, 200));
  }
  await new Promise((r) => setTimeout(r, 500));   // pages that draw themselves after loading
}
async function inPage(id, func, ...args) {
  const [r] = await chrome.scripting.executeScript({ target: { tabId: id }, func, args });
  if (r?.result === undefined || r.result === null) throw new Error("This page can't be read.");
  return r.result;
}

async function run(m) {
  if (m.do === "open") {
    if (!isPage(m.url)) throw new Error("Only web pages.");
    const mine = m.tab !== undefined && (await opened()).has(m.tab) ? await chrome.tabs.get(m.tab).catch(() => null) : null;
    const t = mine ? await chrome.tabs.update(mine.id, { url: m.url, active: true }) : await chrome.tabs.create({ url: m.url, active: true });
    await remember(t.id);
    await chrome.windows.update(t.windowId, { focused: true }).catch(() => {});
    await settled(t.id);
    return { tab: t.id };
  }
  const t = await current(m.tab);
  const site = new URL(t.url).hostname.replace(/^www\./, "");
  switch (m.do) {
    case "read": return { tab: t.id, text: await inPage(t.id, readPage) };
    case "describe": {
      const thing = await inPage(t.id, describe, m.ref);
      return thing.gone ? { tab: t.id } : { tab: t.id, thing: { ...thing, site } };
    }
    case "click": case "type": {
      // A click can open a new tab: follow it there.
      let born = null;
      const watch = (n) => { if (n.openerTabId === t.id) born = n.id; };
      chrome.tabs.onCreated.addListener(watch);
      try {
        const done = await inPage(t.id, m.do === "click" ? clickThing : typeThing, m.ref, m.was, m.text || "", !!m.enter);
        if (done.error) throw new Error(done.error);
        await new Promise((r) => setTimeout(r, 400));
      } finally {
        chrome.tabs.onCreated.removeListener(watch);
      }
      if (born !== null) await remember(born);
      await settled(born ?? t.id);
      return { tab: born ?? t.id };
    }
    case "scroll": await inPage(t.id, (down) => { scrollBy({ top: (down ? 0.85 : -0.85) * innerHeight }); return true; }, !!m.down); await settled(t.id, 2000); return { tab: t.id };
    case "back": await inPage(t.id, () => { history.back(); return true; }); await settled(t.id); return { tab: t.id };
    case "close":
      if (!(await opened()).has(t.id)) throw new Error("That tab was the person's own, so it stays open.");
      await chrome.tabs.remove(t.id);
      return {};
    default: throw new Error("Unknown request.");
  }
}

// ——— The functions below run inside the page, apart from the page's own scripts. ———

function readPage() {
  const T = (globalThis.__tether ??= { next: 1, things: new Map() });
  T.things = new Map();
  T.name = (e) => {
    const by = (e.getAttribute("aria-labelledby") || "").split(/\s+/).map((i) => i && document.getElementById(i)?.innerText).filter(Boolean).join(" ");
    const s = e.getAttribute("aria-label") || by || e.labels?.[0]?.innerText || (["submit", "button", "reset"].includes(e.type) && e.value) || (e.matches("input,textarea,select") ? "" : e.innerText) ||
      e.placeholder || e.title || e.alt || e.querySelector("img[alt]")?.alt || e.querySelector("title")?.textContent || e.name || "";
    return s.replace(/\s+/g, " ").trim().slice(0, 140);
  };
  T.field = (e) => e.isContentEditable || e.matches("textarea,input:not([type=button]):not([type=submit]):not([type=reset]):not([type=image]):not([type=checkbox]):not([type=radio]):not([type=file]):not([type=range]):not([type=color])");
  T.role = (e) => {
    const r = (e.getAttribute("role") || "").split(" ")[0];
    if (r) return r;
    if (e.matches("a")) return "link";
    if (T.field(e)) return e.type === "search" ? "searchbox" : "textbox";
    if (e.matches("input")) return { checkbox: "checkbox", radio: "option", file: "file", range: "slider" }[e.type] || "button";
    return { BUTTON: "button", SELECT: "menu", SUMMARY: "toggle" }[e.tagName] || "button";
  };
  T.mark = (e) => [T.role(e), T.name(e), e.href || "", e.type || "", e.form?.action || ""].join("|").slice(0, 600);
  const interactive = "a[href],button,input:not([type=hidden]),select,textarea,summary,[contenteditable=''],[contenteditable=true],[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=radio],[role=option],[role=switch],[role=combobox],[role=searchbox],[role=textbox]";
  const near = (r) => r.bottom > -100 && r.top < innerHeight * 1.8 && r.right > 0 && r.left < innerWidth && r.width > 0 && r.height > 0;
  const lines = [];
  let last = "", bytes = 0, seen = 0;
  const add = (s) => { if (s !== last) { lines.push(s); bytes += s.length; last = s; } };
  const walk = (node) => {
    for (const n of node.childNodes) {
      if (lines.length > 260 || bytes > 14000 || seen++ > 20000) return;
      if (n.nodeType === 3) {
        const s = n.textContent.replace(/\s+/g, " ").trim();
        if (s.length > 1) { const g = document.createRange(); g.selectNodeContents(n); if (near(g.getBoundingClientRect())) add(s.slice(0, 400)); }
        continue;
      }
      if (n.nodeType !== 1 || n.matches("script,style,noscript,template,svg") || n.getAttribute("aria-hidden") === "true") continue;
      if (n.checkVisibility && !n.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
      if (n.matches(interactive)) {
        const name = T.name(n);
        if (near(n.getBoundingClientRect()) && (name || T.field(n))) {
          const id = T.next++;
          T.things.set(id, n);
          const now = T.field(n) && n.type !== "password" && (n.isContentEditable ? n.innerText.trim() : n.value) ? ` (has "${String(n.isContentEditable ? n.innerText.trim() : n.value).slice(0, 60)}")` : n.checked || n.getAttribute("aria-checked") === "true" ? " (on)" : "";
          add(`[${id}] ${T.role(n)} "${name}"${now}`);
        }
        if (!T.field(n) && n.querySelector(interactive)) walk(n);
        continue;
      }
      if (/^H[1-4]$/.test(n.tagName) && !n.querySelector(interactive)) { if (near(n.getBoundingClientRect())) add("# " + n.innerText.replace(/\s+/g, " ").trim().slice(0, 200)); continue; }
      walk(n);
      if (n.shadowRoot) walk(n.shadowRoot);
    }
  };
  if (document.body) walk(document.body);
  const more = document.documentElement.scrollHeight - scrollY - innerHeight > 200 ? "\n(More below: scroll.)" : "";
  return `${document.title}\n${location.href.slice(0, 200)}\n${lines.join("\n")}${more}`;
}

function describe(ref) {
  const T = globalThis.__tether, e = T?.things.get(ref);
  if (!e?.isConnected) return { gone: true };
  const name = T.name(e), field = T.field(e), form = e.form || e.closest("form");
  const about = `${e.type || ""} ${e.autocomplete || ""} ${e.name || ""} ${e.id || ""} ${name}`.toLowerCase();
  const submits = e.matches("button:not([type]),button[type=submit],input[type=submit],input[type=image]") && !!form;
  const searchy = (x) => /\bsearch\b|^q$/.test((x || "").toLowerCase());
  const search = (field || submits) && (e.type === "search" || e.getAttribute("role") === "searchbox" || form?.getAttribute("role") === "search" || !!e.closest("[role=search]") || searchy(name) || searchy(e.name)) && (!form || form.method === "get");
  let scheme = "";
  // Only ordinary web URLs can follow the normal web-click policy.
  // Pass every other scheme to the Mac for an explicit decision.
  const href = e.closest("a[href],area[href]")?.getAttribute("href") ?? e.href;
  if (href != null) {
    try {
      const protocol = new URL(href, document.baseURI).protocol;
      if (protocol !== "http:" && protocol !== "https:") scheme = protocol;
    } catch { scheme = "invalid"; }
  }
  return { name, role: T.role(e), submits, field, search, download: e.hasAttribute("download"), scheme, mark: T.mark(e),
           secret: field && (e.type === "password" || /password|passcode|one-time-code|\botp\b|cc-|card ?number|cardnumber|\bcvv\b|\bcvc\b|security code|\bpin\b/.test(about)) };
}

function clickThing(ref, was) {
  const T = globalThis.__tether, e = T?.things.get(ref);
  if (!e?.isConnected) return { error: "That's gone. Read the page again." };
  if (T.mark(e) !== was) return { error: "That changed. Read the page again." };
  if (e.matches("input[type=file]")) return { error: "Tether doesn't upload files." };
  e.scrollIntoView({ block: "center" });
  const r = e.getBoundingClientRect(), at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: r.x + r.width / 2, clientY: r.y + r.height / 2, button: 0 };
  for (const k of ["pointerover", "pointerdown", "mousedown"]) e.dispatchEvent(new (k.startsWith("p") ? PointerEvent : MouseEvent)(k, at));
  e.focus?.({ preventScroll: true });
  for (const k of ["pointerup", "mouseup"]) e.dispatchEvent(new (k.startsWith("p") ? PointerEvent : MouseEvent)(k, at));
  e.click();
  return { ok: true };
}

function typeThing(ref, was, text, enter) {
  const T = globalThis.__tether, e = T?.things.get(ref);
  if (!e?.isConnected) return { error: "That's gone. Read the page again." };
  if (T.mark(e) !== was || !T.field(e)) return { error: "That changed. Read the page again." };
  if (e.type === "password") return { error: "Tether doesn't fill in passwords." };
  e.scrollIntoView({ block: "center" });
  e.focus();
  if (e.isContentEditable) {
    getSelection().selectAllChildren(e);
    document.execCommand("insertText", false, text.replace(/[\r\n]+/g, " "));
  } else {
    const proto = e.matches("textarea") ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, "value").set.call(e, e.matches("textarea") ? text : text.replace(/[\r\n]+/g, " "));
    e.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, data: text, inputType: "insertText" }));
    e.dispatchEvent(new Event("change", { bubbles: true }));
  }
  if (enter) {
    const k = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
    const go = e.dispatchEvent(new KeyboardEvent("keydown", k)) && e.dispatchEvent(new KeyboardEvent("keypress", k));
    e.dispatchEvent(new KeyboardEvent("keyup", k));
    const here = location.href;
    const f = e.form;
    if (go && f && !e.matches("textarea")) setTimeout(() => { if (location.href === here && f.isConnected) f.requestSubmit(); }, 150);
  }
  return { ok: true };
}
