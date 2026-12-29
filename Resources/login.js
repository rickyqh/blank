// Runs next to every https page, in a world of its own that the page can neither see nor call. It finds sign-in forms,
// puts in a password when you pick one, and tells Blank what you signed in with, so that it can offer to keep it.
(() => {
  if (location.protocol !== "https:") return;
  const SITE = location.hostname.toLowerCase().replace(/^www\./, "");
  const send = (kind, more = {}) => webkit.messageHandlers.blank.postMessage({ kind, url: "", ...more });
  const secret = new Set();     // Password fields, also after "show password" turned them into plain ones.
  let watching = 0;
  const hint = (node, word) => (node.getAttribute("autocomplete") ?? "").toLowerCase().split(/\s+/).includes(word);
  const shown = node => { const box = node.getBoundingClientRect(); return box.width > 20 && box.height > 8 && !node.disabled && getComputedStyle(node).visibility !== "hidden"; };
  const passwords = () => [...new Set([...document.querySelectorAll("input[type=password]"), ...secret])]
    .filter(node => node.isConnected && shown(node)).sort((a, b) => a.compareDocumentPosition(b) & 4 ? -1 : 1);
  const isText = node => node.localName === "input" && /^(text|email|tel)$/.test(node.type);
  const isName = node => isText(node) && (hint(node, "username") || /^(identifier|loginfmt|username|user_?id|login|login_field)$/i.test(node.name || node.id));
  const nameFor = password => {
    const all = [...(password.form ?? document).querySelectorAll("input")].filter(node => isText(node) && node.compareDocumentPosition(password) & 4);
    const seen = all.filter(shown);
    return seen.findLast(isName) ?? seen.at(-1) ?? all.findLast(node => node.value && (isName(node) || node.type === "email")) ?? null;
  };
  // Some sites ask for the name first and for the password on the next page.
  const firstStep = () => [...document.querySelectorAll("input")].find(node => isName(node) && shown(node)) ?? null;
  const isFresh = list => list.length > 1 || list.some(node => hint(node, "new-password")) || (list.length > 0 && /sign-?up|regist|create-?account/i.test(location.pathname));
  const report = () => { const list = passwords(); if (list.length || firstStep()) send("form", { fresh: isFresh(list) }); };

  // What you typed, when you send the form.
  const record = () => {
    const list = passwords().filter(node => node.value);
    if (!list.length) { const name = firstStep(); if (name?.value) send("user", { user: name.value.slice(0, 300) }); return; }
    const last = list.at(-1), other = list.at(-2);
    if (other && other.value !== last.value && !(list.length === 2 && hint(other, "current-password"))) return;    // The two don't match yet.
    if (last.value.length > 500) return;
    send("login", { user: (nameFor(list[0])?.value ?? "").slice(0, 300), pass: last.value });
    clearInterval(watching);
    let turns = 0;
    watching = setInterval(() => { if (!passwords().length) { clearInterval(watching); secret.clear(); send("gone"); } else if (++turns > 25) clearInterval(watching); }, 600);
  };
  addEventListener("input", event => { const node = event.composedPath()[0]; if (node.type === "password") secret.add(node); if (event.isTrusted) send("away"); }, { passive: true, capture: true });
  addEventListener("submit", record, { capture: true });
  addEventListener("keydown", event => { if (event.key === "Enter" && event.composedPath()[0].localName === "input" && (secret.size || firstStep())) record(); }, { passive: true, capture: true });
  addEventListener("click", event => {
    if (!event.isTrusted) return;
    const node = event.composedPath()[0];
    if (node.localName === "input" && (isText(node) || node.type === "password")) {
      const list = passwords();
      if (!list.includes(node) && !isName(node) && !(list.length && nameFor(list[0]) === node)) return;
      const box = node.getBoundingClientRect();
      send("form", { fresh: isFresh(list) });
      send("field", { fresh: isFresh(list), x: box.x, y: box.y, w: box.width, h: box.height });
    } else if (node.closest?.("button, input[type=submit], [role=button]") && (secret.size || firstStep())) record();
  }, { passive: true, capture: true });
  addEventListener("focusin", event => { if (event.composedPath()[0].localName === "input") report(); }, { passive: true });
  addEventListener("focusout", event => { if (event.composedPath()[0].localName === "input") send("away"); }, { passive: true });
  report();
  addEventListener("load", () => { report(); setTimeout(report, 1500); }, { once: true });

  const put = (node, text) => {
    node.focus();
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(node, text);
    node.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertReplacementText" }));
    node.dispatchEvent(new Event("change", { bubbles: true }));
  };
  // Only Blank calls these, after your click. They look once more at where they are: the page may have moved on by then.
  globalThis.blankLogin = {
    fill(site, user, pass) {
      if (site !== SITE) return false;
      const list = passwords(), field = list.find(node => !hint(node, "new-password")) ?? list[0], name = field ? nameFor(field) : firstStep();
      if (name && user && shown(name)) put(name, user);
      if (field) { secret.add(field); put(field, pass); }
      return Boolean(field || name);
    },
    // A new password goes into the field for it and into the one that repeats it. Gives back the name that is there already.
    make(site, pass) {
      if (site !== SITE) return null;
      const list = passwords(), marked = list.filter(node => hint(node, "new-password")), fields = marked.length ? marked : list.length > 2 ? list.slice(1) : list;
      if (!fields.length) return null;
      for (const field of fields) { secret.add(field); put(field, pass); }
      return nameFor(list[0])?.value ?? "";
    }
  };
})();
