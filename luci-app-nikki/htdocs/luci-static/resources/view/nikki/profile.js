'use strict';
'require form';
'require view';
'require uci';
'require ui';
'require dom';
'require tools.nikki as nikki';

return view.extend({
    load: function () {
        return Promise.all([
            uci.load('nikki'),
            nikki.subscriptionStatus()
        ]);
    },
    render: function (data) {
        // what the router reports about the subscriptions, fetched again while updates run
        let status = data[1] ?? {};
        let watching = null;

        const fill = function (node) {
            const state = status[node.getAttribute('data-subscription')] ?? {};
            const field = node.getAttribute('data-field');
            if (field !== 'update') {
                dom.content(node, state[field] ?? '-');
            } else if (state.updating) {
                dom.content(node, E('em', {}, _('Updating...')));
            } else {
                dom.content(node, [
                    state.update ?? '-',
                    state.success === '0' ? E('div', { style: 'color: red;' }, _('Last update failed')) : ''
                ]);
            }
        };

        const refresh = function () {
            document.querySelectorAll('[data-subscription][data-field]').forEach(fill);
        };

        const updating = function () {
            return Object.keys(status).some(function (name) {
                return status[name].updating;
            });
        };

        // Fetch the status until no update runs anymore. An update that was just started may not
        // be reported yet, so the status is fetched for some time at least.
        const watch = function (atLeast) {
            const until = Date.now() + (atLeast ?? 0);
            if (watching) {
                watching.until = Math.max(watching.until, until);
                return watching.promise;
            }
            watching = { until: until };
            watching.promise = new Promise(function (resolve) {
                // the router may be restarting; after about a minute without an answer, give up
                let failures = 0;
                const step = function () {
                    nikki.subscriptionStatus().then(function (result) {
                        if (result) {
                            status = result;
                            failures = 0;
                            refresh();
                        } else {
                            failures++;
                        }
                        if (failures < 30 && (updating() || Date.now() < watching.until)) {
                            window.setTimeout(step, 2000);
                        } else {
                            watching = null;
                            resolve();
                        }
                    });
                };
                window.setTimeout(step, 1000);
            });
            return watching.promise;
        };

        const started = function (names, result) {
            if (!result?.success) {
                ui.addNotification(null, E('p', {}, _('The update could not be started. Save & Apply new subscriptions before updating them.')), 'error');
                return;
            }
            for (const name of names) {
                status[name] = Object.assign({}, status[name], { updating: true });
            }
            refresh();
            return watch(5000);
        };

        const cell = function (field) {
            return function (section_id) {
                const node = E('span', { 'data-subscription': section_id, 'data-field': field });
                fill(node);
                return node;
            };
        };

        let m, s, o, so;

        m = new form.Map('nikki');

        s = m.section(form.NamedSection, 'config', 'config', _('Profile'));

        o = s.option(form.FileUpload, '_upload_profile', _('Upload Profile'));
        o.browser = true;
        o.enable_download = true;
        o.root_directory = nikki.profilesDir;
        o.write = function (section_id, formvalue) {
            return true;
        };

        o = s.option(form.Flag, 'scheduled_subscription_update', _('Scheduled Subscription Update'));
        o.description = _('Update all subscriptions on a schedule, and reload the service when the subscription in use changed.');
        o.rmempty = false;

        o = s.option(form.Value, 'scheduled_subscription_update_cron', _('Scheduled Subscription Update Cron'));
        o.retain = true;
        o.rmempty = false;
        o.depends('scheduled_subscription_update', '1');

        o = s.option(form.Button, '_update_subscriptions', _('Update All Subscriptions'));
        o.inputstyle = 'positive';
        o.inputtitle = _('Update All');
        o.onclick = function () {
            return nikki.updateSubscriptions().then(function (result) {
                return started(Object.keys(status), result);
            });
        };

        s = m.section(form.GridSection, 'subscription', _('Subscription'));
        s.addremove = true;
        s.anonymous = false;
        s.sortable = true;
        s.modaltitle = _('Edit Subscription');
        s.handleRemove = function (section_id, ev) {
            for (const header of uci.sections('nikki', 'subscription_header')) {
                if (header.subscription === section_id) {
                    uci.remove('nikki', header['.name']);
                }
            }
            return this.super('handleRemove', [section_id, ev]);
        };

        o = s.option(form.DummyValue, '_used', _('Used'));
        o.modalonly = false;
        o.textvalue = cell('used');

        o = s.option(form.DummyValue, '_total', _('Total'));
        o.modalonly = false;
        o.textvalue = cell('total');

        o = s.option(form.DummyValue, '_expire', _('Expire At'));
        o.modalonly = false;
        o.textvalue = cell('expire');

        o = s.option(form.DummyValue, '_update', _('Update At'));
        o.modalonly = false;
        o.textvalue = cell('update');

        o = s.option(form.Button, 'update_subscription');
        o.editable = true;
        o.inputstyle = 'positive';
        o.inputtitle = _('Update');
        o.modalonly = false;
        o.onclick = function (ev, section_id) {
            return nikki.updateSubscription(section_id).then(function (result) {
                return started([section_id], result);
            });
        };

        o = s.option(form.Value, 'info_url', _('Subscription Info Url'));
        o.modalonly = true;

        o = s.option(form.Value, 'url', _('Subscription Url'));
        o.modalonly = true;
        o.rmempty = false;

        o = s.option(form.Value, 'user_agent', _('User Agent'));
        o.default = 'clash';
        o.modalonly = true;
        o.rmempty = false;
        o.value('clash');
        o.value('clash.meta');
        o.value('mihomo');

        o = s.option(form.ListValue, 'prefer', _('Prefer'));
        o.default = 'remote';
        o.modalonly = true;
        o.rmempty = false;
        o.value('remote', _('Remote'));
        o.value('local', _('Local'));

        o = s.option(form.SectionValue, '_headers', form.TableSection, 'subscription_header', _('Headers'));
        o.modalonly = true;
        o.subsection.addremove = true;
        o.subsection.anonymous = true;
        o.subsection.sortable = true;
        o.subsection.filter = function (section_id) {
            const subscription = uci.get('nikki', section_id, 'subscription');
            return !subscription || subscription === this.parentoption.section.section;
        };
        o.parse = function (section_id) {
            for (const header_section of this.subsection.cfgsections()) {
                uci.set('nikki', header_section, 'subscription', section_id);
            }
            return this.subsection.parse(section_id);
        };

        so = o.subsection.option(form.Value, 'name', _('Header Name'));
        so.rmempty = false;

        so = o.subsection.option(form.Value, 'value', _('Header Value'));
        so.rmempty = false;

        so = o.subsection.option(form.Flag, 'for_info', _('Use for Subscription Info'));
        so.default = '1';
        so.rmempty = false;

        so = o.subsection.option(form.Flag, 'for_content', _('Use for Subscription Content'));
        so.default = '1';
        so.rmempty = false;

        if (updating()) {
            watch();
        }

        return m.render();
    }
});
