'use strict';
'require baseclass';
'require uci';
'require fs';
'require rpc';
'require request';

// on its own, so that it cannot hold up the calls that would be sent together with it
const callRCList = rpc.declare({
    object: 'rc',
    method: 'list',
    params: ['name'],
    expect: { '': {} },
    nobatch: true
});

const callRCInit = rpc.declare({
    object: 'rc',
    method: 'init',
    params: ['name', 'action'],
    expect: { '': {} }
});

const callFileWrite = rpc.declare({
    object: 'file',
    method: 'write',
    params: ['path', 'data', 'append', 'mode']
});

const callNikkiVersion = rpc.declare({
    object: 'luci.nikki',
    method: 'version',
    expect: { '': {} }
});

const callNikkiStatus = rpc.declare({
    object: 'luci.nikki',
    method: 'status',
    expect: { '': {} },
    nobatch: true
});

const callNikkiProfile = rpc.declare({
    object: 'luci.nikki',
    method: 'profile',
    params: ['defaults'],
    expect: { '': {} }
});

const callNikkiDashboard = rpc.declare({
    object: 'luci.nikki',
    method: 'dashboard',
    expect: { '': {} }
});

const callNikkiUpdateSubscription = rpc.declare({
    object: 'luci.nikki',
    method: 'update_subscription',
    params: ['section_id'],
    expect: { '': {} }
});

const callNikkiAPI = rpc.declare({
    object: 'luci.nikki',
    method: 'api',
    params: ['method', 'path', 'query', 'body'],
    expect: { '': {} }
});

const callNikkiProxyGroups = rpc.declare({
    object: 'luci.nikki',
    method: 'proxy_groups',
    expect: { groups: [] }
});

const callNikkiUpdateSubscriptions = rpc.declare({
    object: 'luci.nikki',
    method: 'update_subscriptions',
    expect: { '': {} }
});

const callNikkiSubscriptionStatus = rpc.declare({
    object: 'luci.nikki',
    method: 'subscription_status',
    expect: { subscriptions: {} }
});

const callNikkiLogTail = rpc.declare({
    object: 'luci.nikki',
    method: 'log_tail',
    params: ['name', 'offset', 'marker'],
    expect: { '': {} }
});

const callNikkiSaveFile = rpc.declare({
    object: 'luci.nikki',
    method: 'save_file',
    params: ['path', 'data', 'append', 'commit'],
    expect: { '': {} }
});

const callNikkiGetIdentifiers = rpc.declare({
    object: 'luci.nikki',
    method: 'get_identifiers',
    expect: { '': {} }
});

const callNikkiDebug = rpc.declare({
    object: 'luci.nikki',
    method: 'debug',
    expect: { '': {} }
});

const homeDir = '/etc/nikki';
const profilesDir = `${homeDir}/profiles`;
const subscriptionsDir = `${homeDir}/subscriptions`;
const mixinFilePath = `${homeDir}/mixin.yaml`;
const runDir = `${homeDir}/run`;
const runProfilePath = `${runDir}/config.yaml`;
const providersDir = `${runDir}/providers`;
const ruleProvidersDir = `${providersDir}/rule`;
const proxyProvidersDir = `${providersDir}/proxy`;
const logDir = `/var/log/nikki`;
const appLogPath = `${logDir}/app.log`;
const coreLogPath = `${logDir}/core.log`;
const debugLogPath = `${logDir}/debug.log`;
const nftDir = `${homeDir}/nftables`;

