#!/usr/bin/env node
const fs = require('fs');
const { spawn } = require('child_process');

const mission = process.env.MISSION || `${process.env.HOME}/kepo`;
const state = `${mission}/.state`;
const logFile = `${state}/socket.log`;
fs.mkdirSync(state, { recursive: true });

function log(...parts) {
  const line = `[${new Date().toISOString()}] ${parts.map(p => typeof p === 'string' ? p : JSON.stringify(p)).join(' ')}\n`;
  fs.appendFileSync(logFile, line);
}

function loadEnv() {
  const envPath = `${mission}/vigia.env`;
  for (const raw of fs.readFileSync(envPath, 'utf8').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith('#') || !line.includes('=')) continue;
    const idx = line.indexOf('=');
    const key = line.slice(0, idx);
    const val = line.slice(idx + 1);
    if (!process.env[key]) process.env[key] = val;
  }
}

function findChannelId(value, depth = 0) {
  if (!value || depth > 8) return '';
  if (Array.isArray(value)) {
    for (const item of value) {
      const got = findChannelId(item, depth + 1);
      if (got) return got;
    }
    return '';
  }
  if (typeof value === 'object') {
    for (const key of ['channelId', 'channel_id', 'channel', 'cId']) {
      const v = value[key];
      if (typeof v === 'string' && /^[0-9a-f]{20,}$/i.test(v)) return v;
      if (v && typeof v === 'object') {
        const id = v.id;
        if (typeof id === 'string' && /^[0-9a-f]{20,}$/i.test(id)) return id;
      }
    }
    for (const v of Object.values(value)) {
      const got = findChannelId(v, depth + 1);
      if (got) return got;
    }
  }
  return '';
}

function eventName(payload) {
  return payload?.event || payload?.eventType || payload?.type || payload?.name || payload?.body?.event || payload?.body?.eventType || '';
}

function stateKey(channelId) {
  return channelId.replace(/[^A-Za-z0-9]/g, '_');
}

function currentKepoId() {
  try {
    return fs.readFileSync(`${state}/kepo_id`, 'utf8').trim();
  } catch {
    return '';
  }
}

function findByKey(value, names, depth = 0) {
  if (!value || depth > 8) return '';
  if (Array.isArray(value)) {
    for (const item of value) {
      const got = findByKey(item, names, depth + 1);
      if (got) return got;
    }
    return '';
  }
  if (typeof value !== 'object') return '';
  for (const key of names) {
    const v = value[key];
    if (typeof v === 'string' && v) return v;
    if (typeof v === 'number' && Number.isFinite(v)) return String(v);
    if (v && typeof v === 'object') {
      if (typeof v.id === 'string' && v.id) return v.id;
      if (typeof v.messageId === 'string' && v.messageId) return v.messageId;
    }
  }
  for (const v of Object.values(value)) {
    const got = findByKey(v, names, depth + 1);
    if (got) return got;
  }
  return '';
}

function threadRootId(payload, messageId) {
  const root = findByKey(payload, [
    'rootMessageId',
    'threadRootMessageId',
    'parentMessageId',
    'parentId',
    'rootId',
    'threadId',
    'replyToMessageId',
    'replyTo',
    'root',
    'parent',
  ]);
  return root && root !== messageId ? root : '';
}

function fastEmoji(text) {
  const t = String(text || '').toLowerCase();
  if (/dame\s+like|pon(me)?\s+like|no\s+respondas\s+texto|solo\s+(like|reacci[oó]n)|reacciona\s+(con\s+)?(like|👍)/i.test(t)) return 'like';
  if (/dame\s+(fuego|llama)|reacciona\s+(con\s+)?(fuego|llama|fire|🔥)/i.test(t)) return 'fire';
  if (/marca(lo)?\s+como\s+(hecho|recibido)|recibido\s+sin\s+texto|check/i.test(t)) return 'check';
  return '';
}

