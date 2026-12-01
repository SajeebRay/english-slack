// English Slack for Windows: main process.
// Talks to Slack and the translator; the window only shows what this process sends it.
const { app, BrowserWindow, ipcMain, Notification, dialog, shell } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const store = require('./store');
const { Slack } = require('./slack');
const { Translator, hasJapanese, cacheKey } = require('./translator');

const APP_ID = 'io.github.sajeebray.englishslack';
const SETUP_URL = 'https://github.com/SajeebRay/english-slack/tree/windows#setup';

let win = null;
let config = null;
let slack = null;
let translator = null;
let me = { userID: '', teamID: '', teamName: '' };
let names = {};
let conversations = [];
let selected = null;
let unread = {};
let lastRead = {};
let notifiedUpTo = {};
const startedAt = Date.now() / 1000;
let activityTimer = null;
let activityRun = 0;
const inflight = new Set(); // translation keys being translated right now

// Single instance: opening the app again focuses the existing window.
if (!app.requestSingleInstanceLock()) app.quit();
app.on('second-instance', () => {
  if (win) {
    if (win.isMinimized()) win.restore();
    win.show();
    win.focus();
  }
});

app.setAppUserModelId(APP_ID); // needed for Windows notifications

const cacheDir = () => {
  const d = path.join(app.getPath('userData'), 'files');
  fs.mkdirSync(d, { recursive: true });
  return d;
};

function send(channel, ...args) {
  if (win && !win.isDestroyed()) win.webContents.send(channel, ...args);
}

function activeKey() {
  return config.provider === 'claude' ? config.claudeKey : config.geminiKey;
}

function isConfigured() {
  return Boolean(config.slackToken && activeKey());
}

// ---------- Display helpers ----------

/** Turns Slack markup (<@U123>, <#C1|name>, <url|label>, &amp;) into plain readable text. */
function readable(text) {
  return (text || '')
    .replace(/<([^<>]+)>/g, (_, inner) => {
      const bar = inner.indexOf('|');
      const target = bar >= 0 ? inner.slice(0, bar) : inner;
      const label = bar >= 0 ? inner.slice(bar + 1) : null;
      if (target.startsWith('@')) return '@' + (names[target.slice(1)] || label || target.slice(1));
      if (target.startsWith('#')) return '#' + (label || target.slice(1));
      if (target.startsWith('!')) return '@' + (label || target.slice(1).split('^')[0]);
      return label || target;
    })
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&');
}

function author(m) {
  if (m.user) return names[m.user] || m.user;
  return m.botName || 'Bot';
}

function shape(m, channel) {
  const japanese = hasJapanese(m.text);
  return {
    ts: m.ts,
    author: author(m),
    mine: m.user === me.userID,
    text: m.text,
    display: readable(m.text),
    japanese,
    english: japanese && translator ? translator.cached(cacheKey(channel, m.ts, m.text)) || null : null,
    threadTs: m.threadTs || null,
    replyCount: m.replyCount,
    files: m.files.map((f) => ({ ...f, isImage: f.mimetype.startsWith('image/') })),
    reactions: m.reactions.map((r) => ({ name: r.name, count: r.count, mine: r.users.includes(me.userID) })),
  };
}

// ---------- Start ----------

async function start() {
  stopActivity();
  config = store.load();
  if (!isConfigured()) return { ok: false, configured: false };
  slack = new Slack(config.slackToken);
  translator = new Translator({
    provider: config.provider,
    key: activeKey(),
    model: config.provider === 'claude' ? config.claudeModel : config.geminiModel,
    cacheFile: path.join(app.getPath('userData'), 'translations.json'),
  });
  try {
    me = await slack.authTest();
    names = await slack.userNames();
    conversations = await slack.conversations(names);
  } catch (e) {
    return { ok: false, configured: true, error: e.message };
  }
  unread = {};
  lastRead = {};
  startActivity();
  return { ok: true, configured: true, teamName: me.teamName, conversations };
}

// ---------- Activity: unread counts and notifications ----------

function stopActivity() {
  activityRun++;
  clearTimeout(activityTimer);
}

function startActivity() {
  const run = ++activityRun;
  let cycle = 0;
  const loop = async () => {
    if (run !== activityRun) return;
    await checkActivity(cycle % 10 === 0, run).catch(() => {});
    cycle++;
    if (run !== activityRun) return;
    activityTimer = setTimeout(loop, Math.max(30, conversations.length * 1.5) * 1000);
  };
  loop();
}

function viewing(channel) {
  return channel === selected && win && win.isFocused() && win.isVisible();
}