return baseclass.extend({
    homeDir: homeDir,
    profilesDir: profilesDir,
    subscriptionsDir: subscriptionsDir,
    mixinFilePath: mixinFilePath,
    runDir: runDir,
    runProfilePath: runProfilePath,
    ruleProvidersDir: ruleProvidersDir,
    proxyProvidersDir: proxyProvidersDir,
    appLogPath: appLogPath,
    coreLogPath: coreLogPath,
    debugLogPath: debugLogPath,

    // Whether the core runs: true or false. The router is asked through the app, which answers at
    // once. The init script does not while the service starts, reloads or checks a profile; it is
    // only asked by a session that was opened before the app got this call.
    status: function () {
        return L.resolveDefault(callNikkiStatus(), {}).then(function (result) {
            if (typeof result?.running == 'boolean') {
                return result.running;
            }
            return L.resolveDefault(callRCList('nikki'), {}).then(function (services) {
                return services?.nikki?.running === true;
            });
        });
    },

    reload: function () {
        return callRCInit('nikki', 'reload');
    },

    restart: function () {
        return callRCInit('nikki', 'restart');
    },

    writefile: function (path, data, mode) {
        data = (data != null) ? String(data) : '';
        mode = (mode != null) ? mode : 0o644;

        const encoder = new TextEncoder();
        const decoder = new TextDecoder();
        const chunkSize = 8 * 1024;

        const bytes = encoder.encode(data);

        if (bytes.length <= chunkSize) {
            return callFileWrite(path, data, false, mode);
        }

        let promise = Promise.resolve();
        for(let offset = 0; offset < bytes.length; offset += chunkSize) {
            const chunkStart = offset;
            const chunkEnd = Math.min(offset + chunkSize, bytes.length);
            const isLastChunk = chunkEnd === bytes.length;
            const chunkBytes = bytes.slice(chunkStart, chunkEnd);
            const chunk = decoder.decode(chunkBytes, { stream: !isLastChunk });
            const append = offset > 0;
            promise = promise.then(() => callFileWrite(path, chunk, append, mode));
        }

        return promise;
    },

    // Replace a file in one step: the content goes to the router in chunks, and YAML files are
    // only saved when they can be parsed. Rejects with the reason otherwise.
    saveFile: function (path, data) {
        data = (data != null) ? String(data) : '';

        const encoder = new TextEncoder();
        const decoder = new TextDecoder();
        const chunkSize = 8 * 1024;
        const bytes = encoder.encode(data);

        const chunks = [];
        for (let offset = 0; offset < bytes.length; offset += chunkSize) {
            const end = Math.min(offset + chunkSize, bytes.length);
            chunks.push(decoder.decode(bytes.slice(offset, end), { stream: end < bytes.length }));
        }
        if (chunks.length === 0) {
            chunks.push('');
        }

        let promise = Promise.resolve();
        chunks.forEach(function (chunk, index) {
            const last = index === chunks.length - 1;
            promise = promise.then(function () {
                return callNikkiSaveFile(path, chunk, index > 0, last);
            }).then(function (result) {
                if (!result?.success) {
                    return Promise.reject(new Error(result?.error ?? _('Unable to save %s').format(path)));
                }
            });
        });
        return promise;
    },

    version: function () {
        return callNikkiVersion();
    },

    proxyGroups: function () {
        return L.resolveDefault(callNikkiProxyGroups(), []);
    },

    updateSubscriptions: function () {
        return callNikkiUpdateSubscriptions();
    },

    // null when the router could not be asked
    subscriptionStatus: function () {
        return L.resolveDefault(callNikkiSubscriptionStatus(), null);
    },

    // the lines of a log written since the last call; pass the offset and marker it returned
    logTail: function (name, offset, marker) {
        return callNikkiLogTail(name, offset, marker);
    },

    profile: function (defaults) {
        return callNikkiProfile(defaults);
    },

    updateSubscription: function (section_id) {
        return callNikkiUpdateSubscription(section_id);
    },

    updateDashboard: function () {
        return callNikkiAPI('POST', '/upgrade/ui');
    },

    openDashboard: async function () {
        // without a dashboard of its own, the core gets the one that the package ships
        await L.resolveDefault(callNikkiDashboard(), null);
        const profile = await callNikkiProfile({
            'external-ui-name': null,
            'external-controller': null,
            'external-controller-tls': null,
            'secret': null
        });
        const uiName = profile['external-ui-name'];
        const apiListen = profile['external-controller'];
        const apiTLSListen = profile['external-controller-tls'];
        const apiSecret = profile['secret'] ?? '';
        if (!apiListen && !apiTLSListen) {
            return Promise.reject('API has not been configured');
        }

        let protocol;
        let port;
        if (apiTLSListen) {
            protocol = 'https';
            port = apiTLSListen.substring(apiTLSListen.lastIndexOf(':') + 1);
        } else {
            protocol = 'http';
            port = apiListen.substring(apiListen.lastIndexOf(':') + 1);
        }

        const params = {
            host: window.location.hostname,
            hostname: window.location.hostname,
            port: port,
            secret: apiSecret
        };
        const query = new URLSearchParams(params).toString();
        let url;
        if (uiName) {
            url = `${protocol}://${window.location.hostname}:${port}/ui/${uiName}/?${query}`;
        } else {
            url = `${protocol}://${window.location.hostname}:${port}/ui/?${query}`;
        }

        setTimeout(function () { window.open(url, '_blank') }, 0);

        return Promise.resolve();
    },

    getIdentifiers: function () {
        return callNikkiGetIdentifiers();
    },

    listProfiles: function () {
        return L.resolveDefault(fs.list(this.profilesDir), []);
    },

    listRuleProviders: function () {
        return L.resolveDefault(fs.list(this.ruleProvidersDir), []);
    },

    listProxyProviders: function () {
        return L.resolveDefault(fs.list(this.proxyProvidersDir), []);
    },

    getAppLog: function () {
        return L.resolveDefault(fs.read_direct(this.appLogPath));
    },

    getCoreLog: function () {
        return L.resolveDefault(fs.read_direct(this.coreLogPath));
    },

    clearAppLog: function () {
        return this.writefile(this.appLogPath, '');
    },

    clearCoreLog: function () {
        return this.writefile(this.coreLogPath, '');
    },

    debug: function () {
        return callNikkiDebug();
    },
})
