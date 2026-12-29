// Runs next to every page, in a world of its own that the page can neither see nor call. It tells Blank which link the
// mouse rests on, so that the page behind it is there before you click.
(() => {
  const SIGN_IN = /^(accounts\.google\.com|accounts\.youtube\.com|myaccount\.google\.com|login\.microsoftonline\.com|login\.live\.com|appleid\.apple\.com|idmsa\.apple\.com)$/;
  if (!/^https?:$/.test(location.protocol) || SIGN_IN.test(location.hostname)) return;
  // Opening these does something, so a look must not open them.
  const ACTS = /log-?(out|off|in)|sign-?(out|off|in|up)|oauth|\/auth|delete|remove|unsubscribe|add-to-cart|addtocart|checkout|confirm|verify|token=|action=|[?&]do=/i;
  const FILE = /\.(zip|dmg|pkg|exe|msi|iso|gz|xz|7z|rar|pdf|docx?|xlsx?|pptx?|mp[34]|mov|wav|apk|jar)$/i;
  const DELAY = 40;
  let link = null, timer = 0, started = null, app = false;
  const send = (kind, url = "", more = {}) => webkit.messageHandlers.blank.postMessage({ kind, url, ...more });
  const target = anchor => {
    if (!anchor || anchor.hasAttribute("download")) return null;
    let url; try { url = new URL(anchor.href); } catch { return null; }
    if (!/^https?:$/.test(url.protocol) || SIGN_IN.test(url.hostname) || ACTS.test(url.pathname + url.search) || FILE.test(url.pathname)) return null;
    if (url.origin === location.origin && url.pathname === location.pathname && url.search === location.search) return null;
    return url.href;
  };
  const linkAt = event => event.composedPath().find(node => node.localName === "a" && node.href) ?? null;
  const start = anchor => {
    const href = !app && target(anchor);
    if (!href) return;
    started = href;
    const box = anchor.getBoundingClientRect();
    send("hover", href, { x: box.x, y: box.y, w: box.width, h: box.height });
  };
  const leave = () => { clearTimeout(timer); if (link) send("leave"); link = null; };

  addEventListener("mouseover", event => {
    if (!event.isTrusted) return;
    const anchor = linkAt(event);
    if (anchor === link) return;
    leave(); link = anchor;
    if (anchor) timer = setTimeout(start, DELAY, anchor);
  }, { passive: true, capture: true });
  document.addEventListener("mouseleave", leave, { passive: true });
  addEventListener("wheel", leave, { passive: true, capture: true });
  // Pressing the button is a sure sign, and comes about a tenth of a second before the click. Only then is there anything
  // to listen to clicks for. Apps click by script all the time, and listening to those would slow them down.
  addEventListener("mousedown", event => {
    if (!event.isTrusted || event.button !== 0) return;
    const anchor = linkAt(event);
    if (!anchor) return;
    if (target(anchor) !== started) start(anchor);
    addEventListener("click", clicked, { once: true });
  }, { passive: true, capture: true });

  // Bubble phase: a page that handles its own clicks goes first, and then we stay out of it.
  function clicked(event) {
    // A site that works like an app opens its links by itself. Loading them ahead is wasted there, so stop.
    if (event.defaultPrevented) { app = true; return; }
    const anchor = linkAt(event);
    const href = event.isTrusted && event.button === 0 && !event.altKey && !event.shiftKey && target(anchor);
    if (!href || href !== started) return;
    if (anchor.target && !/^_(self|top|parent)$/.test(anchor.target)) return; // Opens as a new tab, see Web.swift.
    event.preventDefault();
    clearTimeout(timer); link = null; started = null;
    send("open", href, { newTab: event.metaKey || event.ctrlKey });
  }
})();
