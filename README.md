<p align="center">
  <img src="Icon/icon_1024.png" width="160" alt="English Slack icon">
</p>

<h1 align="center">English Slack</h1>

<p align="center">
  A native macOS app for reading and writing Slack in English.<br>
  Japanese messages are translated automatically with Google Gemini (free) or Anthropic Claude. You can reply, react, send files and get notifications without opening the Slack app.
</p>

<p align="center">
  <b>macOS</b> (this page) · <a href="https://github.com/SajeebRay/english-slack/tree/windows"><b>Windows version →</b></a>
</p>

---

## Features

- **Read Slack in English.** Japanese messages in channels, DMs, group DMs and threads appear in natural English, with the original Japanese underneath (you can hide it).
- **Reply in Japanese without knowing Japanese.** Write in English, turn on **Send in Japanese**, review or edit the Japanese, and send.
- **Reply in threads, react with emoji, send files** (📎 or drag and drop).
- **View images and PDFs** inline, and open any file in Quick Look.
- **Desktop notifications** for DMs, mentions and @channel, already translated into English.
- **Unread badges** in the sidebar and Dock. Messages you read here are also marked as read in Slack.
- **Each message is translated only once**, so scrolling back costs nothing. Messages with no Japanese are never sent for translation.

The app talks directly to Slack's servers with your own account, so the Slack app doesn't need to be running.

## Requirements