async function checkActivity(refreshLastRead, run) {
  const mode = config.notifyMode;
  for (const conv of conversations) {
    if (run !== activityRun) return;
    try {
      if (refreshLastRead || lastRead[conv.id] == null) {
        // Picks up reads you did in the normal Slack app too.
        lastRead[conv.id] = await slack.lastRead(conv.id);
      }
      const floor = Number(lastRead[conv.id] || 0);
      const msgs = (await slack.history(conv.id, 30, String(floor))).filter(
        (m) => m.user && m.user !== me.userID && Number(m.ts) > floor
      );
      const now = viewing(conv.id);
      unread[conv.id] = now ? 0 : msgs.length;

      // Notify only about messages that arrived after the app started.
      const already = notifiedUpTo[conv.id] || startedAt;
      const fresh = msgs.filter((m) => Number(m.ts) > already);
      if (fresh.length) notifiedUpTo[conv.id] = Math.max(...fresh.map((m) => Number(m.ts)));
      if (now || mode === 'off') continue;
      for (const m of fresh.slice(-3)) {
        if (shouldNotify(m, conv, mode)) await notify(m, conv);
      }
    } catch {
      // one failing conversation shouldn't stop the rest
    }
  }
  updateBadge();
}

function shouldNotify(m, conv, mode) {
  if (mode === 'all' || conv.kind === 'dm' || conv.kind === 'group') return true;
  return [`<@${me.userID}>`, '<!channel>', '<!here>', '<!everyone>'].some((s) => m.text.includes(s));
}

async function notify(m, conv) {
  if (!Notification.isSupported()) return;
  let body = readable(m.text);
  if (hasJapanese(m.text) && translator) {
    const key = cacheKey(conv.id, m.ts, m.text);
    const cached = translator.cached(key);
    if (cached) body = cached;
    else {
      try {
        const r = await translator.translate([{ key, text: body }]);
        if (r[key]) body = r[key];
      } catch {}
    }
  }
  if (!body && m.files.length) body = '📎 ' + m.files.map((f) => f.name).join(', ');
  const place = conv.kind === 'dm' ? '' : conv.kind === 'group' ? ' (group)' : ` in #${conv.name}`;
  const n = new Notification({ title: author(m) + place, body: body.slice(0, 300) });
  n.on('click', () => {
    if (!win) return;
    if (win.isMinimized()) win.restore();
    win.show();
    win.focus();
    send('open-conversation', conv.id);
  });
  n.show();
  if (win && !win.isFocused()) win.flashFrame(true);
}

function updateBadge() {
  const total = Object.values(unread).reduce((a, b) => a + b, 0);
  if (win && !win.isDestroyed()) win.setTitle(total > 0 ? `(${total}) English Slack` : 'English Slack');
  send('unread', unread);
}

async function markRead(channel, ts) {
  unread[channel] = 0;
  updateBadge();
  if (Number(lastRead[channel] || 0) >= Number(ts)) return;
  lastRead[channel] = ts; // don't retry every refresh, even if it fails
  await slack.markRead(channel, ts);
}

// ---------- Files ----------

