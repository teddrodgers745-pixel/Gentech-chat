#!/usr/bin/env python3
# Copyright (c) 2026 Minkail. All rights reserved.
"""Fixture tests for the fail-closed applicationId pin.

Run locally or in CI with:
    python3 tools/test_android_patch.py -v

The pinned id is the applicationId of every installed build.
Changing it breaks in-place updates and orphans user data, so
patch_application_id must set and verify exactly that id in the
generated Gradle file, and must raise -- never skip silently --
when it cannot.
"""

import importlib.util
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "android_patch", Path(__file__).resolve().parent / "android_patch.py"
)
android_patch = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(android_patch)

EXPECTED = "app.gentech.gentech_chat"


class PatchApplicationIdTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.app_dir = self.root / "android" / "app"
        self.app_dir.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def write_gradle(self, text, name="build.gradle.kts"):
        path = self.app_dir / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_pinned_id_constant(self):
        self.assertEqual(android_patch.APPLICATION_ID, EXPECTED)

    def test_kotlin_assignment_is_rewritten(self):
        # The syntax `flutter create` generates today; the old
        # regex did not match it and silently skipped the step.
        path = self.write_gradle(
            "android {\n"
            "    defaultConfig {\n"
            '        applicationId = "com.example.wrong"\n'
            "    }\n"
            "}\n"
        )
        android_patch.patch_application_id(self.root)
        text = path.read_text(encoding="utf-8")
        self.assertIn(f'applicationId = "{EXPECTED}"', text)
        self.assertNotIn("com.example.wrong", text)

    def test_kotlin_already_pinned_is_idempotent(self):
        original = f'defaultConfig {{\n    applicationId = "{EXPECTED}"\n}}\n'
        path = self.write_gradle(original)
        android_patch.patch_application_id(self.root)
        android_patch.patch_application_id(self.root)
        self.assertEqual(path.read_text(encoding="utf-8"), original)

    def test_groovy_assignments_keep_their_syntax(self):
        for source, expected in (
            ('applicationId "com.example.wrong"\n',
             f'applicationId "{EXPECTED}"\n'),
            ("applicationId 'com.example.wrong'\n",
             f"applicationId '{EXPECTED}'\n"),
            ('applicationId = "com.example.wrong"\n',
             f'applicationId = "{EXPECTED}"\n'),
        ):
            with self.subTest(source=source):
                path = self.write_gradle(source, name="build.gradle")
                android_patch.patch_application_id(self.root)
                self.assertEqual(path.read_text(encoding="utf-8"), expected)
                path.unlink()

    def test_set_and_call_forms_are_rewritten(self):
        for source, expected in (
            ('applicationId.set("com.example.wrong")\n',
             f'applicationId.set("{EXPECTED}")\n'),
            ('applicationId("com.example.wrong")\n',
             f'applicationId("{EXPECTED}")\n'),
        ):
            with self.subTest(source=source):
                path = self.write_gradle(source)
                android_patch.patch_application_id(self.root)
                self.assertEqual(path.read_text(encoding="utf-8"), expected)

    def test_flavour_override_is_pinned_too(self):
        path = self.write_gradle(
            f'applicationId = "{EXPECTED}"\n'
            'create("other") { applicationId = "com.example.wrong" }\n'
        )
        android_patch.patch_application_id(self.root)
        text = path.read_text(encoding="utf-8")
        self.assertEqual(text.count(f'"{EXPECTED}"'), 2)
        self.assertNotIn("com.example.wrong", text)

    def test_application_id_suffix_is_not_the_id(self):
        path = self.write_gradle(
            f'applicationId = "{EXPECTED}"\n'
            'applicationIdSuffix = ".debug"\n'
        )
        android_patch.patch_application_id(self.root)
        text = path.read_text(encoding="utf-8")
        self.assertIn('applicationIdSuffix = ".debug"', text)

    def test_missing_assignment_raises_and_writes_nothing(self):
        original = "android {\n    defaultConfig {\n    }\n}\n"
        path = self.write_gradle(original)
        with self.assertRaises(ValueError):
            android_patch.patch_application_id(self.root)
        self.assertEqual(path.read_text(encoding="utf-8"), original)

    def test_suffix_only_raises(self):
        self.write_gradle('applicationIdSuffix = ".debug"\n')
        with self.assertRaises(ValueError):
            android_patch.patch_application_id(self.root)

    def test_non_literal_assignment_raises(self):
        # A variable could override the pinned literal later;
        # refusing is the only fail-closed outcome.
        original = (
            f'applicationId = "{EXPECTED}"\n'
            "applicationId = someVariable\n"
        )
        path = self.write_gradle(original)
        with self.assertRaises(ValueError):
            android_patch.patch_application_id(self.root)
        self.assertEqual(path.read_text(encoding="utf-8"), original)

    def test_concatenation_raises(self):
        self.write_gradle('applicationId = "app.gentech" + ".gentech_chat"\n')
        with self.assertRaises(ValueError):
            android_patch.patch_application_id(self.root)

    def test_missing_gradle_file_raises(self):
        with self.assertRaises(FileNotFoundError):
            android_patch.patch_application_id(self.root)

    def test_both_gradle_files_raise(self):
        self.write_gradle(f'applicationId = "{EXPECTED}"\n')
        self.write_gradle(f'applicationId "{EXPECTED}"\n', name="build.gradle")
        with self.assertRaises(ValueError):
            android_patch.patch_application_id(self.root)

    def test_main_does_not_swallow_application_id_failure(self):
        # main() must propagate the failure (fail the CI build),
        # not route it through the cosmetic-step handler.
        saved_root = android_patch.ROOT
        saved = {}
        try:
            android_patch.ROOT = self.root  # no Gradle file at all
            for name in (
                "patch_signing",
                "patch_proguard",
                "patch_abi_filters",
                "patch_abi_packaging",
                "patch_manifest",
                "patch_styles",
            ):
                saved[name] = getattr(android_patch, name)
                setattr(android_patch, name, lambda: None)
            with self.assertRaises(FileNotFoundError):
                android_patch.main()
        finally:
            android_patch.ROOT = saved_root
            for name, fn in saved.items():
                setattr(android_patch, name, fn)


