import 'dart:convert';

// Page-world APIs only. No JavaScript interface, native credentials or
// privileged HTTP client. Keep source inert until both URL checks pass.
String scriptRuntime(Map<String, Object> config) => '($_runtime)(${jsonEncode(config)});';

const _runtime = r'''
function(config) {
  if (window !== top) return;
  const here = location.origin;
  if (!config.sites.some(host => here === "https://" + host)) return;
  const host = here.slice(8);
  function covers(rule) {
    if (rule.regex) return new RegExp(rule.regex,rule.flags).test(location.href);
    const domain = rule.domain;
    if (domain !== "*" && domain !== host && !(domain.startsWith("*.") &&
        (host === domain.slice(2) || host.endsWith(domain.slice(1))))) return false;
    const path = location.pathname + (rule.query ? location.search : "");
    const parts = rule.parts, last = parts.length - 1;
    if (!last) return path === parts[0];
    if (!path.startsWith(parts[0]) || !path.endsWith(parts[last])) return false;
    let offset = parts[0].length;
    for (let i = 1; i < last; i++) {
      const at = path.indexOf(parts[i],offset);
      if (at < 0) return false;
      offset = at + parts[i].length;
    }
    return offset <= path.length - parts[last].length;
  }
  const allowed = () => {
    if (location.origin !== here || (location.href || "").length > 4096) return false;
    const url = new URL(location.href || here);
    return !url.username && !url.password && config.matches.some(covers) && !config.excludes.some(covers);
  };
  if (!allowed()) return;
  const compile = Function, request = window.fetch?.bind(window);
  const notify = console.info.bind(console);
  let last;
  function fail(type) {
    if (last !== type) notify("hiraukan-script:" + config.key + ":" + type);
    last = type;
  }
  const onReady = f => document.documentElement ? f() :
    document.addEventListener("DOMContentLoaded",f,{once:true});
  const info = Object.freeze({script:config.info});
  const store = "hiraukan:" + config.storage;
  function values(read, fallback) {
    try {
      if (!allowed()) throw Error();
      const data = localStorage.getItem(store) || "{}";
      if (data.length > 32768) throw Error();
      return read(Object.assign(Object.create(null), JSON.parse(data)));
    } catch (_) { fail("api"); return fallback; }
  }
  function save(name,value) {
    values(data => {
      data[name] = value;
      const text = JSON.stringify(data);
      if (text.length > 32768) return fail("limit");
      localStorage.setItem(store,text);
    });
  }
  // The page cannot request a native popup or a clipboard read. A queued
  // action needs a separate, trusted click inside this document.
  let panel, serial = 0, opens = 0, copies = 0;
  const commands = new Map();
  function remove(id) {
    commands.get(id)?.remove();
    commands.delete(id);
    if (!commands.size) panel?.remove();
  }
  function command(label,fn,once=false) {
    if (!allowed() || commands.size >= 12 || ++serial > 48) return fail("limit");
    const id = serial, button = document.createElement("button");
    button.type = "button";
    button.textContent = String(label).slice(0,once ? 4120 : 160);
    button.style.overflowWrap = "anywhere";
    button.addEventListener("click", e => {
      if (!e.isTrusted || !allowed() || !commands.has(id)) return;
      if (once) remove(id);
      try { Promise.resolve(fn(e)).catch(() => fail("api")); } catch (_) { fail("api"); }
    });
    commands.set(id,button);
    onReady(() => {
      if (!commands.has(id)) return;
      if (!panel) {
        panel = document.createElement("details");
        panel.style.cssText = "background:white;color:black;padding:8px;font:16px sans-serif";
        const title = document.createElement("summary");
        title.textContent = config.info.name;
        panel.appendChild(title);
      }
      panel.appendChild(button);
      if (!panel.isConnected) {
        let dock = document.getElementById("hiraukan-script-menu");
        if (!dock) {
          dock = document.createElement("div");
          dock.id = "hiraukan-script-menu";
          dock.style.cssText = "position:fixed;inset:auto 6px 6px auto;z-index:2147483647;max-width:85vw;max-height:35vh;overflow:auto;overflow-wrap:anywhere";
          document.documentElement.appendChild(dock);
        }
        dock.appendChild(panel);
      }
    });
    return id;
  }
  let requests = 0;
  function xhr(options, modern) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(),10000);
    const promise = (async () => {
      if (++requests > 12) { fail("limit"); throw Error(); }
      const url = new URL(options.url,here);
      if (!allowed() || ![host,...config.connect].includes(url.hostname) ||
          url.protocol !== "https:" || url.port || url.username || url.password ||
          url.href.length > 4096 || (options.method || "GET").toUpperCase() !== "GET" ||
          options.data != null || options.user || options.password ||
          !["","text","json"].includes(options.responseType || "")) throw Error();
      const reply = await request(url.href,{credentials:"omit",redirect:"error",mode:"cors",
        referrerPolicy:"no-referrer",cache:"no-store",signal:controller.signal});
      const reader = reply.body?.getReader(), decoder = new TextDecoder();
      let length = 0, text = "";
      if (reader) while (true) {
        const {done,value} = await reader.read();
        if (done) break;
        if ((length += value.length) > 262144) { controller.abort(); throw Error(); }
        text += decoder.decode(value,{stream:true});
      }
      text += decoder.decode();
      if (!allowed()) throw Error();
      return {status:reply.status,finalUrl:url.href,responseText:text,
        response:options.responseType === "json" ? JSON.parse(text) : text};
    })().finally(() => clearTimeout(timer));
    promise.then(value => options.onload?.(value), () => {
      fail("api");
      if (controller.signal.aborted && options.ontimeout) options.ontimeout({status:0});
      else options.onerror?.({status:0});
    }).catch(() => fail("api"));
    const abort = () => controller.abort();
    return modern ? Object.assign(promise,{abort}) : {abort};
  }
  const api = {
    info,
    addStyle(css) {
      const node = document.createElement("style");
      node.textContent = css;
      onReady(() => (document.head || document.documentElement).appendChild(node));
      return node;
    },
    getValue: (name,fallback) => values(d => Object.hasOwn(d,name) ? d[name] : fallback,fallback),
    setValue: save, deleteValue: name => save(name,undefined), listValues: () => values(Object.keys,[]),
    registerMenuCommand: (label,fn) => command(label,fn), unregisterMenuCommand: remove,
    setClipboard(text) {
      if (++copies > 3 || typeof text !== "string" || text.length > 4096) return fail("limit");
      command((config.id ? "Salin: " : "Copy: ") + text,() => navigator.clipboard.writeText(text),true);
    },
    openInTab(value) {
      if (++opens > 3) return fail("limit");
      try {
        const u = new URL(value,location.href);
        if (u.protocol !== "https:" || u.username || u.password || u.port || u.href.length > 4096 ||
            !/^(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+$/.test(u.hostname) ||
            /(?:^|\.)(?:asmr(?:\.one|-[123]00\.com)|local|localhost)$/.test(u.hostname)) return fail("api");
        command((config.id ? "Buka di sini: " : "Open here: ") + u.hostname,() => location.assign(u.href),true);
      } catch (_) { fail("api"); }
    },
    xmlhttpRequest: o => xhr(o,false), xmlHttpRequest: o => xhr(o,true)
  };
  function run() {
    try {
      if (!allowed()) return;
      const GM = Object.create(null), args = {GM};
      for (const grant of config.grants) {
        // Already in the page world. Pass a local alias only after the
        // injection-time URL check; never publish a property on the page.
        if (grant === "unsafeWindow") args.unsafeWindow = window;
        const key = grant.slice(3);
        if (grant.startsWith("GM_")) args[grant] = api[key];
        if (grant.startsWith("GM.")) GM[key] = key === "info" || key === "xmlHttpRequest"
          ? api[key] : async (...a) => api[key](...a);
      }
      if (config.grants.includes("window.onurlchange") && !("onurlchange" in window)) {
        window.onurlchange = null;
        let previous = location.href;
        const changed = () => {
          if (previous === location.href) return;
          previous = location.href;
          if (!allowed()) return;
          const event = Object.assign(new Event("urlchange"),{url:previous});
          window.dispatchEvent(event);
          try {
            if (typeof window.onurlchange === "function") window.onurlchange(event);
          } catch (_) { fail("run"); }
        };
        for (const key of ["pushState","replaceState"]) {
          const original = history[key];
          history[key] = function(...a) {
            const result = original.apply(this,a);
            queueMicrotask(changed);
            return result;
          };
        }
        for (const key of ["popstate","hashchange"]) window.addEventListener(key,changed);
      }
      Object.freeze(GM);
      const script = new compile(...Object.keys(args),config.code);
      Promise.resolve(script(...Object.values(args))).catch(() => fail("run"));
    } catch (_) { fail("run"); }
  }
  switch (config.when) {
    case "document-start": run(); break;
    case "document-end": document.addEventListener("DOMContentLoaded",run,{once:true}); break;
    case "document-idle": window.addEventListener("load",() => setTimeout(run,0),{once:true}); break;
  }
}
''';
