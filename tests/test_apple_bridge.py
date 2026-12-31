import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
BRIDGE_DIR = REPO_ROOT / "Sources" / "AnimeDlp" / "Resources"
if str(BRIDGE_DIR) not in sys.path:
    sys.path.insert(0, str(BRIDGE_DIR))

import apple_bridge as macos_bridge  # noqa: E402


class AppleBridgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmp.name)

        from anime_dlp import config
        from anime_dlp.core import favorites, settings, token_manager, translations, watch_history

        self.patches = [
            mock.patch.object(config, "DATA_DIR", self.tmp_path / "data"),
            mock.patch.object(config, "CACHE_DIR", self.tmp_path / "cache"),
            mock.patch.object(config, "DOWNLOAD_DIR", self.tmp_path / "downloads"),
            mock.patch.object(settings, "DATA_DIR", self.tmp_path / "data"),
            mock.patch.object(settings, "DOWNLOAD_DIR", self.tmp_path / "downloads"),
            mock.patch.object(favorites, "DATA_DIR", self.tmp_path / "data"),
            mock.patch.object(token_manager, "DATA_DIR", self.tmp_path / "data"),
            mock.patch.object(translations, "DATA_DIR", self.tmp_path / "data"),
            mock.patch.object(watch_history, "CACHE_DIR", self.tmp_path / "cache"),
        ]
        for p in self.patches:
            p.start()

        settings._settings_data = None
        favorites._items = None
        translations._data = None
        watch_history._data = None

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()
        self.tmp.cleanup()

    def test_init_runtime_and_genre_posters(self):
        meta = json.loads(macos_bridge.init_runtime(False))
        self.assertEqual(meta["app_name"], "Anime Downloader")
        self.assertEqual(len(meta["genres"]), 19)
        self.assertTrue(any("PythonKit" in lib["name"] for lib in meta["libraries"]))

        posters = json.loads(macos_bridge.get_genre_posters())
        self.assertEqual(len(posters), 19)
        self.assertTrue(all(len(p["poster_b64"]) > 100 for p in posters))

    def test_favorites_watch_history_and_backup_roundtrip(self):
        sample_item = {
            "title": "Тестовое Аниме",
            "shikimori_id": "99999",
            "year": 2025,
            "type": "anime-serial",
            "material_data": {"episodes_total": 12},
        }
        raw_json = json.dumps(sample_item, ensure_ascii=False)

        self.assertTrue(macos_bridge.toggle_favorite(raw_json))
        grouped = json.loads(macos_bridge.get_favorites_grouped())
        self.assertEqual(grouped["total_count"], 1)
        self.assertEqual(grouped["groups"][0]["status"], "Не начато")

        macos_bridge.save_watch_position("99999", 1, 120.0, 1400.0, 12)
        grouped2 = json.loads(macos_bridge.get_favorites_grouped())
        self.assertEqual(grouped2["groups"][0]["status"], "Начато")

        ws = json.loads(macos_bridge.get_watch_state("99999"))
        self.assertEqual(ws["formatted_positions"]["1"], "2:00")

        macos_bridge.set_setting_value("palette", '"catppuccin"')
        macos_bridge.set_setting_value("theme", '"dark"')

        backup_file = self.tmp_path / "backup.json"
        macos_bridge.export_backup(str(backup_file))
        self.assertTrue(backup_file.exists())

        # Reset and re-import
        macos_bridge.set_setting_value("palette", '"system"')
        res = json.loads(macos_bridge.import_backup(str(backup_file)))
        self.assertTrue(res["ok"])
        self.assertEqual(res["settings"]["palette"], "catppuccin")
        self.assertEqual(res["settings"]["theme"], "dark")

    def test_movie_watched_moves_from_in_progress_to_watched(self):
        movie_item = {
            "title": "Полнометражный фильм",
            "shikimori_id": "88888",
            "year": 2024,
            "type": "anime",
            "episodes_count": 1,
            "material_data": {"anime_kind": "movie", "episodes_total": 1},
        }
        raw_json = json.dumps(movie_item, ensure_ascii=False)
        self.assertTrue(macos_bridge.toggle_favorite(raw_json))

        # Partially watched movie -> "Начато"
        macos_bridge.save_watch_position("88888", 0, 120.0, 5400.0, 0)
        grouped_in_progress = json.loads(macos_bridge.get_favorites_grouped())
        self.assertEqual(grouped_in_progress["groups"][0]["status"], "Начато")
        self.assertFalse(grouped_in_progress["groups"][0]["items"][0]["is_fully_watched"])

        # Finished movie (episode 0, series_count 0) -> "Просмотрено" + green badge
        macos_bridge.mark_episode_watched("88888", 0, 0)
        grouped_watched = json.loads(macos_bridge.get_favorites_grouped())
        self.assertEqual(len(grouped_watched["groups"]), 1)
        self.assertEqual(grouped_watched["groups"][0]["status"], "Просмотрено")
        self.assertEqual(grouped_watched["groups"][0]["items"][0]["watch_status"], "Просмотрено")
        self.assertTrue(grouped_watched["groups"][0]["items"][0]["is_fully_watched"])

    def test_favorite_ids_and_serialized_shikimori_url(self):
        item_with_id = {
            "title": "Тестовый Тайтл",
            "shikimori_id": "54321",
            "year": 2025,
            "type": "anime-serial",
            "material_data": {"episodes_total": 12},
        }
        serialized = macos_bridge._serialize_item(item_with_id, 0)
        self.assertEqual(serialized["shikimori_url"], "https://shikimori.one/animes/z54321")

        self.assertEqual(json.loads(macos_bridge.get_favorite_ids()), [])
        self.assertTrue(macos_bridge.toggle_favorite(json.dumps(item_with_id, ensure_ascii=False)))
        self.assertEqual(json.loads(macos_bridge.get_favorite_ids()), ["54321"])


if __name__ == "__main__":
    unittest.main()
