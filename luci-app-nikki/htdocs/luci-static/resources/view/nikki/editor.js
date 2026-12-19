'use strict';
'require form';
'require view';
'require uci';
'require fs';
'require tools.nikki as nikki';

return view.extend({
    load: function () {
        return Promise.all([
            uci.load('nikki'),
            nikki.listProfiles(),
            nikki.listRuleProviders(),
            nikki.listProxyProviders(),
        ]);
    },
    render: function (data) {
        const subscriptions = uci.sections('nikki', 'subscription');
        const profiles = data[1];
        const ruleProviders = data[2];
        const proxyProviders = data[3];

        // the file in the editor and its content as it was read or last saved
        const loaded = { path: null, content: '' };
        // the service writes this one on every start, so changes to it would not last
        const readOnly = function (path) {
            return path === nikki.runProfilePath;
        };

        let m, s, o;

        m = new form.Map('nikki');

        s = m.section(form.NamedSection, 'editor', 'editor', _('Editor'));

        o = s.option(form.ListValue, '_file', _('Choose File'));
        o.optional = true;

        for (const profile of profiles) {
            o.value(nikki.profilesDir + '/' + profile.name, _('File:') + profile.name);
        };

        for (const subscription of subscriptions) {
            o.value(nikki.subscriptionsDir + '/' + subscription['.name'] + '.yaml', _('Subscription:') + subscription['.name']);
        };

        for (const ruleProvider of ruleProviders) {
            o.value(nikki.ruleProvidersDir + '/' + ruleProvider.name, _('Rule Provider:') + ruleProvider.name);
        };

        for (const proxyProvider of proxyProviders) {
            o.value(nikki.proxyProvidersDir + '/' + proxyProvider.name, _('Proxy Provider:') + proxyProvider.name);
        };

        o.value(nikki.mixinFilePath, _('File for Mixin'));
        o.value(nikki.runProfilePath, _('Profile for Startup'));

        o.description = _('The profile for startup is generated on every start, so it can only be viewed here.');
        o.cfgvalue = function (section_id) {
            return loaded.path;
        };
        o.write = function (section_id, formvalue) {
            return true;
        };
        o.remove = function (section_id) {
            return true;
        };
        o.onchange = function (event, section_id, value) {
            const option = m.lookupOption('_file_content', section_id)[0];
            const element = option.getUIElement(section_id);
            const show = function (content) {
                element.setValue(content);
                loaded.path = value || null;
                // as the textarea gives it back, with its line breaks
                loaded.content = element.getValue();
                // also for the textarea drawn again after a save; null leaves it to the map
                option.readonly = readOnly(value) ? true : null;
                element.node.firstElementChild.readOnly = readOnly(value) || !!m.readonly;
            };
            if (!value) {
                show('');
                return;
            }
            return L.resolveDefault(fs.read_direct(value), '').then(show);
        };

        o = s.option(form.TextValue, '_file_content',);
        o.rows = 25;
        o.wrap = false;
        o.monospace = true;
        o.cfgvalue = function (section_id) {
            return loaded.content;
        };
        o.write = function (section_id, formvalue) {
            if (!loaded.path || readOnly(loaded.path) || formvalue === loaded.content) {
                return;
            }
            return nikki.saveFile(loaded.path, formvalue).then(function () {
                loaded.content = formvalue;
            });
        };
        o.remove = function (section_id) {
            if (!loaded.path || readOnly(loaded.path) || loaded.content === '') {
                return;
            }
            return nikki.saveFile(loaded.path, '').then(function () {
                loaded.content = '';
            });
        };

        return m.render();
    },
    handleSaveApply: function (ev, mode) {
        // nothing is applied when the file could not be saved
        return this.handleSave(ev).then(function () {
            return mode === '0' ? nikki.reload() : nikki.restart();
        });
    },
    handleReset: null
});
