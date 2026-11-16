'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const bridge = require('../www/bluetoothle-background.js');

test('all methods reuse the existing BluetoothLePlugin service', async () => {
    const calls = [];
    global.cordova = { exec(resolve, reject, service, method, args) {
        calls.push({ service, method, args }); resolve({ armed: true });
    } };
    const configuration = { deviceId: 'from-app' };
    await bridge.configure(configuration);
    await bridge.start();
    await bridge.stop();
    await bridge.suspend();
    await bridge.getStatus();
    await bridge.clearEvents();
    await bridge.preflight();
    await bridge.setSession();
    await bridge.setUrionBPHistory(configuration);
    await bridge.prepareAccessorySetup();
    await bridge.finishAccessorySetup();
    assert.deepEqual(calls.map(call => call.service), Array(11).fill('BluetoothLePlugin'));
    assert.deepEqual(calls.map(call => call.method), ['backgroundConfigure', 'backgroundStart', 'backgroundStop', 'backgroundStop', 'backgroundGetStatus', 'backgroundClearEvents', 'backgroundPreflight', 'backgroundSetSession', 'backgroundSetUrionBPHistory', 'backgroundPrepareAccessorySetup', 'backgroundFinishAccessorySetup']);
    assert.deepEqual(calls.map(call => call.args), [[configuration], [{}], [{ disarm: true }], [{ disarm: false }], [{}], [{}], [{}], [{}], [configuration], [{}], [{}]]);
    delete global.cordova;
});

test('native failures and browser-only usage reject clearly', async () => {
    global.cordova = { exec(resolve, reject) { reject('native failed'); } };
    await assert.rejects(bridge.start(), /native failed/);
    global.cordova = { exec(resolve, reject) { reject({ error: 'busy' }); } };
    await assert.rejects(bridge.stop(), /busy/);
    delete global.cordova;
    await assert.rejects(bridge.getStatus(), /native iOS/);
});

test('configuration passes a plain custom request to native without sending or stringifying it', async t => {
    const configuration = {
        deviceId: 'from-app',
        reporting: {
            url: 'https://example.invalid/actions',
            headers: { 'x-auth-token': 'synthetic-token' },
            body: { subject: 'Test', attachment: null, enabled: false }
        }
    };
    const calls = [];
    t.after(() => { delete global.cordova; });
    global.cordova = { exec(resolve, reject, service, method, args) {
        calls.push({ service, method, args }); resolve({ configured: true });
    } };
    await bridge.configure(configuration);
    assert.deepEqual(calls, [{ service: 'BluetoothLePlugin', method: 'backgroundConfigure', args: [configuration] }]);
    assert.equal(typeof calls[0].args[0].reporting.body, 'object');
});
