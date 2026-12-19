#!/usr/bin/env python3
"""Check that the schema of the MCP server still matches the rest of the repository.

nikki/files/ucode/mcp/schema.uc tells AI assistants which sections and options the configuration
has. This script collects the sections and options from the places that define or use them (the
default configuration, the LuCI views and the scripts of the service) and reports

- options that exist there but not in the schema (the assistant cannot see or set them),
- options of the schema that nothing uses anymore,
- options whose kind (switch, list, choice) or allowed values in LuCI differ from those in the schema.

Run it from anywhere: python3 .github/scripts/check-mcp-schema.py
It exits with 1 when something differs.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FILES = ROOT / 'nikki' / 'files'
VIEWS = ROOT / 'luci-app-nikki' / 'htdocs' / 'luci-static' / 'resources' / 'view' / 'nikki'
SCHEMA = FILES / 'ucode' / 'mcp' / 'schema.uc'

# section types that only exist for the LuCI pages
VIEW_ONLY_TYPES = {'status', 'editor'}

# form elements that store nothing
VIRTUAL_WIDGETS = {'Button', 'DummyValue', 'SectionValue', 'HiddenValue'}

# Differences that are known and wanted, with the reason. Keys are "type.option".
ACCEPTED = {
    'config.init': 'marker of a fresh installation that uci-defaults/init.sh removes at the first boot',
    'subscription.avaliable': 'misspelled name of available, which a subscription update removes when a restored backup still has it',
}


def relative(path):
    return path.relative_to(ROOT).as_posix()


class Found:
    """Where sections and options are defined or used: {(type, option): [places]}."""

    def __init__(self):
        self.options = {}
        self.types = {}
        self.values = {}

    def option(self, section_type, name, place):
        self.types.setdefault(section_type, []).append(place)
        self.options.setdefault((section_type, name), []).append(place)

    def section(self, section_type, place):
        self.types.setdefault(section_type, []).append(place)


def read_schema():
    """Returns {type: {'readonly': bool, 'options': {name: {'type', 'values', 'readonly', 'line'}}}}."""
    types = {}
    current = None
    in_types = False
    in_options = False
    for number, line in enumerate(SCHEMA.read_text(encoding='utf-8').split('\n'), 1):
        if line.startswith('export const TYPES = {'):
            in_types = True
            continue
        if not in_types:
            continue
        if line == '};':
            break
        match = re.match(r'^\t(\w+): \{$', line)
        if match:
            current = types.setdefault(match.group(1), {'readonly': False, 'options': {}, 'line': number})
            in_options = False
            continue
        if current is None:
            continue
        if line == '\t\toptions: {':
            in_options = True
            continue
        if re.match(r'^\t\t\},?$', line):
            in_options = False
            continue
        if not in_options:
            if line.strip() == 'readonly: true,':
                current['readonly'] = True
            continue
        match = re.match(r'^\t\t\t(\w+): \{ (.*) \},?$', line)
        if not match:
            sys.exit(f'{relative(SCHEMA)}:{number}: cannot read this option; keep one option per line')
        attributes = match.group(2)
        kind = re.search(r"\btype: '(\w+)'", attributes)
        values = re.search(r'\bvalues: \[ (.*?) \]', attributes)
        current['options'][match.group(1)] = {
            'type': kind.group(1) if kind else None,
            'values': re.findall(r"'([^']*)'", values.group(1)) if values else None,
            'readonly': re.search(r'\breadonly: true\b', attributes) is not None,
            'line': number,
        }
    if not types:
        sys.exit(f'{relative(SCHEMA)}: no section types found')
    return types


def read_default_config(found):
    path = FILES / 'nikki.conf'
    current = None
    for number, line in enumerate(path.read_text(encoding='utf-8').split('\n'), 1):
        match = re.match(r"^config\s+'?(\w+)'?", line)
        if match:
            current = match.group(1)
            found.section(current, f'{relative(path)}:{number}')
            continue
        match = re.match(r"^\s+(?:option|list)\s+'?(\w+)'?", line)
        if match and current:
            found.option(current, match.group(1), f'{relative(path)}:{number}')


def read_views(found):
    declare = re.compile(r"\b(\w+(?:\.subsection)?)\.(?:option|taboption)\((?:'[^']*',\s*)?(?:form|widgets)\.(\w+),\s*'([^']+)'(?:,\s*form\.\w+,\s*'(\w+)')?")
    for path in sorted(VIEWS.glob('*.js')):
        main = None
        sub = None
        last = None
        for number, line in enumerate(path.read_text(encoding='utf-8').split('\n'), 1):
            place = f'{relative(path)}:{number}'
            match = re.search(r"m\.section\(form\.NamedSection,\s*'\w+',\s*'(\w+)'", line) or re.search(r"m\.section\(form\.\w+Section,\s*'(\w+)'", line)
            if match:
                main, sub, last = match.group(1), None, None
                found.section(main, place)
                continue
            match = declare.search(line)
            if match:
                owner, widget, name, subtype = match.groups()
                last = None
                if widget == 'SectionValue':
                    sub = subtype
                    found.section(sub, place)
                    continue
                section_type = sub if owner.endswith('.subsection') else main
                if section_type is None or widget in VIRTUAL_WIDGETS or name.startswith('_'):
                    continue
                found.option(section_type, name, place)
                last = (section_type, name)
                found.values.setdefault(last, {'widget': widget, 'literal': [], 'dynamic': False, 'custom': False, 'place': place})
                continue
            if last is None:
                continue
            # the values of the option declared last: fixed ones, or computed ones
            if re.search(r'\b(?:o|so)\.value\(', line):
                match = re.search(r"\b(?:o|so)\.value\(\s*(?:'([^']*)'|\"([^\"]*)\")\s*[,)]", line)
                if match:
                    found.values[last]['literal'].append(match.group(1) if match.group(1) is not None else match.group(2))
                else:
                    found.values[last]['dynamic'] = True
            # the form element converts the value itself, so it does not tell how the option is stored
            if re.search(r'\b(?:o|so)\.(?:load|write|cfgvalue)\s*=', line):
                found.values[last]['custom'] = True


def read_ucode(found):
    for path in [FILES / 'ucode' / 'mixin.uc', FILES / 'ucode' / 'hijack.ut']:
        lines = path.read_text(encoding='utf-8').split('\n')
        loops = []
        for number, line in enumerate(lines, 1):
            place = f'{relative(path)}:{number}'
            for section, option in re.findall(r"uci\.get\('nikki',\s*'(\w+)',\s*'(\w+)'\)", line):
                found.option(section, option, place)
            match = re.search(r"uci\.foreach\('nikki',\s*'(\w+)',\s*\((\w+)\)\s*=>", line)
            if match:
                indent = len(line) - len(line.lstrip('\t'))
                loops.append((match.group(1), match.group(2), indent))
                found.section(match.group(1), place)
                continue
            if loops and re.match(r'^\t{%d}\}\)' % loops[-1][2], line):
                loops.pop()
                continue
            for section_type, variable, _ in loops:
                for option in re.findall(r"\b%s\.(\w+)" % re.escape(variable), line) + re.findall(r"\b%s\['(\w+)'\]" % re.escape(variable), line):
                    found.option(section_type, option, place)


def read_shell(found):
    paths = [FILES / 'nikki.init', FILES / 'nikki.hotplug.net', FILES / 'scripts' / 'firewall_include.sh', FILES / 'scripts' / 'debug.sh']
    # variables that hold the name of a section of a certain type
    holders = {'$section': 'subscription', '$subscription_section': 'subscription', '$header_section': 'subscription_header'}
    for path in paths:
        for number, line in enumerate(path.read_text(encoding='utf-8').split('\n'), 1):
            place = f'{relative(path)}:{number}'
            for section, option in re.findall(r'config_get(?:_bool)?\s+\w+\s+"([^"]+)"\s+"(\w+)"', line):
                section_type = holders.get(section, section)
                if re.fullmatch(r'\w+', section_type):
                    found.option(section_type, option, place)
            for section, option in re.findall(r'uci_(?:get|set|remove)\s+"?nikki"?\s+"?([$\w]+)"?\s+"?(\w+)"?', line):
                section_type = holders.get(section, section)
                if re.fullmatch(r'\w+', section_type):
                    found.option(section_type, option, place)
            for section, option in re.findall(r'uci (?:-q )?get nikki\.(\w+)\.(\w+)', line):
                found.option(section, option, place)
            # the helper of nikki.init that writes the info of a subscription
            for section, option in re.findall(r'subscription_set\s+"([$\w]+)"\s+"(\w+)"', line):
                section_type = holders.get(section, section)
                if re.fullmatch(r'\w+', section_type):
                    found.option(section_type, option, place)


def main():
    schema = read_schema()
    found = Found()
    read_default_config(found)
    read_views(found)
    read_ucode(found)
    read_shell(found)

    problems = []
    accepted = []

    def report(key, text):
        if key in ACCEPTED:
            accepted.append(f'{text} (accepted: {ACCEPTED[key]})')
        else:
            problems.append(text)

    for section_type in sorted(found.types):
        if section_type not in schema and section_type not in VIEW_ONLY_TYPES:
            report(section_type, f'section type "{section_type}" is missing in the schema (used at {found.types[section_type][0]})')
    for section_type in sorted(schema):
        if section_type not in found.types:
            report(section_type, f'{relative(SCHEMA)}:{schema[section_type]["line"]}: section type "{section_type}" is not used anywhere')

    for (section_type, option), places in sorted(found.options.items()):
        if section_type in schema and option not in schema[section_type]['options']:
            report(f'{section_type}.{option}', f'{section_type}.{option} is missing in the schema (used at {", ".join(places[:3])})')
    for section_type in sorted(schema):
        for option, definition in schema[section_type]['options'].items():
            if (section_type, option) not in found.options:
                report(f'{section_type}.{option}', f'{relative(SCHEMA)}:{definition["line"]}: {section_type}.{option} is not used anywhere')

    for (section_type, option), values in sorted(found.values.items()):
        definition = schema.get(section_type, {}).get('options', {}).get(option)
        if definition is None or values['custom']:
            continue
        offered = [value for value in values['literal'] if value != '']
        fixed = values['widget'] == 'ListValue' and offered and not values['dynamic']
        # what the form element stores tells the kind of the option
        expected = None
        if values['widget'] == 'Flag' or (fixed and set(offered) <= {'0', '1'}):
            expected = 'bool'
        elif values['widget'] == 'DynamicList':
            expected = 'list'
        elif fixed:
            expected = 'enum'
        if expected and definition['type'] != expected:
            report(f'{section_type}.{option}', f'{section_type}.{option} is "{expected}" in LuCI ({values["place"]}) but "{definition["type"]}" in the schema')
            continue
        if not expected and definition['type'] in ('bool', 'list') and values['widget'] in ('Value', 'ListValue', 'TextValue'):
            report(f'{section_type}.{option}', f'{section_type}.{option} is "{definition["type"]}" in the schema but LuCI ({values["place"]}) stores a single value')
            continue
        if definition['type'] != 'enum' or not fixed:
            continue
        if sorted(offered) != sorted(definition['values'] or []):
            only_view = sorted(set(offered) - set(definition['values'] or []))
            only_schema = sorted(set(definition['values'] or []) - set(offered))
            detail = '; '.join(filter(None, [
                f'only in LuCI: {", ".join(only_view)}' if only_view else '',
                f'only in the schema: {", ".join(only_schema)}' if only_schema else '',
            ]))
            report(f'{section_type}.{option}', f'{section_type}.{option} has other values in LuCI ({values["place"]}) than in the schema ({detail})')

    options = sum(len(definition['options']) for definition in schema.values())
    print(f'schema: {len(schema)} section types, {options} options; repository: {len(found.types)} section types, {len(found.options)} options')
    for text in accepted:
        print(f'note: {text}')
    for key in ACCEPTED:
        if not any(f'(accepted: {ACCEPTED[key]})' in text for text in accepted):
            print(f'note: the accepted difference "{key}" does not exist anymore, remove it from ACCEPTED in {relative(Path(__file__).resolve())}')
    if problems:
        print(f'\n{len(problems)} difference(s) between {relative(SCHEMA)} and the rest of the repository:')
        for text in problems:
            print(f'- {text}')
        print('\nUpdate the schema (or the list of accepted differences in this script) so that AI assistants see the real configuration.')
        return 1
    print('The MCP schema matches the repository.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