const safeName = (s) => s.replace(/[<>:"/\\|?*\x00-\x1f]/g, '_').slice(0, 150) || 'file';

async function fetchToCache(url, name) {
  const hash = crypto.createHash('sha1').update(url).digest('hex').slice(0, 16);
  const dir = path.join(cacheDir(), hash);
  const target = path.join(dir, safeName(name));
  if (!fs.existsSync(target)) {
    const { data } = await slack.download(url);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(target, data);
  }
  return target;
}

// ---------- IPC ----------

const handle = (name, fn) =>
  ipcMain.handle(name, async (_e, ...args) => {
    try {
      return { ok: true, value: await fn(...args) };
    } catch (e) {
      return { ok: false, error: e.message || String(e) };
    }
  });

function registerIPC() {
  handle('config:get', () => ({
    configured: isConfigured(),
    provider: config.provider,
    hasSlack: Boolean(config.slackToken),
    hasGemini: Boolean(config.geminiKey),
    hasClaude: Boolean(config.claudeKey),
    notifyMode: config.notifyMode,
    showJapanese: config.showJapanese,
    setupURL: SETUP_URL,
  }));

  // Empty key fields keep the saved key.
  handle('config:save', async (patch) => {
    const next = { ...config };
    for (const k of ['slackToken', 'geminiKey', 'claudeKey']) {
      const v = (patch[k] || '').trim();
      if (v) next[k] = v;
    }
    if (patch.provider === 'gemini' || patch.provider === 'claude') next.provider = patch.provider;
    if (['mentions', 'all', 'off'].includes(patch.notifyMode)) next.notifyMode = patch.notifyMode;
    store.save(next);
    return start();
  });

  handle('prefs:set', (patch) => {
    if (typeof patch.showJapanese === 'boolean') config.showJapanese = patch.showJapanese;
    if (['mentions', 'all', 'off'].includes(patch.notifyMode)) config.notifyMode = patch.notifyMode;
    store.save(config);
  });

  handle('start', start);

  handle('select', (channel) => {
    selected = channel;
  });

  handle('history', async (channel) => {
    const msgs = await slack.history(channel, 50);
    if (viewing(channel) && msgs.length) {
      const latest = [...msgs].reverse().find((m) => m.user !== me.userID) || msgs[msgs.length - 1];
      markRead(channel, latest.ts).catch(() => {});
    }
    return msgs.map((m) => shape(m, channel));
  });

  handle('replies', async (channel, ts) => (await slack.replies(channel, ts)).map((m) => shape(m, channel)));

  // items: [{ts, text}] -> {ts: english}
  handle('translate', async (channel, items) => {
    const todo = [];
    const byKey = {};
    const out = {};
    for (const it of items) {
      const key = cacheKey(channel, it.ts, it.text);
      const cached = translator.cached(key);
      if (cached) out[it.ts] = cached;
      else if (!inflight.has(key)) {
        todo.push({ key, text: readable(it.text) });
        byKey[key] = it.ts;
      }
    }
    if (!todo.length) return out;
    todo.forEach((t) => inflight.add(t.key));
    send('status', `Translating ${todo.length} message${todo.length === 1 ? '' : 's'}…`);
    try {
      const r = await translator.translate(todo);
      for (const [key, english] of Object.entries(r)) out[byKey[key]] = english;
      return out;
    } finally {
      todo.forEach((t) => inflight.delete(t.key));
      send('status', '');
    }
  });

  handle('send', (channel, text, threadTs) => slack.send(channel, text, threadTs).then(() => true));

  handle('toJapanese', async (text) => {
    send('status', 'Translating to Japanese…');
    try {
      return await translator.toJapanese(text);
    } finally {
      send('status', '');
    }
  });

  handle('react', (channel, ts, name, add) => slack.setReaction(channel, ts, name, add));

  handle('pickFiles', async () => {
    const r = await dialog.showOpenDialog(win, { properties: ['openFile', 'multiSelections'] });
    return r.canceled ? [] : r.filePaths;
  });

  handle('upload', async (channel, paths, threadTs, comment) => {
    send('status', `Uploading ${paths.length} file${paths.length === 1 ? '' : 's'}…`);
    try {
      await slack.upload(paths, channel, threadTs, (comment || '').trim());
    } finally {
      send('status', '');
    }
  });

  // Image previews are passed to the window as data: URLs.
  handle('thumb', async (url) => {
    const p = await fetchToCache(url, 'thumb');
    const data = fs.readFileSync(p);
    const type = data[0] === 0x89 ? 'image/png' : data[0] === 0x47 ? 'image/gif' : 'image/jpeg';
    return `data:${type};base64,${data.toString('base64')}`;
  });

  handle('openFile', async (file) => {
    send('status', `Opening ${file.name}…`);
    try {
      const p = await fetchToCache(file.url, file.name);
      const err = await shell.openPath(p);
      if (err) throw new Error(err);
    } finally {
      send('status', '');
    }
  });

  handle('saveFile', async (file) => {
    const src = await fetchToCache(file.url, file.name);
    const ext = path.extname(file.name);
    const base = path.basename(safeName(file.name), ext);
    let dest = path.join(app.getPath('downloads'), safeName(file.name));
    for (let i = 1; fs.existsSync(dest); i++) dest = path.join(app.getPath('downloads'), `${base} (${i})${ext}`);
    fs.copyFileSync(src, dest);
    shell.showItemInFolder(dest);
  });

  handle('openInSlack', (channel) => shell.openExternal(`slack://channel?team=${me.teamID}&id=${channel}`));

  handle('openExternal', (url) => {
    if (/^https?:\/\//i.test(url)) return shell.openExternal(url);
  });
}

// ---------- Window ----------

function createWindow() {
  win = new BrowserWindow({
    width: 1100,
    height: 750,
    minWidth: 820,
    minHeight: 520,
    title: 'English Slack',
    icon: path.join(__dirname, '..', 'assets', 'icon.png'),
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  // Links never open inside the app.
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.on('focus', () => {
    win.flashFrame(false);
    send('focused');
  });
  win.on('closed', () => (win = null));
}

app.whenReady().then(() => {
  config = store.load();
  registerIPC();
  createWindow();
});

app.on('window-all-closed', () => app.quit());
