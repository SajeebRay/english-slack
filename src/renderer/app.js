// English Slack for Windows: the window.
// `api` is provided by preload.js (window.api).
const $ = (sel) => document.querySelector(sel);

const state = {
  conversations: [],
  selected: null,
  messages: [],
  unread: {},
  showJapanese: true,
  thread: null, // { channel, ts, messages }
  thumbs: new Map(), // url -> data: URL
  pollTimer: null,
};

// ---------- Small helpers ----------

function el(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === 'class') e.className = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (v !== undefined && v !== null) e.setAttribute(k, v);
  }
  for (const c of children.flat()) {
    if (c !== null && c !== undefined && c !== false) e.append(c instanceof Node ? c : String(c));
  }
  return e;
}

function setStatus(text) {
  $('#status').textContent = text || '';
}

function showError(e) {
  const msg = e ? e.message || String(e) : '';
  $('#error').textContent = msg;
  $('#error').title = msg ? `${msg}\n(click to dismiss)` : '';
}
$('#error').addEventListener('click', () => showError(null));

/** Plain text with clickable links (all text is inserted as text, never as HTML). */
function linkified(text) {
  const out = [];
  const re = /https?:\/\/[^\s<>"]+/g;
  let last = 0;
  for (const m of text.matchAll(re)) {
    out.push(text.slice(last, m.index));
    const url = m[0];
    out.push(el('a', { href: '#', onclick: (ev) => { ev.preventDefault(); api.openExternal(url); } }, url));
    last = m.index + url.length;
  }
  out.push(text.slice(last));
  return out;
}

const emoji = (name) => window.EMOJI[name] || window.EMOJI[name.split('::')[0]] || `:${name}:`;
const tsDate = (ts) => new Date(Number(ts) * 1000);
const timeText = (ts) => tsDate(ts).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
const dayText = (ts) => tsDate(ts).toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' });
const nearBottom = (box) => box.scrollHeight - box.scrollTop - box.clientHeight < 80;
const current = () => state.conversations.find((c) => c.id === state.selected);

// ---------- Startup ----------

async function init() {
  let cfg;
  try {
    cfg = await api.getConfig();
  } catch (e) {
    showError(e);
    return;
  }
  state.showJapanese = cfg.showJapanese;
  $('#show-japanese').checked = cfg.showJapanese;
  if (!cfg.configured) return openSettings(true);
  await connect();
}

async function connect(started) {
  setStatus('Connecting to Slack…');
  let r = started;
  try {
    if (!r) r = await api.start();
  } catch (e) {
    r = { ok: false, configured: true, error: e.message };
  }
  setStatus('');
  if (!r.ok) {
    if (!r.configured) return openSettings(true);
    showError(r.error);
    if (/invalid_auth|not_authed|token/i.test(r.error || '')) openSettings(true, r.error);
    return;
  }
  showError(null);
  $('#app').classList.remove('hidden');
  $('#team-name').textContent = r.teamName || 'English Slack';
  state.conversations = r.conversations;
  renderSidebar();
  const keep = state.conversations.find((c) => c.id === state.selected);
  const first = keep || state.conversations.find((c) => c.name === 'general') || state.conversations[0];
  if (first) select(first.id, true);
}

// ---------- Sidebar ----------

function renderSidebar() {
  const nav = $('#conversations');
  nav.replaceChildren();
  const groups = [
    ['Channels', state.conversations.filter((c) => c.kind === 'channel' || c.kind === 'private')],
    ['Direct messages', state.conversations.filter((c) => c.kind === 'dm' || c.kind === 'group')],
  ];
  for (const [title, list] of groups) {
    if (!list.length) continue;
    nav.append(el('div', { class: 'section-title' }, title));
    for (const c of list) {
      const n = state.unread[c.id] || 0;
      const prefix = c.kind === 'channel' ? '#' : c.kind === 'private' ? '🔒' : c.kind === 'group' ? '👥' : '●';
      nav.append(
        el('div', {
          class: `conv${c.id === state.selected ? ' active' : ''}${n ? ' unread' : ''}`,
          title: c.name,
          onclick: () => select(c.id),
        },
        el('span', { class: 'prefix' }, prefix),
        el('span', { class: 'name' }, c.name),
        n ? el('span', { class: 'badge' }, n > 99 ? '99+' : n) : null)
      );
    }
  }
}

api.on('unread', (u) => {
  state.unread = u;
  if (state.selected && document.hasFocus()) state.unread[state.selected] = 0;
  renderSidebar();
});
api.on('status', setStatus);
api.on('open-conversation', (id) => select(id));
api.on('focused', () => refresh());

// ---------- Conversation ----------

function select(id, force = false) {
  if (id === state.selected && !force) return;
  state.selected = id;
  state.messages = [];
  state.unread[id] = 0;
  closeThread();
  renderSidebar();
  const c = current();
  $('#conv-title').textContent = c ? (c.kind === 'channel' ? `# ${c.name}` : c.kind === 'private' ? `🔒 ${c.name}` : c.name) : '';
  $('#messages').replaceChildren(el('div', { class: 'empty' }, 'Loading…'));
  api.select(id).catch(() => {});
  refresh();
  clearInterval(state.pollTimer);
  state.pollTimer = setInterval(refresh, 20000);
}

async function refresh() {
  const channel = state.selected;
  if (!channel) return;
  try {
    const msgs = await api.history(channel);
    if (channel !== state.selected) return;
    // Keep translations we already have.
    const known = new Map(state.messages.map((m) => [m.ts + m.text, m.english]));
    for (const m of msgs) if (!m.english && known.get(m.ts + m.text)) m.english = known.get(m.ts + m.text);
    if (JSON.stringify(msgs) !== JSON.stringify(state.messages)) {
      state.messages = msgs;
      renderMessages();
    }
    translateMissing(channel, msgs);
    if (state.thread) loadThread(false);
  } catch (e) {
    showError(e);
  }
}

async function translateMissing(channel, list) {
  const items = list.filter((m) => m.japanese && !m.english).map((m) => ({ ts: m.ts, text: m.text }));
  if (!items.length) return;
  try {
    const result = await api.translate(channel, items);
    if (channel !== state.selected) return;
    let changed = false;
    for (const m of [...state.messages, ...(state.thread?.messages || [])]) {
      if (result[m.ts] && m.english !== result[m.ts]) {
        m.english = result[m.ts];
        changed = true;
      }
    }
    if (changed) {
      renderMessages();
      if (state.thread) renderThread();
    }
  } catch (e) {
    showError(e);
  }
}

function renderMessages() {
  const box = $('#messages');
  const stick = nearBottom(box) || !box.dataset.channel || box.dataset.channel !== state.selected;
  const prevTop = box.scrollTop;
  box.dataset.channel = state.selected;
  box.replaceChildren();
  if (!state.messages.length) {
    box.append(el('div', { class: 'empty' }, 'No messages yet.'));
    return;
  }
  let lastDay = '';
  for (const m of state.messages) {
    const d = dayText(m.ts);
    if (d !== lastDay) {
      box.append(el('div', { class: 'day' }, d));
      lastDay = d;
    }
    box.append(messageEl(m, false));
  }
  box.scrollTop = stick ? box.scrollHeight : prevTop;
}

function messageEl(m, inThread) {
  const body = [];
  if (m.japanese) {
    if (m.english) {
      body.push(el('div', { class: 'body' }, linkified(m.english)));
      if (state.showJapanese) body.push(el('div', { class: 'original' }, linkified(m.display)));
    } else {
      body.push(el('div', { class: 'body' }, linkified(m.display)));
      body.push(el('div', { class: 'pending small' }, 'Translating…'));
    }
  } else if (m.display) {
    body.push(el('div', { class: 'body' }, linkified(m.display)));
  }

  const row = el('div', { class: `msg${m.mine ? ' mine' : ''}` },
    el('div', { class: 'meta' },
      el('span', { class: 'author' }, m.author),
      el('span', { class: 'time', title: tsDate(m.ts).toLocaleString() }, timeText(m.ts)),
      m.japanese && m.english ? el('span', { class: 'tag' }, 'translated') : null),
    body,
    m.files.length ? filesEl(m.files) : null,
    reactionsEl(m),
    !inThread && m.replyCount
      ? el('button', { class: 'replies', onclick: () => openThread(m) },
          `${m.replyCount} ${m.replyCount === 1 ? 'reply' : 'replies'}`)
      : null,
    el('div', { class: 'actions' },
      el('button', { title: 'Add reaction', onclick: (ev) => openPicker(ev, m) }, '☺'),
      !inThread ? el('button', { title: 'Reply in thread', onclick: () => openThread(m) }, '↩') : null));
  return row;
}

function reactionsEl(m) {
  if (!m.reactions.length) return null;
  return el('div', { class: 'reactions' },
    m.reactions.map((r) =>
      el('button', {
        class: `reaction${r.mine ? ' mine' : ''}`,
        title: `:${r.name}:`,
        onclick: () => toggleReaction(m, r.name),
      }, `${emoji(r.name)} ${r.count}`)));
}

async function toggleReaction(m, name) {
  const existing = m.reactions.find((r) => r.name === name);
  const add = !(existing && existing.mine);
  try {
    await api.react(state.selected, m.ts, name, add);
  } catch (e) {
    return showError(e);
  }
  // Update right away so it feels instant.
  if (existing) {
    existing.count += add ? 1 : -1;
    existing.mine = add;
    if (existing.count <= 0) m.reactions = m.reactions.filter((r) => r !== existing);
  } else if (add) {
    m.reactions.push({ name, count: 1, mine: true });
  }
  renderMessages();
  if (state.thread) renderThread();
}

// ---------- Files ----------

function filesEl(files) {
  return el('div', { class: 'files' }, files.map((f) => {
    const save = el('button', {
      class: 'save', title: 'Save to Downloads',
      onclick: (ev) => { ev.stopPropagation(); api.saveFile(f).catch(showError); },
    }, '⬇');
    if (f.thumb && f.url) {
      const img = el('img', { class: 'file-image', alt: f.name, title: `${f.name} (click to open)` });
      img.addEventListener('click', () => api.openFile(f).catch(showError));
      loadThumb(f.thumb, img);
      return el('div', { class: 'file-wrap' }, img, save);
    }
    const icon = f.mimetype === 'application/pdf' ? '📄' : f.isImage ? '🖼' : '📎';
    return el('div', {
      class: 'file', title: `${f.name} (click to open)`,
      onclick: () => (f.url ? api.openFile(f).catch(showError) : null),
    }, icon, el('span', { class: 'fname' }, f.name), f.url ? save : null);
  }));
}

async function loadThumb(url, img) {
  try {
    if (!state.thumbs.has(url)) state.thumbs.set(url, await api.thumb(url));
    img.src = state.thumbs.get(url);
  } catch {
    img.replaceWith(el('div', { class: 'file' }, '🖼 ', img.alt));
  }
}

// ---------- Emoji picker ----------

let pickerTarget = null;
function openPicker(ev, m) {
  ev.stopPropagation();
  pickerTarget = m;
  const p = $('#emoji-picker');
  p.replaceChildren(...window.PICKER.map((name) =>
    el('button', { title: `:${name}:`, onclick: () => { p.classList.add('hidden'); toggleReaction(pickerTarget, name); } },
      emoji(name))));
  p.classList.remove('hidden');
  const r = ev.target.getBoundingClientRect();
  p.style.top = `${Math.min(r.bottom + 4, window.innerHeight - p.offsetHeight - 8)}px`;
  p.style.left = `${Math.max(8, r.right - p.offsetWidth)}px`;
}
document.addEventListener('click', (ev) => {
  if (!ev.target.closest('#emoji-picker')) $('#emoji-picker').classList.add('hidden');
});

// ---------- Thread ----------

function openThread(m) {
  state.thread = { channel: state.selected, ts: m.threadTs || m.ts, messages: [] };
  $('#thread').classList.remove('hidden');
  $('#thread-messages').replaceChildren(el('div', { class: 'empty' }, 'Loading…'));
  loadThread(true);
}

function closeThread() {
  state.thread = null;
  $('#thread').classList.add('hidden');
}
$('#thread-close').addEventListener('click', closeThread);

async function loadThread(scroll) {
  const t = state.thread;
  if (!t) return;
  try {
    const msgs = await api.replies(t.channel, t.ts);
    if (state.thread !== t) return;
    const known = new Map(t.messages.map((m) => [m.ts + m.text, m.english]));
    for (const m of msgs) if (!m.english && known.get(m.ts + m.text)) m.english = known.get(m.ts + m.text);
    if (JSON.stringify(msgs) !== JSON.stringify(t.messages) || scroll) {
      t.messages = msgs;
      renderThread(scroll);
    }
    translateMissing(t.channel, msgs);
  } catch (e) {
    showError(e);
  }
}

function renderThread(scroll) {
  const t = state.thread;
  if (!t) return;
  const box = $('#thread-messages');
  const stick = scroll || nearBottom(box);
  box.replaceChildren();
  t.messages.forEach((m, i) => {
    box.append(messageEl(m, true));
    if (i === 0 && t.messages.length > 1) {
      box.append(el('div', { class: 'thread-sep' }, `${t.messages.length - 1} ${t.messages.length === 2 ? 'reply' : 'replies'}`));
    }
  });
  if (stick) box.scrollTop = box.scrollHeight;
}

// ---------- Composer ----------

function makeComposer(host, threadTs) {
  const root = $('#composer-template').content.firstElementChild.cloneNode(true);
  host.replaceChildren(root);
  const text = root.querySelector('textarea');
  const preview = root.querySelector('.preview');
  const ja = root.querySelector('.ja');
  const toJa = root.querySelector('.to-ja');
  const translateBtn = root.querySelector('.translate');
  const sendBtn = root.querySelector('.send');
  const attachments = root.querySelector('.attachments');
  let files = [];
  let busy = false;

  const update = () => {
    translateBtn.classList.toggle('hidden', !toJa.checked);
    preview.classList.toggle('hidden', !toJa.checked || !ja.value);
    sendBtn.textContent = toJa.checked ? 'Send Japanese' : 'Send';
    const hasText = text.value.trim().length > 0;
    sendBtn.disabled = busy || (toJa.checked ? !ja.value.trim() && !files.length : !hasText && !files.length);
    translateBtn.disabled = busy || !hasText;
    attachments.replaceChildren(...files.map((p, i) =>
      el('span', { class: 'chip' }, p.split(/[\\/]/).pop(),
        el('button', { title: 'Remove', onclick: () => { files.splice(i, 1); update(); } }, '✕'))));
  };

  const translate = async () => {
    if (!text.value.trim()) return;
    busy = true; update();
    try {
      ja.value = await api.toJapanese(text.value.trim());
      showError(null);
    } catch (e) {
      showError(e);
    }
    busy = false; update();
    ja.focus();
  };

  const send = async () => {
    const channel = state.selected;
    const body = (toJa.checked ? ja.value : text.value).trim();
    if (!channel || (!body && !files.length)) return;
    busy = true; update();
    try {
      if (files.length) await api.upload(channel, files, threadTs?.(), body);
      else await api.send(channel, body, threadTs?.());
      const hadFiles = files.length > 0;
      text.value = ''; ja.value = ''; files = [];
      showError(null);
      // Slack posts file messages a moment after the upload finishes.
      setTimeout(() => {
        refresh();
        if (threadTs?.()) loadThread(true);
      }, hadFiles ? 1200 : 0);
    } catch (e) {
      showError(e);
    }
    busy = false; update();
  };

  text.addEventListener('input', () => {
    if (toJa.checked) ja.value = ''; // the English changed, so translate again
    update();
  });
  ja.addEventListener('input', update);
  toJa.addEventListener('change', update);
  translateBtn.addEventListener('click', translate);
  sendBtn.addEventListener('click', send);
  root.querySelector('.attach').addEventListener('click', async () => {
    try {
      files.push(...(await api.pickFiles()));
    } catch (e) {
      showError(e);
    }
    update();
  });
  for (const t of [text, ja]) {
    t.addEventListener('keydown', (ev) => {
      if (ev.key === 'Enter' && (ev.ctrlKey || ev.metaKey)) {
        ev.preventDefault();
        if (toJa.checked && !ja.value.trim() && !files.length) translate();
        else send();
      }
    });
  }
  // Drag and drop files onto the message box.
  root.addEventListener('dragover', (ev) => { ev.preventDefault(); root.classList.add('drop'); });
  root.addEventListener('dragleave', () => root.classList.remove('drop'));
  root.addEventListener('drop', (ev) => {
    ev.preventDefault();
    root.classList.remove('drop');
    for (const f of ev.dataTransfer.files) {
      const p = api.pathForFile(f);
      if (p) files.push(p);
    }
    update();
  });
  update();
}

makeComposer($('#composer-host'), null);
makeComposer($('#thread-composer-host'), () => state.thread?.ts);

// ---------- Header ----------

$('#show-japanese').addEventListener('change', (ev) => {
  state.showJapanese = ev.target.checked;
  api.setPrefs({ showJapanese: state.showJapanese }).catch(() => {});
  renderMessages();
  if (state.thread) renderThread();
});
$('#refresh-btn').addEventListener('click', refresh);
$('#slack-btn').addEventListener('click', () => state.selected && api.openInSlack(state.selected).catch(showError));
$('#settings-btn').addEventListener('click', () => openSettings(false));

// ---------- Settings ----------

let setupMode = false;
async function openSettings(setup, error) {
  setupMode = setup;
  const cfg = await api.getConfig();
  $('#settings').classList.remove('hidden');
  $('#settings').classList.toggle('setup', setup);
  $('#settings-title').textContent = setup ? 'Welcome to English Slack' : 'Settings';
  $('#settings-intro').classList.toggle('hidden', !setup);
  $('#settings-cancel').classList.toggle('hidden', setup && !cfg.configured);
  $('#settings-error').textContent = error || '';
  $('#provider').value = cfg.provider;
  $('#notify-mode').value = cfg.notifyMode;
  for (const [id, has] of [['#slack-token', cfg.hasSlack], ['#gemini-key', cfg.hasGemini], ['#claude-key', cfg.hasClaude]]) {
    $(id).value = '';
    $(id).placeholder = has ? 'Saved (leave empty to keep it)' : id === '#slack-token' ? 'xoxp-…' : id === '#claude-key' ? 'sk-ant-…' : '';
    $(id).dataset.saved = has ? '1' : '';
  }
  updateProviderFields();
  $('#setup-link').onclick = (ev) => { ev.preventDefault(); api.openExternal(cfg.setupURL); };
}

function updateProviderFields() {
  const gemini = $('#provider').value === 'gemini';
  $('#gemini-fields').classList.toggle('hidden', !gemini);
  $('#claude-fields').classList.toggle('hidden', gemini);
}
$('#provider').addEventListener('change', updateProviderFields);
$('#gemini-link').addEventListener('click', (ev) => { ev.preventDefault(); api.openExternal('https://aistudio.google.com/apikey'); });
$('#settings-cancel').addEventListener('click', () => $('#settings').classList.add('hidden'));

$('#settings-form').addEventListener('submit', async (ev) => {
  ev.preventDefault();
  const slackToken = $('#slack-token').value.trim();
  const provider = $('#provider').value;
  const keyField = provider === 'gemini' ? '#gemini-key' : '#claude-key';
  const err = (m) => ($('#settings-error').textContent = m);
  if (!slackToken && !$('#slack-token').dataset.saved) return err('Paste your Slack user token.');
  if (slackToken && !slackToken.startsWith('xoxp-')) return err('The Slack token should start with xoxp- (the User OAuth Token).');
  if (!$(keyField).value.trim() && !$(keyField).dataset.saved) {
    return err(provider === 'gemini' ? 'Paste your Gemini API key.' : 'Paste your Claude API key.');
  }
  err('');
  $('#settings-save').disabled = true;
  $('#settings-save').textContent = 'Connecting…';
  try {
    const r = await api.saveConfig({
      slackToken,
      provider,
      geminiKey: $('#gemini-key').value,
      claudeKey: $('#claude-key').value,
      notifyMode: $('#notify-mode').value,
    });
    if (!r.ok) {
      err(r.error || 'Could not connect.');
    } else {
      $('#settings').classList.add('hidden');
      await connect(r);
    }
  } catch (e) {
    err(e.message);
  }
  $('#settings-save').disabled = false;
  $('#settings-save').textContent = 'Save and connect';
});

document.addEventListener('keydown', (ev) => {
  if (ev.key === 'Escape') {
    $('#emoji-picker').classList.add('hidden');
    if (!setupMode) $('#settings').classList.add('hidden');
  }
  if (ev.key === ',' && ev.ctrlKey) openSettings(false);
});

init();
