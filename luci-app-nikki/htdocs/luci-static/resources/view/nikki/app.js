'use strict';
'require form';
'require view';
'require uci';
'require poll';
'require ui';
'require tools.nikki as nikki';

function renderStatus(running) {
    return updateStatus(E('input', { id: 'core_status', style: 'border: unset; font-style: italic; font-weight: bold;', readonly: '' }), running);
}

// running: null as long as the router was not asked
function updateStatus(element, running) {
    if (element) {
        element.style.color = (running == null) ? '' : (running ? 'green' : 'red');
        element.value = (running == null) ? '' : (running ? _('Running') : _('Not Running'));
    }
    return element;
}

// what MCP clients that read a JSON file need to connect
function clientConfig(endpoint, token) {
    return JSON.stringify({
        mcpServers: {
            nikki: {
                type: 'http',
                url: endpoint,
                headers: { Authorization: `Bearer ${token}` }
            }
        }
    }, null, 2);
}

// navigator.clipboard only exists on pages served over HTTPS
function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
        return navigator.clipboard.writeText(text);
    }
    const area = E('textarea', { style: 'position: fixed; opacity: 0;' });
    // not as the content of E(), which would read it as HTML
    area.value = text;
    document.body.appendChild(area);
    area.select();
    const copied = document.execCommand('copy');
    document.body.removeChild(area);
    return copied ? Promise.resolve() : Promise.reject(new Error(_('The browser did not allow copying.')));
}

// Ask the endpoint what a client would ask first; the answer tells whether it works.
function testEndpoint(endpoint, token) {
    return fetch(endpoint, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'Authorization': `Bearer ${token}`
        },
        body: JSON.stringify({
            jsonrpc: '2.0',
            id: 1,
            method: 'initialize',
            params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'luci-app-nikki', version: '1' } }
        })
    }).then(function (response) {
        return response.json().catch(function () {
            return null;
        }).then(function (data) {
            if (response.ok && data?.result?.serverInfo) {
                return _('Connected: %s %s, protocol %s.').format(data.result.serverInfo.title ?? data.result.serverInfo.name, data.result.serverInfo.version, data.result.protocolVersion);
            }
            const reason = data?.error?.message ?? `HTTP ${response.status}`;
            return Promise.reject(new Error(response.status === 401
                ? _('%s Save & Apply the token first if you just changed it.').format(reason)
                : reason));
        });
    });
}

