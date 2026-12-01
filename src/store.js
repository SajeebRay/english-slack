// Settings saved in %APPDATA%\English Slack\config.json.
// Tokens and keys are encrypted with Windows' own data protection (DPAPI) via safeStorage,
// so only your Windows account can read them.
const fs = require('fs');
const path = require('path');
const { app, safeStorage } = require('electron');

const SECRETS = ['slackToken', 'geminiKey', 'claudeKey'];
const DEFAULTS = {
  slackToken: '',
  provider: 'gemini',
  geminiKey: '',
  geminiModel: 'gemini-3.5-flash-lite',
  claudeKey: '',
  claudeModel: 'claude-opus-5-5',
  notifyMode: 'mentions', // mentions | all | off
  showJapanese: true,
};

const file = () => path.join(app.getPath('userData'), 'config.json');
const canEncrypt = () => safeStorage.isEncryptionAvailable();

function load() {
  let raw = {};
  try {
    raw = JSON.parse(fs.readFileSync(file(), 'utf8'));
  } catch {}
  const config = { ...DEFAULTS, ...raw };
  for (const k of SECRETS) {
    const v = raw[k];
    if (v && typeof v === 'object' && v.enc) {
      try {
        config[k] = safeStorage.decryptString(Buffer.from(v.enc, 'base64'));
      } catch {
        config[k] = '';
      }
    }
  }
  return config;
}

function save(config) {
  const out = { ...config };
  for (const k of SECRETS) {
    if (out[k] && canEncrypt()) out[k] = { enc: safeStorage.encryptString(out[k]).toString('base64') };
  }
  fs.mkdirSync(path.dirname(file()), { recursive: true });
  fs.writeFileSync(file(), JSON.stringify(out, null, 2), { mode: 0o600 });
}

module.exports = { load, save };
