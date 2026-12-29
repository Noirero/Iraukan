"""Static checks for Android's file-level backup policy, not a transport test."""
import unittest
from pathlib import Path
from xml.etree import ElementTree as ET


MAIN = Path(__file__).resolve().parents[1] / "android/app/src/main"
ANDROID = "{http://schemas.android.com/apk/res/android}"


class AndroidBackupTest(unittest.TestCase):
    def test_backup_and_transfer_only_include_dedicated_safe_stores(self):
        app = ET.parse(MAIN / "AndroidManifest.xml").find("application")
        self.assertNotIn(ANDROID + "backupAgent", app.attrib)
        for attribute, resource in (("fullBackupContent", "backup_rules"),
                                    ("dataExtractionRules", "data_extraction_rules")):
            self.assertEqual(app.get(ANDROID + attribute), "@xml/" + resource)

        legacy = ET.parse(MAIN / "res/xml/backup_rules.xml").getroot()
        modern = ET.parse(MAIN / "res/xml/data_extraction_rules.xml").getroot()
        self.assertEqual(legacy.tag, "full-backup-content")
        self.assertEqual(modern.tag, "data-extraction-rules")
        self.assertCountEqual([section.tag for section in modern], ["cloud-backup", "device-transfer"])

        # Android includes whole files, including SQLite sidecars. Mixed files
        # must never qualify just because one of their records is portable.
        private = {
            ("database", "accounts.db"): "password=dummy; serverCookie=dummy",
            ("database", "accounts.db-wal"): "dummy credential",
            ("database", "accounts.db-journal"): "dummy credential",
            ("database", "history.db"): "playbackHeaders: Cookie=dummy",
            ("sharedpref", "FlutterSharedPreferences.xml"):
                "theme_mode=1 auth_token=dummy server_cookie=dummy hiraukan_app_lock_pin_hash=dummy",
            ("sharedpref", "WebViewChromiumPrefs.xml"): "dummy cookie",
            ("root", "app_webview/Default/Cookies"): "dummy cookie",
            ("root", "app_flutter/users.hive"): "dummy user",
            ("root", "app_flutter/cache.hive"): "dummy session",
            ("file", "datastore/preferences.preferences_pb"): "dummy token",
            ("device_sharedpref", "session.xml"): "dummy session",
            ("root", "no_backup/wireguard.bin"): "dummy VPN profile",
        }
        safe = {("database", "subtitle_library.db"): "subtitle index",
                ("root", "app_flutter/settings.hive"): "installed extension IDs"}
        for section in [legacy, *modern]:
            with self.subTest(mode=section.tag):
                # No include means Android defaults to backing up almost everything.
                rules = [(rule.get("domain"), rule.get("path")) for rule in section]
                self.assertTrue(all(rule.tag == "include" for rule in section))
                self.assertCountEqual(rules, safe.keys())
                selected = {key: value for key, value in (private | safe).items()
                            if any(key[0] == domain and Path(key[1]).is_relative_to(path)
                                   for domain, path in rules)}
                self.assertEqual(selected, safe)