return view.extend({
    load: function () {
        return Promise.all([
            uci.load('nikki'),
            nikki.version(),
            nikki.listProfiles()
        ]);
    },
    render: function (data) {
        const subscriptions = uci.sections('nikki', 'subscription');
        const appVersion = data[1].app ?? '';
        const coreVersion = data[1].core ?? '';
        const profiles = data[2];

        let m, s, o;

        m = new form.Map('nikki', _('Nikki'), `${_('Transparent Proxy with Mihomo on OpenWrt.')} <a href="https://github.com/nikkinikki-org/OpenWrt-nikki/wiki" target="_blank">${_('How To Use')}</a>`);

        s = m.section(form.TableSection, 'status', _('Status'));
        s.anonymous = true;

        o = s.option(form.Value, '_app_version', _('App Version'));
        o.readonly = true;
        o.load = function () {
            return appVersion;
        };
        o.write = function () { };

        o = s.option(form.Value, '_core_version', _('Core Version'));
        o.readonly = true;
        o.load = function () {
            return coreVersion;
        };
        o.write = function () { };

        // The page does not wait for the status: the poll fills it in, the first time right away.
        const status = renderStatus(null);
        o = s.option(form.DummyValue, '_core_status', _('Core Status'));
        o.cfgvalue = function () {
            return status;
        };
        poll.add(function () {
            return nikki.status().then(function (running) {
                updateStatus(status, running);
            });
        });

        o = s.option(form.Button, 'reload');
        o.inputstyle = 'action';
        o.inputtitle = _('Reload Service');
        o.onclick = function () {
            return nikki.reload();
        };

        o = s.option(form.Button, 'restart');
        o.inputstyle = 'negative';
        o.inputtitle = _('Restart Service');
        o.onclick = function () {
            return nikki.restart();
        };

        o = s.option(form.Button, 'update_dashboard');
        o.inputstyle = 'positive';
        o.inputtitle = _('Update Dashboard');
        o.onclick = function () {
            return nikki.updateDashboard();
        };

        o = s.option(form.Button, 'open_dashboard');
        o.inputtitle = _('Open Dashboard');
        o.onclick = function () {
            return nikki.openDashboard();
        };

        s = m.section(form.NamedSection, 'config', 'config', _('App Config'));

        o = s.option(form.Flag, 'enabled', _('Enable'));
        o.rmempty = false;

        o = s.option(form.ListValue, 'profile', _('Choose Profile'));
        o.optional = true;

        for (const profile of profiles) {
            o.value('file:' + profile.name, _('File:') + profile.name);
        };

        for (const subscription of subscriptions) {
            o.value('subscription:' + subscription['.name'], _('Subscription:') + subscription['.name']);
        };

        o = s.option(form.Value, 'start_delay', _('Start Delay'));
        o.datatype = 'uinteger';
        o.placeholder = _('Start Immediately');

        o = s.option(form.Flag, 'scheduled_restart', _('Scheduled Restart'));
        o.rmempty = false;

        o = s.option(form.Value, 'scheduled_restart_cron', _('Scheduled Restart Cron'));
        o.retain = true;
        o.rmempty = false;
        o.depends('scheduled_restart', '1');

        o = s.option(form.Flag, 'test_profile', _('Test Profile'));
        o.rmempty = false;

        o = s.option(form.Flag, 'core_only', _('Core Only'));
        o.rmempty = false;

        s = m.section(form.NamedSection, 'procd', 'procd', _('procd Config'));

        s.tab('general', _('General Config'));

        o = s.taboption('general', form.Flag, 'fast_reload', _('Fast Reload'));
        o.rmempty = false;

        s.tab('rlimit', _('RLIMIT Config'));

        o = s.taboption('rlimit', form.Value, 'rlimit_nproc_soft', _('Number of Processes Soft Limit'));
        o.datatype = 'uinteger';

        o = s.taboption('rlimit', form.Value, 'rlimit_nproc_hard', _('Number of Processes Hard Limit'));
        o.datatype = 'uinteger';

        o = s.taboption('rlimit', form.Value, 'rlimit_address_space_soft', _('Address Space Size Soft Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_address_space_hard', _('Address Space Size Hard Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_data_soft', _('Heap Size Soft Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_data_hard', _('Heap Size Hard Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_stack_soft', _('Stack Size Soft Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_stack_hard', _('Stack Size Hard Limit'));
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('rlimit', form.Value, 'rlimit_nofile_soft', _('Number of Open Files Soft Limit'));
        o.datatype = 'uinteger';

        o = s.taboption('rlimit', form.Value, 'rlimit_nofile_hard', _('Number of Open Files Hard Limit'));
        o.datatype = 'uinteger';

        s.tab('environment_variable', _('Environment Variable Config'));

        o = s.taboption('environment_variable', form.Value, 'env_go_max_procs', 'GOMAXPROCS');
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('environment_variable', form.Value, 'env_go_mem_limit', 'GOMEMLIMIT');
        o.datatype = 'uinteger';
        o.placeholder = _('Unlimited');

        o = s.taboption('environment_variable', form.DynamicList, 'env_safe_paths', _('Safe Paths'));
        o.load = function (section_id) {
            return this.super('load', section_id)?.split(':');
        };
        o.write = function (section_id, formvalue) {
            this.super('write', section_id, formvalue?.join(':'));
        };

        o = s.taboption('environment_variable', form.Flag, 'env_disable_loopback_detector', _('Disable Loopback Detector'));
        o.rmempty = false;

        o = s.taboption('environment_variable', form.Flag, 'env_disable_quic_go_gso', _('Disable GSO of quic-go'));
        o.rmempty = false;

        o = s.taboption('environment_variable', form.Flag, 'env_disable_quic_go_ecn', _('Disable ECN of quic-go'));
        o.rmempty = false;

        o = s.taboption('environment_variable', form.Flag, 'env_skip_system_ipv6_check', _('Skip System IPv6 Check'));
        o.rmempty = false;

        s = m.section(form.NamedSection, 'mcp', 'mcp', _('MCP Config'), _('Let AI assistants view and change the configuration of Nikki through the Model Context Protocol (MCP).'));

        o = s.option(form.Flag, 'enabled', _('Enable'));
        o.description = _('Serve MCP over HTTP at the endpoint below. MCP over SSH (/usr/bin/nikki-mcp) works without it.');
        o.rmempty = false;

        o = s.option(form.Flag, 'read_only', _('Read Only'));
        o.description = _('Only allow viewing the status, configuration, files and logs; nothing can be changed.');
        o.rmempty = false;

        o = s.option(form.Flag, 'allow_secrets', _('Allow Reading Secrets'));
        o.description = _('Let the assistant read subscription URLs, passwords and the credentials in profiles. When disabled they are hidden from it, but it can still replace them.');
        o.rmempty = false;

        o = s.option(form.Value, 'confirm_timeout', _('Confirmation Timeout'));
        o.description = _('Seconds the assistant has to confirm the changes it applied before they are rolled back automatically, so that a broken change cannot lock you out. 0 turns the rollback off.');
        o.datatype = 'or("0", and(uinteger, min(30)))';
        o.placeholder = '180';
        o.retain = true;
        o.depends('read_only', '0');

        o = s.option(form.Value, 'token', _('Token'));
        o.description = _('Bearer token required by the HTTP endpoint. Anyone with it can change the configuration of Nikki, so keep it secret.');
        o.password = true;
        o.validate = function (section_id, value) {
            if (value && value.length < 16) {
                return _('The token must have at least 16 characters.');
            }
            return true;
        };
        // the button that generates a token sits right of the text box, beside its control group
        // rather than in it, so that it does not squeeze the button that reveals the token
        o.renderWidget = function (section_id, option_index, cfgvalue) {
            const node = form.Value.prototype.renderWidget.apply(this, arguments);
            const readonly = (this.readonly != null) ? this.readonly : this.map.readonly;
            node.style.display = 'flex';
            node.style.gap = '.2em';
            node.appendChild(E('button', {
                type: 'button',
                class: 'cbi-button cbi-button-action',
                disabled: readonly ? '' : null,
                click: () => {
                    const bytes = new Uint8Array(32);
                    crypto.getRandomValues(bytes);
                    const token = Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
                    this.getUIElement(section_id).setValue(token);
                    this.triggerValidation(section_id);
                }
            }, _('Generate Token')));
            return node;
        };

        const endpoint = `${window.location.protocol}//${window.location.host}/cgi-bin/nikki-mcp`;
        const currentToken = function () {
            return m.lookupOption('token', 'mcp')[0].formvalue('mcp') ?? '';
        };

        o = s.option(form.DummyValue, '_endpoint', _('Endpoint'));
        o.description = _('Add it to the AI client as a streamable HTTP MCP server with the header "Authorization: Bearer &lt;token&gt;". It is served by uhttpd, so it is not available when LuCI runs on nginx.');
        o.cfgvalue = function () {
            return E('code', {}, endpoint);
        };

        o = s.option(form.DummyValue, '_client_config', _('Client Config'));
        o.description = _('For clients that are configured with a JSON file. The copy contains the token, so keep it as secret as the token.');
        o.cfgvalue = function () {
            const result = E('span', { style: 'margin-left: .5em;' });
            const show = function (text, failed) {
                result.style.color = failed ? 'red' : 'green';
                result.textContent = text;
            };
            return E('div', {}, [
                // as text: E() parses a string as HTML, where <token> would be an empty tag
                E('pre', { style: 'margin: 0 0 .5em 0; white-space: pre; overflow-x: auto;' }, document.createTextNode(clientConfig(endpoint, '<token>'))),
                E('button', {
                    type: 'button',
                    class: 'cbi-button cbi-button-action',
                    click: function () {
                        return copyText(clientConfig(endpoint, currentToken())).then(function () {
                            show(_('Copied.'), false);
                        }, function (e) {
                            show(e.message, true);
                        });
                    }
                }, _('Copy')),
                ' ',
                E('button', {
                    type: 'button',
                    class: 'cbi-button cbi-button-neutral',
                    click: ui.createHandlerFn(this, function () {
                        show(_('Testing...'), false);
                        return testEndpoint(endpoint, currentToken()).then(function (text) {
                            show(text, false);
                        }, function (e) {
                            show(e.message, true);
                        });
                    })
                }, _('Test Connection')),
                result
            ]);
        };

        return m.render();
    }
});
