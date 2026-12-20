"""Shared translation contracts; development tooling, never bundled in the app."""
import hashlib
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = Path('Sources/LentaCore/Resources/LentaLocalizations.json')
LANGUAGES = ['en', 'ru', 'de', 'fr', 'es', 'it', 'pt-BR', 'ja', 'ko', 'zh-Hans', 'pl', 'nl', 'zh-Hant', 'tr', 'id', 'vi', 'hi', 'cs', 'sv', 'da', 'nb', 'kk']
PLACEHOLDERS = re.compile(r'\{\d+\}')
PRINTF = re.compile(r'%(?:\d+\$)?[-+# 0]*\d*(?:\.\d+)?[hlLzjt]*[diuoxXfFeEgGaAcsp@%]')


def translation_errors(key, value):
    if not isinstance(value, str) or not value.strip():
        return ['Empty or non-text translation']
    errors = []
    if sorted(PLACEHOLDERS.findall(key)) != sorted(PLACEHOLDERS.findall(value)):
        errors.append('Placeholder mismatch')
    if PRINTF.findall(key) and sorted(PRINTF.findall(key)) != sorted(PRINTF.findall(value)):
        errors.append('Printf mismatch')
    return errors


def source_fingerprint(catalog):
    source = {key: values['en'] for key, values in catalog.items()}
    return hashlib.sha256(json.dumps(source, ensure_ascii=False, sort_keys=True,
                                     separators=(',', ':')).encode()).hexdigest()


def read_json(path):
    with Path(path).open('rb') as stream:
        data = stream.read(8_000_001)
    if len(data) > 8_000_000:
        raise ValueError('Translation file exceeds 8 MB')
    return json.loads(data)


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(value, ensure_ascii=False, indent=2) + '\n'
    if path.name == CATALOG.name and len(data.encode()) > 4_000_000:
        raise ValueError('Runtime catalog exceeds the app resource limit')
    temporary = path.with_name(path.name + '.tmp')
    temporary.write_text(data, encoding='utf-8')
    temporary.replace(path)
