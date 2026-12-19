'use strict';
'require form';
'require view';
'require uci';
'require fs';
'require poll';
'require tools.nikki as nikki';

// the most of a log that is kept on the page
const CONTENT_LIMIT = 1024 * 1024;

// Show a log in a textarea as it grows. Only what was written since the last poll is fetched, and
// only while the tab of the log is shown. The view stays at the end unless it was scrolled up.
function followLog(option, name, tail) {
    const state = {
        offset: tail?.offset ?? 0,
        marker: tail?.marker ?? '',
        content: tail?.data ?? '',
        follow: true,
        // a clear makes the answers to polls that were already on the way useless
        generation: 0,
        busy: false,
        textarea: null
    };

    const atEnd = function (textarea) {
        return textarea.scrollTop + textarea.clientHeight >= textarea.scrollHeight - 8;
    };

    const show = function (textarea) {
        if (textarea.value !== state.content) {
            const top = textarea.scrollTop;
            textarea.value = state.content;
            textarea.scrollTop = top;
        }
        if (state.follow) {
            textarea.scrollTop = textarea.scrollHeight;
        }
    };

    // the textarea, which is drawn again when the settings on the page are saved
    const element = function () {
        // nothing is drawn before the map is rendered
        if (!option.map?.root) {
            return null;
        }
        const textarea = option.getUIElement('log')?.node?.firstElementChild ?? null;
        if (textarea && textarea !== state.textarea) {
            state.textarea = textarea;
            textarea.addEventListener('scroll', function () {
                state.follow = atEnd(textarea);
            });
            textarea.closest('[data-tab]')?.addEventListener('cbi-tab-active', function () {
                show(textarea);
                update();
            });
        }
        return textarea;
    };

    const update = function () {
        const textarea = element();
        if (!textarea || textarea.offsetParent === null || state.busy) {
            return Promise.resolve();
        }
        const generation = state.generation;
        state.busy = true;
        return nikki.logTail(name, state.offset, state.marker).then(function (tail) {
            if (generation !== state.generation || typeof tail?.offset !== 'number') {
                return;
            }
            let content = tail.reset ? tail.data : state.content + tail.data;
            if (content.length > CONTENT_LIMIT) {
                content = content.substring(content.indexOf('\n', content.length - CONTENT_LIMIT) + 1);
            }
            state.content = content;
            state.offset = tail.offset;
            state.marker = tail.marker;
        }).catch(function () {
            // tried again with the next poll
        }).finally(function () {
            state.busy = false;
            const textarea = element();
            if (textarea && textarea.offsetParent !== null) {
                show(textarea);
            }
        });
    };

    option.rows = 25;
    option.wrap = false;
    option.readonly = true;
    option.cfgvalue = function (section_id) {
        return state.content;
    };
    option.write = function (section_id, formvalue) {
        return true;
    };
    option.remove = function (section_id) {
        return true;
    };

    return {
        // polls once the page is drawn
        start: function () {
            poll.add(update);
        },
        clear: function () {
            state.generation++;
            state.content = '';
            state.offset = 0;
            state.marker = '';
            const textarea = element();
            if (textarea) {
                show(textarea);
            }
        },
        scrollToEnd: function () {
            state.follow = true;
            const textarea = element();
            if (textarea) {
                show(textarea);
            }
        }
    };
}

return view.extend({
    load: function () {
        return Promise.all([
            uci.load('nikki'),
            L.resolveDefault(nikki.logTail('app', 0, ''), {}),
            L.resolveDefault(nikki.logTail('core', 0, ''), {})
        ]);
    },
    render: function (data) {
        const appLog = data[1];
        const coreLog = data[2];

        let m, s, o;

        m = new form.Map('nikki');

        s = m.section(form.NamedSection, 'log', 'log', _('Log'));

        s.tab('log_config', _('Log Config'));

        o = s.taboption('log_config', form.Flag, 'clear_at_stop', _('Clear At Stop'));
        o.rmempty = false;

        o = s.taboption('log_config', form.Flag, 'scheduled_clear', _('Scheduled Clear'));
        o.rmempty = false;

        o = s.taboption('log_config', form.Value, 'scheduled_clear_cron', _('Scheduled Clear Cron'));
        o.retain = true;
        o.rmempty = false;
        o.depends('scheduled_clear', '1');

        o = s.taboption('log_config', form.Value, 'scheduled_clear_size_limit', _('Scheduled Clear Size Limit'));
        o.description = _('A log larger than this is trimmed to its newest half.');
        o.retain = true;
        o.rmempty = false;
        o.datatype = 'uinteger';
        o.depends('scheduled_clear', '1');

        o = s.taboption('log_config', form.ListValue, 'scheduled_clear_size_limit_unit', _('Scheduled Clear Size Limit Unit'));
        o.retain = true;
        o.rmempty = false;
        o.depends('scheduled_clear', '1');
        o.value('KB', 'KB');
        o.value('MB', 'MB');
        o.value('GB', 'GB');

        s.tab('app_log', _('App Log'));

        let appLogView;

        o = s.taboption('app_log', form.Button, 'clear_app_log');
        o.inputstyle = 'negative';
        o.inputtitle = _('Clear Log');
        o.onclick = function () {
            return nikki.clearAppLog().then(function () {
                appLogView.clear();
            });
        };

        o = s.taboption('app_log', form.TextValue, '_app_log');
        appLogView = followLog(o, 'app', appLog);

        o = s.taboption('app_log', form.Button, 'scroll_app_log_to_bottom');
        o.inputtitle = _('Scroll To Bottom');
        o.onclick = function () {
            appLogView.scrollToEnd();
        };

        s.tab('core_log', _('Core Log'));

        let coreLogView;

        o = s.taboption('core_log', form.Button, 'clear_core_log');
        o.inputstyle = 'negative';
        o.inputtitle = _('Clear Log');
        o.onclick = function () {
            return nikki.clearCoreLog().then(function () {
                coreLogView.clear();
            });
        };

        o = s.taboption('core_log', form.TextValue, '_core_log');
        coreLogView = followLog(o, 'core', coreLog);

        o = s.taboption('core_log', form.Button, 'scroll_core_log_to_bottom');
        o.inputtitle = _('Scroll To Bottom');
        o.onclick = function () {
            coreLogView.scrollToEnd();
        };

        s.tab('debug_log', _('Debug Log'));

        o = s.taboption('debug_log', form.Button, '_generate_download_debug_log');
        o.inputstyle = 'negative';
        o.inputtitle = _('Generate & Download');
        o.onclick = function () {
            return nikki.debug().then(function () {
                return fs.read_direct(nikki.debugLogPath, 'blob');
            }).then(function (data) {
                const url = window.URL.createObjectURL(new Blob([data], { type: 'text/markdown' }));
                const link = E('a', { href: url, download: 'debug.log' });
                document.body.appendChild(link);
                link.click();
                document.body.removeChild(link);
                window.URL.revokeObjectURL(url);
            });
        };

        return m.render().then(function (node) {
            appLogView.start();
            coreLogView.start();
            return node;
        });
    }
});
