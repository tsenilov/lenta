#!/usr/bin/env python3
"""Validate display catalog coverage and interpolation/printf contracts."""
import json
import re
from pathlib import Path
from localization_common import LANGUAGES, translation_errors

ROOT = Path(__file__).resolve().parents[1]
path = ROOT / 'Sources/LentaCore/Resources/LentaLocalizations.json'
catalog = json.loads(path.read_text())
errors = []
for key, values in catalog.items():
    for language in LANGUAGES:
        if language != 'ru' and not values.get(language): errors.append(f'Missing translation: {key}/{language}')
    if re.search('[А-Яа-яЁё]', values.get('en','')): errors.append(f'Russian in English: {key}')
    for language, value in values.items():
        if language not in LANGUAGES or not value: errors.append(f'Invalid language/value: {key}/{language}')
        errors.extend(f'{error}: {key}/{language}' for error in translation_errors(key, value))
draft_coverage = {}
for draft_path in sorted((ROOT/'Localization/Drafts').glob('*.json')):
    draft = json.loads(draft_path.read_text())
    locale = draft.get('locale')
    if locale != draft_path.stem or locale in LANGUAGES:
        errors.append(f'Invalid draft locale: {draft_path.name}')
    translated = draft.get('translations', {})
    for key,value in translated.items():
        if key not in catalog: errors.append(f'Unknown draft key: {locale}/{key}')
        errors.extend(f'{error}: {locale}/{key}' for error in translation_errors(key,value))
    draft_coverage[locale] = len(translated)
pattern = re.compile(r'L10n\.tr\(("(?:[^"\\]|\\.)*")')
for source in (ROOT/'Sources').rglob('*.swift'):
    for match in pattern.finditer(source.read_text()):
        key = json.loads(match[1])
        if key not in catalog: errors.append(f'Missing catalog entry: {source.name}: {key}')
coverage = {language: len(catalog) if language == 'ru' else sum(language in values for values in catalog.values()) for language in LANGUAGES}
print(json.dumps({'entries':len(catalog),'coverage':coverage,'draft_only':draft_coverage,'errors':errors},ensure_ascii=False,indent=2))
raise SystemExit(bool(errors))
