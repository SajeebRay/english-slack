// Slack Web API client using your personal (user) token.
const fs = require('fs');
const path = require('path');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class Slack {
  constructor(token) {
    this.token = token;
  }

  /** Reads use GET; writes (post = true) send a form body so message text never goes in a URL. */
  async call(method, params = {}, post = false) {
    let url = `https://slack.com/api/${method}`;
    const opts = { headers: { Authorization: `Bearer ${this.token}` } };
    if (post) {
      opts.method = 'POST';
      opts.headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=utf-8';
      opts.body = new URLSearchParams(params).toString();
    } else {
      const q = new URLSearchParams(params).toString();
      if (q) url += `?${q}`;
    }
    const res = await fetch(url, opts);
    if (res.status === 429) {
      await sleep(Number(res.headers.get('retry-after') || 5) * 1000);
      return this.call(method, params, post);
    }
    const json = await res.json().catch(() => null);
    if (!json) throw new Error('Unexpected response from Slack.');
    if (!json.ok) {
      const err = json.error || 'unknown_error';
      let hint = '';
      if (err === 'invalid_auth' || err === 'not_authed') {
        hint = ' Check the Slack token in Settings (it should start with xoxp-).';
      } else if (err === 'missing_scope') {
        hint = ` Your Slack app needs the ${json.needed || ''} permission: add it under OAuth & Permissions → User Token Scopes, then reinstall.`;
      }
      throw new Error(`Slack error in ${method}: ${err}.${hint}`);
    }
    return json;
  }

  async paged(method, params, key) {
    const out = [];
    let cursor = '';
    do {
      const p = { ...params };
      if (cursor) p.cursor = cursor;
      const json = await this.call(method, p);
      out.push(...(json[key] || []));
      cursor = json.response_metadata?.next_cursor || '';
    } while (cursor);
    return out;
  }

  async authTest() {
    const j = await this.call('auth.test');
    return { teamID: j.team_id || '', teamName: j.team || '', userID: j.user_id || '' };
  }

  /** user ID -> display name */
  async userNames() {
    const members = await this.paged('users.list', { limit: '200' }, 'members');
    const names = {};
    for (const m of members) {
      const p = m.profile || {};
      names[m.id] = p.display_name || p.real_name || m.real_name || m.name || m.id;
    }
    return names;
  }

  async conversations(names) {
    const raw = await this.paged(
      'conversations.list',
      { types: 'public_channel,private_channel,mpim,im', exclude_archived: 'true', limit: '200' },
      'channels'
    );
    const out = [];
    for (const c of raw) {
      if (c.is_im) {
        if (c.is_user_deleted || c.user === 'USLACKBOT') continue;
        out.push({ id: c.id, name: names[c.user] || c.user, kind: 'dm' });
      } else if (c.is_mpim) {
        // "mpdm-alice--bob--carol-1" -> "alice, bob, carol"
        let n = c.name || 'group';
        if (n.startsWith('mpdm-')) n = n.slice(5);
        const dash = n.lastIndexOf('-');
        if (dash > 0) n = n.slice(0, dash);
        out.push({ id: c.id, name: n.split('--').join(', '), kind: 'group' });
      } else if (c.is_member) {
        out.push({ id: c.id, name: c.name || c.id, kind: c.is_private ? 'private' : 'channel' });
      }
    }
    const rank = (c) => (c.kind === 'dm' || c.kind === 'group' ? 1 : 0);
    return out.sort((a, b) => rank(a) - rank(b) || a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
  }

  async history(channel, limit = 50, oldest) {
    const p = { channel, limit: String(limit) };
    if (oldest) p.oldest = oldest;
    const j = await this.call('conversations.history', p);
    return parse(j.messages).reverse(); // oldest first
  }

  async replies(channel, ts) {
    const j = await this.call('conversations.replies', { channel, ts, limit: '200' });
    return parse(j.messages);
  }

  /** The timestamp up to which you've read this conversation in Slack. */
  async lastRead(channel) {
    const j = await this.call('conversations.info', { channel });
    return j.channel?.last_read || '0';
  }

  /** Marks the conversation as read in Slack up to ts (clears Slack's unread badge). */
  markRead(channel, ts) {
    return this.call('conversations.mark', { channel, ts }, true);
  }

  /** Posts as you. threadTs = reply in that thread. */
  send(channel, text, threadTs) {
    const p = { channel, text };
    if (threadTs) p.thread_ts = threadTs;
    return this.call('chat.postMessage', p, true);
  }

  async setReaction(channel, ts, name, add) {
    try {
      await this.call(add ? 'reactions.add' : 'reactions.remove', { channel, timestamp: ts, name }, true);
    } catch (e) {
      if (!/already_reacted|no_reaction/.test(e.message)) throw e; // already in the desired state
    }
  }

  /** Uploads files to a conversation (optionally in a thread, with a message). */
  async upload(filePaths, channel, threadTs, comment) {
    const files = [];
    for (const p of filePaths) {
      const data = fs.readFileSync(p);
      const name = path.basename(p);
      const j = await this.call('files.getUploadURLExternal', { filename: name, length: String(data.length) }, true);
      if (!j.upload_url || !j.file_id) throw new Error(`Slack didn't return an upload address for ${name}.`);
      const res = await fetch(j.upload_url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body: data,
      });
      if (!res.ok) throw new Error(`Uploading ${name} failed.`);
      files.push({ id: j.file_id, title: name });
    }
    const p = { files: JSON.stringify(files), channel_id: channel };
    if (threadTs) p.thread_ts = threadTs;
    if (comment) p.initial_comment = comment;
    await this.call('files.completeUploadExternal', p, true);
  }

  /** Downloads a private Slack file with your token. */
  async download(url) {
    const res = await fetch(url, { headers: { Authorization: `Bearer ${this.token}` } });
    const type = res.headers.get('content-type') || '';
    if (!res.ok || type.includes('text/html')) {
      throw new Error("Couldn't download the file. Your Slack app may need the files:read permission.");
    }
    return { data: Buffer.from(await res.arrayBuffer()), type };
  }
}

const HIDDEN = new Set(['channel_join', 'channel_leave', 'group_join', 'group_leave']);

function parse(list) {
  return (list || [])
    .filter((m) => m.ts && !HIDDEN.has(m.subtype))
    .map((m) => {
      const files = (m.files || [])
        .filter((f) => f.name || f.title)
        .map((f) => ({
          id: f.id,
          name: f.name || f.title,
          mimetype: f.mimetype || '',
          permalink: f.permalink,
          url: f.url_private_download || f.url_private,
          thumb: f.thumb_720 || f.thumb_480 || f.thumb_360 || f.thumb_pdf,
        }));
      return {
        ts: m.ts,
        user: m.user,
        botName: m.bot_profile?.name || m.username,
        text: m.text || '',
        threadTs: m.thread_ts,
        replyCount: m.reply_count || 0,
        files,
        reactions: (m.reactions || []).map((r) => ({ name: r.name, count: r.count || 0, users: r.users || [] })),
      };
    })
    .filter((m) => m.text || m.files.length);
}

module.exports = { Slack };