function react(channelId, messageId, emoji, timestampMilli) {
  if (timestampMilli) fs.writeFileSync(`${state}/${stateKey(channelId)}.last_ts`, String(timestampMilli));
  fs.writeFileSync(`${state}/${stateKey(channelId)}.lastact`, String(Math.floor(Date.now() / 1000)));
  const child = spawn(`${mission}/pm.sh`, ['react', channelId, messageId, emoji], {
    cwd: mission,
    env: process.env,
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  let err = '';
  child.stderr.on('data', d => { err += d.toString(); });
  child.on('close', code => {
    if (code === 0) {
      log('fast-react', channelId, messageId, emoji);
    } else {
      log('fast-react-failed', channelId, messageId, emoji, `code=${code}`, err.slice(-1000));
    }
  });
}

const inFlight = new Set();
const queued = new Set();
function processChannel(channelId) {
  if (!channelId) return;
  const key = `channel:${channelId}`;
  if (inFlight.has(key)) {
    queued.add(key);
    return;
  }
  inFlight.add(key);
  const child = spawn(`${mission}/vigia.sh`, ['--channel', channelId], {
    cwd: mission,
    env: { ...process.env, KEPO_FORCE_PROCESS: '1', KEPO_WAIT_LOCK: '1' },
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  let err = '';
  child.stderr.on('data', d => { err += d.toString(); });
  child.on('close', code => {
    if (code !== 0) log('process-exit', channelId, `code=${code}`, err.slice(-1000));
    inFlight.delete(key);
    if (queued.delete(key)) setTimeout(() => processChannel(channelId), 100);
  });
}

function processEvent(channelId, messageId, rootId, payload) {
  if (!channelId || !messageId) return;
  const eventDir = `${state}/events`;
  fs.mkdirSync(eventDir, { recursive: true });
  const eventFile = `${eventDir}/${stateKey(channelId)}_${stateKey(messageId)}.json`;
  fs.writeFileSync(eventFile, JSON.stringify(payload));
  const child = spawn(`${mission}/vigia.sh`, ['--event', channelId, messageId, rootId || '', eventFile], {
    cwd: mission,
    env: { ...process.env, KEPO_FORCE_PROCESS: '1', KEPO_WAIT_LOCK: '1' },
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  let err = '';
  child.stderr.on('data', d => { err += d.toString(); });
  child.on('close', code => {
    if (code !== 0) log('event-process-exit', channelId, messageId, rootId || '-', `code=${code}`, err.slice(-1000));
    try { fs.unlinkSync(eventFile); } catch (error) {
      if (error.code !== 'ENOENT') log('event-cleanup-failed', eventFile, error.message);
    }
  });
}

function dispatchEvent(payload, handlers = {}) {
  const logEvent = handlers.log || log;
  const reactToMessage = handlers.react || react;
  const processMessageEvent = handlers.processEvent || processEvent;
  const processMessageChannel = handlers.processChannel || processChannel;
  const appId = Object.hasOwn(handlers, 'appId') ? handlers.appId : process.env.PUMBLE_APP_ID;
  const kepoId = Object.hasOwn(handlers, 'kepoId') ? handlers.kepoId : currentKepoId();
  const name = eventName(payload);
  const channelId = findChannelId(payload);
  const body = payload?.body || {};
  // Pumble's live Socket Mode payload uses compact keys: aaId=authorAppId,
  // aId=author. listMessages expands them, so fixtures based only on the REST
  // response miss this distinction.
  const authorAppId = body.authorAppId || body.aaId || findByKey(payload, ['authorAppId', 'aaId']);
  const authorId = body.author || body.authorId || body.aId
    || findByKey(payload, ['author', 'authorId', 'aId', 'senderId', 'userId']);
  if (authorAppId && appId && authorAppId === appId) {
    logEvent('event-skip-own-app', name || 'unknown', channelId || 'no-channel');
    return 'skip-own-app';
  }
  if (authorId && kepoId && authorId === kepoId) {
    logEvent('event-skip-own-user', name || 'unknown', channelId || 'no-channel');
    return 'skip-own-user';
  }

  const messageId = body.mId || body.messageId || payload?.messageId || findByKey(payload, ['mId', 'messageId']);
  const msgText = body.tx || body.text || payload?.text || findByKey(payload, ['tx', 'text', 'messageText']);
  const timestampMilli = body.tsm || body.timestampMilli || payload?.timestampMilli || findByKey(payload, ['tsm', 'timestampMilli', 'timestamp']) || 0;
  const rootId = threadRootId(payload, messageId);
  const emoji = fastEmoji(msgText);
  const kind = name || body.ty || '';
  const isUpdatedMessage = /UPDATED_MESSAGE/i.test(kind);
  const isNewMessage = !isUpdatedMessage && /NEW_MESSAGE|^MESSAGE$/i.test(kind);

  logEvent('event', name || 'unknown', channelId || 'no-channel', messageId || 'no-message', rootId ? `thread=${rootId}` : 'top');
  if (channelId && messageId && emoji && isNewMessage) {
    reactToMessage(channelId, messageId, emoji, timestampMilli);
    return 'react';
  }
  if (channelId && messageId && isNewMessage) {
    processMessageEvent(channelId, messageId, rootId, payload);
    return 'event';
  }
  if (channelId && isNewMessage) {
    processMessageChannel(channelId);
    return 'channel';
  }
  if (channelId && isUpdatedMessage) {
    processMessageChannel(channelId);
    return 'channel';
  }
  return 'ignore';
}

async function websocketUrl() {
  const base = process.env.PUMBLE_API_URL || 'https://api-ga.pumble.com';
  const appId = process.env.PUMBLE_APP_ID;
  const appKey = process.env.PUMBLE_APP_KEY;
  const url = `${base}/apps/${appId}/websocket-connection?appKey=${encodeURIComponent(appKey)}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`websocket URL failed ${res.status}`);
  const data = await res.json();
  if (!data.url) throw new Error('websocket URL response missing url');
  return data.url;
}

async function connect() {
  loadEnv();
  const url = await websocketUrl();
  const host = new URL(url).host;
  log('connecting', host);
  const ws = new WebSocket(url);
  let pingTimer = null;
  let reconnecting = false;
  const reconnect = (why) => {
    if (reconnecting) return;
    reconnecting = true;
    if (pingTimer) clearInterval(pingTimer);
    try { ws.close(); } catch {}
    log('reconnect', why);
    setTimeout(() => connect().catch(e => { log('connect-failed', e.message); setTimeout(() => connect().catch(() => {}), 5000); }), 2000);
  };
  ws.addEventListener('open', () => {
    log('open', host);
    pingTimer = setInterval(() => {
      try { ws.send('ping'); } catch (e) { reconnect(`ping-failed:${e.message}`); }
    }, 25000);
  });
  ws.addEventListener('message', ev => {
    const text = String(ev.data || '');
    if (text === 'pong') return;
    let request;
    try { request = JSON.parse(text); } catch (e) { log('bad-json', text.slice(0, 500)); return; }
    const payload = request.payload || request;
    if (typeof request.correlation_id !== 'undefined') {
      try { ws.send(JSON.stringify({ correlation_id: request.correlation_id, status: 200, message: 'ok' })); } catch {}
    }
    if (payload && typeof payload.body === 'string') {
      try { payload.body = JSON.parse(payload.body); } catch {}
    }
    dispatchEvent(payload);
  });
  ws.addEventListener('close', () => reconnect('close'));
  ws.addEventListener('error', e => reconnect(`error:${e.message || e}`));
}

if (require.main === module) {
  process.on('uncaughtException', e => { log('uncaught', e.stack || e.message); process.exit(1); });
  process.on('unhandledRejection', e => { log('unhandled', e?.stack || e?.message || e); process.exit(1); });
  connect().catch(e => { log('fatal', e.stack || e.message); process.exit(1); });
}

module.exports = { dispatchEvent };
