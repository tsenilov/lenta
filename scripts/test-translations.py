#!/usr/bin/env python3
"""Translation merge regressions: stale sources, conflicts and all-or-nothing writes."""
import copy
import json
from pathlib import Path
import tempfile
import unittest
from localization_common import CATALOG, read_json, write_json
from translations import Workbench


class TranslationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.catalog = {'Настройки': {'en': 'Settings'},
                        'Выбрано: {0}': {'en': 'Selected: {0}', 'fr': 'Sélection : {0}'}}
        write_json(self.root / CATALOG, self.catalog)
        self.draft = self.root / 'Localization/Drafts/test.json'
        write_json(self.draft, {'format': 1, 'locale': 'test', 'translations': {}})

    def tearDown(self):
        self.temporary.cleanup()

    def testBadPlaceholderRejectsWholeMergeWithoutSavingEarlierValidMessage(self):
        workbench = Workbench(self.root)
        document = workbench.export('fr')
        document['messages'][0]['translation'] = 'Paramètres'
        document['messages'][1]['translation'] = 'Sans nombre'
        before = (self.root / CATALOG).read_bytes()
        with self.assertRaisesRegex(ValueError, 'Placeholder'):
            workbench.merge(document)
        self.assertEqual((self.root / CATALOG).read_bytes(), before)

    def testChangedEnglishSourceRequiresFreshExport(self):
        document = Workbench(self.root).export('de')
        self.catalog['Настройки']['en'] = 'Preferences'
        write_json(self.root / CATALOG, self.catalog)
        before = (self.root / CATALOG).read_bytes()
        with self.assertRaisesRegex(ValueError, 'Source changed'):
            Workbench(self.root).merge(document)
        self.assertEqual((self.root / CATALOG).read_bytes(), before)

    def testNewerTranslationIsNotOverwritten(self):
        document = Workbench(self.root).export('fr')
        document['messages'][0]['translation'] = 'Paramètres'
        self.catalog['Настройки']['fr'] = 'Réglages'
        write_json(self.root / CATALOG, self.catalog)
        with self.assertRaisesRegex(ValueError, 'changed since export'):
            Workbench(self.root).merge(document)
        self.assertEqual(read_json(self.root / CATALOG)['Настройки']['fr'], 'Réglages')

    def testRuntimeMergeIsIdempotentAndBlankFieldsDoNotEraseTranslations(self):
        workbench = Workbench(self.root)
        document = workbench.export('fr')
        document['messages'][0]['translation'] = 'Paramètres'
        document['messages'][1]['translation'] = ''
        self.assertEqual(workbench.merge(document)['changed'], 1)
        self.assertEqual(workbench.merge(document)['changed'], 0)
        actual = read_json(self.root / CATALOG)
        self.assertEqual(actual['Выбрано: {0}']['fr'], 'Sélection : {0}')
        self.assertEqual(actual['Настройки']['en'], 'Settings')

    def testDraftImportDoesNotActivateLocaleOrChangeRuntimeCatalog(self):
        workbench = Workbench(self.root)
        document = workbench.export('test')
        document['messages'][0]['translation'] = 'Ustawienia'
        before = (self.root / CATALOG).read_bytes()
        self.assertEqual(workbench.merge(document)['target'], 'draft-only')
        self.assertEqual((self.root / CATALOG).read_bytes(), before)
        self.assertEqual(read_json(self.draft)['translations']['Настройки'], 'Ustawienia')
        self.assertNotIn('ar', workbench.locales())
        with self.assertRaisesRegex(ValueError, 'Unsupported'):
            workbench.export('ar')

    def testDuplicateMessagesAreRejected(self):
        workbench = Workbench(self.root)
        document = workbench.export('de')
        document['messages'] = [document['messages'][0], copy.deepcopy(document['messages'][0])]
        with self.assertRaisesRegex(ValueError, 'duplicate'):
            workbench.merge(document)


if __name__ == '__main__':
    unittest.main()
