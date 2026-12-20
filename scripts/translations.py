#!/usr/bin/env python3
"""Export, validate and merge translator drafts without activating new locales."""
import argparse
import json
from pathlib import Path
from localization_common import (ROOT, CATALOG, LANGUAGES, PLACEHOLDERS,
                                 read_json, write_json, source_fingerprint,
                                 translation_errors)


class Workbench:
    def __init__(self, root=ROOT):
        self.root = Path(root)
        self.catalog = read_json(self.root / CATALOG)
        self.drafts = {}
        for path in sorted((self.root / 'Localization/Drafts').glob('*.json')):
            draft = read_json(path)
            locale = draft['locale']
            if locale != path.stem or locale in LANGUAGES:
                raise ValueError('Invalid draft-only locale: ' + str(locale))
            self.drafts[locale] = (path, draft)

    def locales(self):
        return [code for code in LANGUAGES if code not in ['en', 'ru']] + list(self.drafts)

    def current(self, locale):
        if locale not in self.locales():
            raise ValueError('Unsupported translation locale: ' + str(locale))
        if locale in self.drafts:
            return self.drafts[locale][1]['translations']
        return {key: values[locale] for key, values in self.catalog.items() if locale in values}

    def export(self, locale):
        current = self.current(locale)
        return {'format': 1, 'locale': locale, 'source_fingerprint': source_fingerprint(self.catalog),
                'messages': [{'key': key, 'source': values['en'],
                              'original': current.get(key, ''), 'translation': current.get(key, ''),
                              'placeholders': PLACEHOLDERS.findall(key)}
                             for key, values in self.catalog.items()]}

    def validate(self, document):
        if document.get('format') != 1:
            raise ValueError('Unsupported translation format')
        locale = document.get('locale')
        current = self.current(locale)
        if document.get('source_fingerprint') != source_fingerprint(self.catalog):
            raise ValueError('Source changed: export a fresh draft before merging')
        messages = document.get('messages')
        if not isinstance(messages, list) or not messages or len(messages) > len(self.catalog):
            raise ValueError('Invalid message list')
        changes, seen = {}, set()
        for message in messages:
            key = message['key']
            if key not in self.catalog or key in seen:
                raise ValueError('Unknown or duplicate message: ' + str(key))
            seen.add(key)
            if message.get('source') != self.catalog[key]['en']:
                raise ValueError('English source was edited: ' + key)
            value = message.get('translation')
            if value == '':
                continue  # An unfinished field never replaces a real translation.
            errors = translation_errors(key, value)
            if errors:
                raise ValueError('; '.join(errors) + ': ' + key)
            if len(value.encode()) > 32_000:
                raise ValueError('Translation is too long: ' + key)
            if current.get(key, '') != message.get('original') and value != current.get(key):
                raise ValueError('Translation changed since export: ' + key)
            if value != current.get(key):
                changes[key] = value
        return locale, changes

    def merge(self, document):
        locale, changes = self.validate(document)  # Validate everything before writing.
        if locale in self.drafts:
            path, draft = self.drafts[locale]
            draft['translations'].update(changes)
            write_json(path, draft)
        else:
            for key, value in changes.items():
                self.catalog[key][locale] = value
            write_json(self.root / CATALOG, self.catalog)
        return {'locale': locale, 'changed': len(changes),
                'target': 'draft-only' if locale in self.drafts else 'runtime-catalog'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    export = commands.add_parser('export')
    choice = export.add_mutually_exclusive_group(required=True)
    choice.add_argument('--locale')
    choice.add_argument('--all', action='store_true')
    export.add_argument('--output-dir', type=Path, default=ROOT / 'dist/translations')
    for name in ['validate', 'import']:
        commands.add_parser(name).add_argument('file', type=Path)
    args = parser.parse_args()
    workbench = Workbench()
    try:
        if args.command == 'export':
            locales = workbench.locales() if args.all else [args.locale]
            for locale in locales:
                document = workbench.export(locale)
                write_json(args.output_dir / (locale + '.json'), document)
            print(json.dumps({'exported': locales, 'messages': len(workbench.catalog)}, ensure_ascii=False))
        else:
            document = read_json(args.file)
            if args.command == 'validate':
                locale, changes = workbench.validate(document)
                result = {'locale': locale, 'valid': True, 'changed': len(changes)}
            else:
                result = workbench.merge(document)
            print(json.dumps(result, ensure_ascii=False))
    except (ValueError, KeyError, TypeError, OSError) as error:
        parser.exit(1, str(error) + '\n')


if __name__ == '__main__':
    main()