class PatchBackupRulesTest(unittest.TestCase):
    """L50: chats/settings restore from backup, secrets do not."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.main_dir = (
            self.root / "android" / "app" / "src" / "main"
        )
        self.main_dir.mkdir(parents=True)
        (self.main_dir / "AndroidManifest.xml").write_text(
            '<manifest><application android:label="x">'
            "</application></manifest>",
            encoding="utf-8",
        )
        self.saved_root = android_patch.ROOT
        android_patch.ROOT = self.root

    def tearDown(self):
        android_patch.ROOT = self.saved_root
        self.tmp.cleanup()

    def test_secrets_excluded_chats_and_settings_included(self):
        android_patch.patch_backup_rules()
        res_xml = self.main_dir / "res" / "xml"
        backup = (res_xml / "backup_rules.xml").read_text(
            encoding="utf-8"
        )
        extraction = (
            res_xml / "data_extraction_rules.xml"
        ).read_text(encoding="utf-8")
        manifest = (self.main_dir / "AndroidManifest.xml").read_text(
            encoding="utf-8"
        )
        for rules in (backup, extraction):
            self.assertIn("gentech_secure_secrets.xml", rules)
            # Chats/settings must restore: the whole prefs file is
            # NOT excluded any more (Tedd, 2026-12-27).
            self.assertNotIn("FlutterSharedPreferences.xml", rules)
        # Cloud backup and device transfer both exclude secrets.
        self.assertEqual(
            extraction.count("gentech_secure_secrets.xml"), 2
        )
        self.assertIn('android:allowBackup="true"', manifest)
        self.assertIn(
            'android:fullBackupContent="@xml/backup_rules"', manifest
        )
        self.assertIn(
            'android:dataExtractionRules="@xml/data_extraction_rules"',
            manifest,
        )

    def test_backup_rules_idempotent(self):
        android_patch.patch_backup_rules()
        android_patch.patch_backup_rules()
        manifest = (self.main_dir / "AndroidManifest.xml").read_text(
            encoding="utf-8"
        )
        self.assertEqual(manifest.count("android:allowBackup"), 1)
        self.assertEqual(
            manifest.count("android:dataExtractionRules"), 1
        )


class PatchLauncherIconTest(unittest.TestCase):
    """L68: GenTech G icon/splash replaces the template icon."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.main_dir = (self.root / "android" / "app" / "src"
                         / "main")
        (self.main_dir / "res").mkdir(parents=True)
        (self.main_dir / "AndroidManifest.xml").write_text(
            '<manifest><application android:label="x" '
            'android:icon="@mipmap/ic_launcher">'
            "</application></manifest>",
            encoding="utf-8",
        )

    def tearDown(self):
        self.tmp.cleanup()

    def test_icon_and_splash_installed_idempotent(self):
        android_patch.patch_launcher_icon(self.root)
        android_patch.patch_launcher_icon(self.root)
        res = self.main_dir / "res"
        adaptive = (res / "mipmap-anydpi-v26"
                    / "ic_launcher.xml").read_text(encoding="utf-8")
        self.assertIn("gentech_logo_foreground", adaptive)
        self.assertIn("gentech_icon_bg", adaptive)
        for bucket in android_patch.MIPMAP_SIZES:
            png = (res / bucket / "ic_launcher.png").read_bytes()
            self.assertTrue(png.startswith(b"\x89PNG"), bucket)
            self.assertGreater(len(png), 500, bucket)
        launch = (res / "drawable"
                  / "launch_background.xml").read_text(
                      encoding="utf-8")
        self.assertIn("gentech_logo", launch)
        splash = (res / "drawable"
                  / "gentech_splash_icon.xml").read_text(
                      encoding="utf-8")
        self.assertIn("#D99A6C", splash)
        manifest = (self.main_dir
                    / "AndroidManifest.xml").read_text(
                        encoding="utf-8")
        self.assertEqual(manifest.count("android:roundIcon"), 1)
        self.assertIn(
            'android:icon="@mipmap/ic_launcher"', manifest)
        # Styles point splash at our mark, not the template.
        self.assertIn("gentech_splash_icon",
                      android_patch.STYLES_TEMPLATE)
        self.assertIn("launch_background",
                      android_patch.STYLES_TEMPLATE)
        self.assertNotIn("@mipmap/ic_launcher",
                         android_patch.STYLES_TEMPLATE)

    def test_missing_res_raises(self):
        empty = Path(self.tmp.name) / "empty"
        empty.mkdir()
        with self.assertRaises(FileNotFoundError):
            android_patch.patch_launcher_icon(empty)


if __name__ == "__main__":
    unittest.main()
