const test = require('node:test');
const assert = require('node:assert/strict');

const { dispatchEvent } = require('../kepo-socket');

const CHANNEL_ID = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const MESSAGE_ID = 'bbbbbbbbbbbbbbbbbbbbbbbb';

function harness() {
  const calls = [];
  return {
    calls,
    handlers: {
      appId: 'kepo-app',
      kepoId: 'kepo-user',
      log: (...args) => calls.push(['log', ...args]),
      react: (...args) => calls.push(['react', ...args]),
      processEvent: (...args) => calls.push(['event', ...args]),
      processChannel: (...args) => calls.push(['channel', ...args]),
    },
  };
}

test('routes a top-level NEW_MESSAGE through the event path', () => {
  const { calls, handlers } = harness();
  const payload = {
    event: 'NEW_MESSAGE',
    body: {
      channelId: CHANNEL_ID,
      mId: MESSAGE_ID,
      tx: 'Hola Kepo',
      tsm: 123456,
      author: 'member',
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'event');
  const eventCall = calls.find(([type]) => type === 'event');
  assert.deepEqual(eventCall, ['event', CHANNEL_ID, MESSAGE_ID, '', payload]);
  assert.equal(calls.some(([type]) => type === 'channel'), false);
});

test('preserves the thread root when routing a reply event', () => {
  const { calls, handlers } = harness();
  const rootId = 'cccccccccccccccccccccccc';
  const payload = {
    event: 'NEW_MESSAGE',
    body: {
      channelId: CHANNEL_ID,
      mId: MESSAGE_ID,
      rootMessageId: rootId,
      tx: 'Respuesta',
      author: 'member',
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'event');
  assert.deepEqual(calls.find(([type]) => type === 'event'), ['event', CHANNEL_ID, MESSAGE_ID, rootId, payload]);
});

test('keeps UPDATED_MESSAGE on the channel fallback path', () => {
  const { calls, handlers } = harness();
  const payload = {
    event: 'UPDATED_MESSAGE',
    body: { channelId: CHANNEL_ID, mId: MESSAGE_ID, tx: 'Editado' },
  };

  assert.equal(dispatchEvent(payload, handlers), 'channel');
  assert.deepEqual(calls.find(([type]) => type === 'channel'), ['channel', CHANNEL_ID]);
  assert.equal(calls.some(([type]) => type === 'event'), false);
});

test('falls back to channel polling when a new-message event has no message id', () => {
  const { calls, handlers } = harness();
  const payload = {
    event: 'NEW_MESSAGE',
    body: { channelId: CHANNEL_ID, tx: 'Sin id' },
  };

  assert.equal(dispatchEvent(payload, handlers), 'channel');
  assert.deepEqual(calls.find(([type]) => type === 'channel'), ['channel', CHANNEL_ID]);
});

test('preserves the fast-reaction path', () => {
  const { calls, handlers } = harness();
  const payload = {
    event: 'NEW_MESSAGE',
    body: {
      channelId: CHANNEL_ID,
      mId: MESSAGE_ID,
      tx: 'Solo like, no respondas texto',
      tsm: 123456,
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'react');
  assert.deepEqual(calls.find(([type]) => type === 'react'), ['react', CHANNEL_ID, MESSAGE_ID, 'like', 123456]);
  assert.equal(calls.some(([type]) => type === 'event'), false);
});

test('does not process messages emitted by Kepo itself', () => {
  const { calls, handlers } = harness();
  const payload = {
    event: 'NEW_MESSAGE',
    body: {
      channelId: CHANNEL_ID,
      mId: MESSAGE_ID,
      tx: 'Respuesta propia',
      authorAppId: 'kepo-app',
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'skip-own-app');
  assert.equal(calls.some(([type]) => type === 'event' || type === 'channel'), false);
});

test('does not process Kepo compact Socket Mode payloads', () => {
  const { calls, handlers } = harness();
  const payload = {
    eventType: 'NEW_MESSAGE',
    body: {
      cId: CHANNEL_ID,
      mId: MESSAGE_ID,
      tx: 'Para hablar con Kepo usa un canal general del equipo.',
      aId: 'kepo-user',
      aaId: 'kepo-app',
      ty: 'NEW_MESSAGE',
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'skip-own-app');
  assert.equal(calls.some(([type]) => type === 'event' || type === 'channel'), false);
});

test('uses compact author id as a second own-message guard', () => {
  const { calls, handlers } = harness();
  const payload = {
    eventType: 'NEW_MESSAGE',
    body: {
      cId: CHANNEL_ID,
      mId: MESSAGE_ID,
      tx: 'Respuesta propia sin app id',
      aId: 'kepo-user',
      ty: 'NEW_MESSAGE',
    },
  };

  assert.equal(dispatchEvent(payload, handlers), 'skip-own-user');
  assert.equal(calls.some(([type]) => type === 'event' || type === 'channel'), false);
});
