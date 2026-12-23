const kept = { closed: [], next: 0 };
export async function start(data, side) {
  const works = side === "after" ? process.env.FAKE_AFTER !== "broken" : process.env.FAKE_BEFORE === "works";
  const cut = process.env.FAKE_AFTER === "no-forward";
  let share = false;
  const windows = new Map([["w1", "normal"]]);
  const tabs = new Map();
  const id = (kind) => `${kind}-${++kept.next}`;
  const show = (tab) => ({ id: tab.id, window: tab.window, url: tab.pages[tab.at], loading: false, canGoBack: tab.at > 0, canGoForward: tab.at < tab.pages.length - 1, page: tab.page ?? "loaded" });
  const need = (tab) => tabs.get(tab) ?? (() => { throw new Error(`There's no tab ${tab}.`); })();
  const make = (window, pages, at) => { const tab = { id: id("tab"), window, pages, at, family: id("f") }; tabs.set(tab.id, tab); return tab; };
  const copyTo = (tab, window) => { const copy = { ...tab, id: id("tab"), window, page: "frozen" }; tabs.set(copy.id, copy); return copy; };
  const snapshot = (tab) => (works ? { pages: cut ? tab.pages.slice(0, tab.at + 1) : tab.pages, at: tab.at } : { pages: [tab.pages[tab.at]], at: 0 });
  const answers = {
    status: () => ({ windows: windows.size }),
    windows: () => [...windows].map(([one, kind]) => ({ id: one, kind })),
    "tabs.get": ({ tab }) => show(need(tab)),
    "tabs.list": ({ window }) => [...tabs.values()].filter((tab) => windows.get(tab.window) === "normal" && (!window || tab.window === window)).map(show),
    new_tab: ({ url, window = "w1" }) => { const tab = make(window, [url], 0); if (share) for (const [other] of windows) if (other !== window) copyTo(tab, other); return { tab: tab.id, window }; },
    "tabs.navigate": ({ tab, url }) => { const one = need(tab); one.pages = [...one.pages.slice(0, one.at + 1), url]; one.at += 1; for (const other of tabs.values()) if (other.family === one.family) Object.assign(other, { pages: one.pages, at: one.at }); return {}; },
    "tabs.back": ({ tab }) => { need(tab).at -= 1; return {}; },
    "tabs.forward": ({ tab }) => { need(tab).at += 1; return {}; },
    activate_tab: ({ tab }) => { const one = need(tab); for (const other of tabs.values()) if (other.family === one.family) other.page = other === one ? "loaded" : "frozen"; return {}; },
    close_tab: ({ tab }) => { const one = need(tab); for (const other of [...tabs.values()]) if (other.family === one.family) tabs.delete(other.id); if (windows.get(one.window) === "normal") kept.closed.unshift({ id: id("c"), kind: "tab", tabs: [snapshot(one)], shown: one.pages[one.at] }); return {}; },
    "windows.create": (params) => { const window = id("w"); windows.set(window, params.private ? "private" : "normal"); if (params.url) make(window, [params.url], 0); return { id: window }; },
    "windows.close": ({ window }) => { const mine = [...tabs.values()].filter((tab) => tab.window === window); if (windows.get(window) === "normal") kept.closed.unshift({ id: id("c"), kind: "window", tabs: mine.map(snapshot) }); for (const tab of mine) tabs.delete(tab.id); windows.delete(window); return { ok: true }; },
    "closed.list": () => kept.closed.map((entry) => ({ id: entry.id, kind: entry.kind, url: entry.shown })),
    "closed.restore": ({ id: wanted }) => { const entry = kept.closed.find((one) => one.id === wanted); kept.closed = kept.closed.filter((one) => one !== entry); for (const one of entry.tabs) make("w1", one.pages, one.at); return {}; },
    "settings.set": ({ values }) => { share = values.shareTabsAcrossWindows; return {}; },
  };
  const call = async (method, params = {}) => { try { return { result: answers[method](params) }; } catch (error) { return { error: { message: error.message } }; } };
  return { port: 0, control: { call, must: async (method, params) => { const { result, error } = await call(method, params); if (error) throw new Error(error.message); return result; }, close() {} }, quit: async () => {}, kill() {} };
}
