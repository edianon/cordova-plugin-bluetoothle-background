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
    await bridge.setEmpecsGlucose(configuration);
    await bridge.setEmpecsGlucose();
    await bridge.syncEmpecsGlucoseCredential('synthetic-token');
    const session = { accountId: 'test', expiresAt: 4000000000 };
    await bridge.armUrionStepsTest(session);
    await bridge.prepareAccessorySetup();
    await bridge.finishAccessorySetup();
    assert.deepEqual(calls.map(call => call.service), Array(15).fill('BluetoothLePlugin'));
    assert.deepEqual(calls.map(call => call.method), ['backgroundConfigure', 'backgroundStart', 'backgroundStop', 'backgroundStop', 'backgroundGetStatus', 'backgroundClearEvents', 'backgroundPreflight', 'backgroundSetSession', 'backgroundSetUrionBPHistory', 'backgroundSetEmpecsGlucose', 'backgroundSetEmpecsGlucose', 'backgroundSyncEmpecsGlucoseCredential', 'backgroundArmUrionStepsTest', 'backgroundPrepareAccessorySetup', 'backgroundFinishAccessorySetup']);
    assert.deepEqual(calls.map(call => call.args), [[configuration], [{}], [{ disarm: true }], [{ disarm: false }], [{}], [{}], [{}], [{}], [configuration], [configuration], [{}], [{ token: 'synthetic-token' }], [session], [{}], [{}]]);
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

test('thermometer configuration and credential use independent actions on the shared service', async t => {
    const options = { deviceId: 'thermometer' };
    const calls = [];
    t.after(() => { delete global.cordova; });
    global.cordova = { exec(resolve, reject, service, method, args) {
        calls.push({ service, method, args }); resolve({});
    } };
    await bridge.setJumperThermometer(options);
    await bridge.syncJumperThermometerCredential('synthetic-token');
    await bridge.setJumperThermometer();
    assert.deepEqual(calls, [
        { service: 'BluetoothLePlugin', method: 'backgroundSetJumperThermometer', args: [options] },
        { service: 'BluetoothLePlugin', method: 'backgroundSyncJumperThermometerCredential', args: [{ token: 'synthetic-token' }] },
        { service: 'BluetoothLePlugin', method: 'backgroundSetJumperThermometer', args: [{}] }
    ]);
});

test('oximeter configuration preserves an independently disabled start prompt', async t => {
    const options = { deviceId: 'oximeter', notifyStarted: false, notifyUpload: true };
    const calls = [];
    t.after(() => { delete global.cordova; });
    global.cordova = { exec(resolve, reject, service, method, args) {
        calls.push({ service, method, args }); resolve({});
    } };
    await bridge.setJumperOximeter(options);
    await bridge.syncJumperOximeterCredential('synthetic-token');
    await bridge.setJumperOximeter();
    assert.deepEqual(calls, [
        { service: 'BluetoothLePlugin', method: 'backgroundSetJumperOximeter', args: [options] },
        { service: 'BluetoothLePlugin', method: 'backgroundSyncJumperOximeterCredential', args: [{ token: 'synthetic-token' }] },
        { service: 'BluetoothLePlugin', method: 'backgroundSetJumperOximeter', args: [{}] }
    ]);
});

test('a timed step test passes seconds separately from the saved session', async t => {
    const session = { accountId: 'test', expiresAt: 4000000000 };
    t.after(() => { delete global.cordova; });
    global.cordova = { exec(resolve, reject, service, method, args) {
        assert.equal(method, 'backgroundArmUrionStepsTest');
        assert.deepEqual(args, [{ ...session, delaySeconds: 60 }]);
        resolve({});
    } };
    await bridge.armUrionStepsTest(session, 60);
    assert.equal(session.delaySeconds, undefined);
});

test('setSession can persist local notifications separately from the caller session object', async t => {
    const session = { accountId: 'test', expiresAt: 4000000000 };
    const notifications = { diagnosticUrionFrames: true, incidentDelivery: { title: 'Sent', body: 'Received' } };
    t.after(() => { delete global.cordova; });
    global.cordova = { exec(resolve, reject, service, method, args) {
        assert.equal(method, 'backgroundSetSession');
        assert.deepEqual(args, [{ ...session, localNotifications: notifications }]);
        resolve({});
    } };
    await bridge.setSession(session, notifications);
    assert.equal(session.localNotifications, undefined);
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