- macOS 14 (Sonoma) or later, on Apple silicon or Intel
- Apple's Command Line Tools (free; the steps below install them)
- A Slack workspace where you can install apps (on some workspaces an admin must approve new apps)
- A translation key, either:
  - a **free** [Gemini API key](https://aistudio.google.com/apikey) from Google AI Studio (no card needed; daily limits apply), or
  - a [Claude API key](https://console.anthropic.com) with credits (paid, a fraction of a cent per message, no daily limit).

## Installation

### 1. Build and install the app

Open **Terminal** and run:

```bash
xcode-select --install
```

This installs Apple's Command Line Tools. If it says they're already installed, that's fine. Then run:

```bash
git clone https://github.com/SajeebRay/english-slack.git
cd english-slack
./build.sh
```

This builds **English Slack.app** and installs it in `~/Applications`. Open it from there, or from Spotlight (⌘ Space → "English Slack").

<a id="setup"></a>
### 2. Connect your Slack account

English Slack uses a small private Slack app that lets it act as *you*. You create it once:

1. **[Click here to create the Slack app](https://api.slack.com/apps?new_app=1&manifest_json=%7B%22_metadata%22%3A%7B%22major_version%22%3A1%2C%22minor_version%22%3A1%7D%2C%22display_information%22%3A%7B%22name%22%3A%22English%20Reader%22%2C%22description%22%3A%22Lets%20the%20English%20Slack%20Mac%20app%20read%20and%20send%20my%20messages%20so%20I%20can%20use%20Slack%20in%20English%22%7D%2C%22oauth_config%22%3A%7B%22scopes%22%3A%7B%22user%22%3A%5B%22channels%3Ahistory%22%2C%22channels%3Aread%22%2C%22groups%3Ahistory%22%2C%22groups%3Aread%22%2C%22im%3Ahistory%22%2C%22im%3Aread%22%2C%22mpim%3Ahistory%22%2C%22mpim%3Aread%22%2C%22users%3Aread%22%2C%22chat%3Awrite%22%2C%22reactions%3Awrite%22%2C%22files%3Aread%22%2C%22files%3Awrite%22%2C%22channels%3Awrite%22%2C%22groups%3Awrite%22%2C%22im%3Awrite%22%2C%22mpim%3Awrite%22%5D%7D%7D%2C%22settings%22%3A%7B%22org_deploy_enabled%22%3Afalse%2C%22socket_mode_enabled%22%3Afalse%2C%22token_rotation_enabled%22%3Afalse%7D%7D)**. The settings are filled in for you.
   *(If the link doesn't work: go to [api.slack.com/apps](https://api.slack.com/apps) → **Create New App** → **From a manifest**, and paste the contents of [`slack-manifest.json`](slack-manifest.json).)*
2. Choose your workspace and click **Next**, then **Create**.
3. In the left menu, open **OAuth & Permissions** and click **Install to Workspace**, then **Allow**.
   *(If you see **Request to Install**, your workspace admin needs to approve it first.)*
4. Copy the **User OAuth Token**. It starts with `xoxp-`.

### 3. Get a translation key

**Option A: Google Gemini (free)**

1. Go to [aistudio.google.com/apikey](https://aistudio.google.com/apikey) and sign in with a Google account.
2. Click **Create API key** and copy it.

The free tier has daily request limits. If you hit them, translation pauses and resumes on its own. On the free tier, Google may use the text you send to improve its products.

**Option B: Anthropic Claude (paid)**

1. Sign in at [console.anthropic.com](https://console.anthropic.com).
2. Go to **Settings → Billing** and add some credits. $5 lasts a long time for normal use.
3. Go to **API Keys → Create Key** and copy the key. It starts with `sk-ant-`.

### 4. Paste them into English Slack

Open English Slack, paste the Slack token, choose **Translate with** Gemini or Claude, paste that key, and click **Save and connect**. Your channels and DMs will appear.

You can switch between Gemini and Claude at any time in **English Slack → Settings…** (⌘,).

When macOS asks whether English Slack may send notifications, click **Allow**.

## Using it

| To… | Do this |
|---|---|
| Read a conversation | Click it in the sidebar. Japanese messages appear in English. |
| Hide or show the Japanese originals | Toolbar → **Show Japanese** |
| Reply | Type in the box at the bottom, then press **⌘↩**. |
| Reply in Japanese | Turn on **Send in Japanese**, click **Translate**, check the Japanese, then click **Send Japanese**. |
| Reply in a thread | Hover over a message → **↩︎**, or click "N replies". |
| React | Hover over a message → **☺︎**. Click an existing reaction to add or remove yours. |
| Send files | Click **📎**, or drag files onto the message box. |
| Open a file | Click it to preview. Right-click to open it in another app or save it to Downloads. |
| Change notifications | **English Slack → Settings…** (⌘,) |

## Privacy and security

- Your Slack token and translation keys are stored **only on your Mac**, in `~/Library/Application Support/EnglishSlack/config.json`, which only your user account can read.
- Messages that contain Japanese are sent to the service you chose to be translated: **Google Gemini** or **Anthropic Claude**. Messages without Japanese are never sent.
- On **Gemini's free tier**, Google may use what you send to improve its products. See the [Gemini API terms](https://ai.google.dev/gemini-api/terms). Anthropic doesn't use API data for training by default; see [Anthropic's privacy policy](https://www.anthropic.com/legal/privacy).
- The app only does what you click. It never posts, reacts or uploads on its own.
- Follow your workspace's rules about third-party apps and sending messages to outside services.

### Why so many Slack permissions?

| Permissions | Used for |
|---|---|
| `channels:history`, `groups:history`, `im:history`, `mpim:history`, `channels:read`, `groups:read`, `im:read`, `mpim:read`, `users:read` | Listing your conversations and reading messages and names |
| `chat:write` | Sending your replies |
| `reactions:write` | Adding and removing your emoji reactions |
| `files:read`, `files:write` | Viewing and sending files |
| `channels:write`, `groups:write`, `im:write`, `mpim:write` | Marking conversations as read. Slack only offers this together with broader permissions; the app uses them for nothing else. |

## Troubleshooting

- **"Slack error … invalid_auth"**: the token is wrong or was revoked. Copy the `xoxp-` token again from **OAuth & Permissions** and paste it in **Settings** (⌘,).
- **"… needs the X permission"**: open your Slack app at [api.slack.com/apps](https://api.slack.com/apps), go to **OAuth & Permissions → User Token Scopes**, add the permission, and click **reinstall your app**.
- **"Gemini free limit reached"**: you've used the free tier's quota for now. Translation resumes automatically; daily limits reset each day. To avoid limits, switch to Claude in Settings.
- **"Gemini: the API key isn't valid"**: create a new key at [aistudio.google.com/apikey](https://aistudio.google.com/apikey) and paste it in Settings (⌘,).
- **"Claude: Your credit balance is too low"**: add credits under **Settings → Billing** in the Claude Console. Make sure the key belongs to the same organization as the credits.
- **No notifications**: go to **System Settings → Notifications → English Slack** and allow notifications. Notifications only arrive while English Slack is running (its window can be closed).
- **The icon doesn't appear**: remove English Slack from the Dock and open it again from `~/Applications`.

## Limitations

- Translates **Japanese → English**. Other languages are shown as they are.
- No notifications for thread replies outside DMs, unless you're mentioned in a top-level message.
- Slack has no "seen by" receipts, so other people can't see whether you've read their messages.

## Updating

```bash
cd english-slack
git pull
./build.sh
```

## Uninstalling

1. Delete **English Slack** from `~/Applications`.
2. Delete `~/Library/Application Support/EnglishSlack` and `~/Library/Caches/EnglishSlack`.
3. At [api.slack.com/apps](https://api.slack.com/apps), open **English Reader** → **Basic Information** → **Delete App**.

## Project layout

```
Sources/        SwiftUI app (Slack client, Gemini/Claude translation, notifications, files)
Icon/           App icon and the script that draws it
build.sh        Builds the app and installs it in ~/Applications
slack-manifest.json   Slack app configuration
```

## License

MIT. See [LICENSE](LICENSE).

*Not affiliated with or endorsed by Slack Technologies or Anthropic.*
