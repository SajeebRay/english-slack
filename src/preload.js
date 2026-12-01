// The only bridge between the window and the main process.
const { contextBridge, ipcRenderer, webUtils } = require('electron');

const call = async (name, ...args) => {
  const r = await ipcRenderer.invoke(name, ...args);
  if (!r.ok) throw new Error(r.error);
  return r.value;
};

contextBridge.exposeInMainWorld('api', {
  getConfig: () => call('config:get'),
  saveConfig: (patch) => call('config:save', patch),
  setPrefs: (patch) => call('prefs:set', patch),
  start: () => call('start'),
  select: (channel) => call('select', channel),
  history: (channel) => call('history', channel),
  replies: (channel, ts) => call('replies', channel, ts),
  translate: (channel, items) => call('translate', channel, items),
  send: (channel, text, threadTs) => call('send', channel, text, threadTs),
  toJapanese: (text) => call('toJapanese', text),
  react: (channel, ts, name, add) => call('react', channel, ts, name, add),
  pickFiles: () => call('pickFiles'),
  upload: (channel, paths, threadTs, comment) => call('upload', channel, paths, threadTs, comment),
  pathForFile: (file) => webUtils.getPathForFile(file),
  thumb: (url) => call('thumb', url),
  openFile: (file) => call('openFile', file),
  saveFile: (file) => call('saveFile', file),
  openInSlack: (channel) => call('openInSlack', channel),
  openExternal: (url) => call('openExternal', url),
  on: (event, fn) => ipcRenderer.on(event, (_e, ...args) => fn(...args)),
});
