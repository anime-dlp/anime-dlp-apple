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

    def test_load_anime_details_exports_score_without_rating_row_and_reviews_bridge(self):
        from unittest.mock import patch

        item = {
            "title": "Фрирен",
            "shikimori_id": "52991",
            "year": 2023,
            "type": "anime-serial",
            "material_data": {
                "anime_description": "Описание тайтла",
                "anime_kind": "tv",
                "anime_status": "released",
                "shikimori_rating": 9.24,
                "shikimori_votes": 72693,
                "anime_studios": ["Madhouse"],
            },
        }
        with patch("anime_dlp.core.prefetch.get_or_fetch", return_value={"translations": [], "series_count": 28}), \
             patch("anime_dlp.core.anime_service.get_shikimori_rating", return_value={"score": 8.85, "votes": 72929}):
            details = json.loads(macos_bridge.load_anime_details(json.dumps(item, ensure_ascii=False)))

        labels = [row["label"] for row in details["detail_rows"]]
        self.assertIn("Тип", labels)
        self.assertIn("Студия", labels)
        self.assertNotIn("Рейтинг", labels)
        self.assertAlmostEqual(details["score"], 8.85)
        self.assertEqual(details["votes"], 72929)

        mock_reviews = {
            "counts": {"all": 10, "positive": 7, "neutral": 2, "negative": 1},
            "opinion": "all",
            "page": 1,
            "has_next": False,
            "reviews": [
                {
                    "id": "1",
                    "author": "Tester",
                    "avatar_url": None,
                    "opinion": "positive",
                    "opinion_label": "Положительный",
                    "author_score": 10,
                    "author_status": "Просмотрено",
                    "author_status_key": "completed",
                    "votes_for": 5,
                    "votes_against": 1,
                    "comments_count": 0,
                    "created_at": "10 декабря 2026",
                    "created_at_iso": "2026-12-10T00:00:00+03:00",
                    "body": "Отлично",
                }
            ],
        }
        with patch("anime_dlp.core.shikimori_reviews.get_shikimori_reviews", return_value=mock_reviews) as mock_get:
            res = json.loads(macos_bridge.load_shikimori_reviews("52991", None, "all", 1))
        mock_get.assert_called_once_with("52991", None, opinion="all", page=1)
        self.assertEqual(res["counts"]["all"], 10)
        self.assertEqual(res["reviews"][0]["author"], "Tester")

    def test_shorts_and_comments_bridge(self):
        from unittest.mock import MagicMock, patch

        fake_session = MagicMock()
        fake_session.next_batch.return_value = [{"clip_id": "c1", "shikimori_id": "16498"}]
        fake_session.record_feedback.return_value = {"ok": True, "reaction": "like"}

        with patch("anime_dlp.core.shorts.ShortsFeedSession", return_value=fake_session) as mock_cls:
            init = json.loads(macos_bridge.create_shorts_session(720))
            mock_cls.assert_called_with(preferred_quality=720, anime_item=None, translation=None)
            fake_session.warm_up.assert_called_once()
            sid = init["session_id"]
            batch = json.loads(macos_bridge.next_shorts_batch(sid, 1, 360))
            fake_session.next_batch.assert_called_once_with(count=1, preferred_quality=360)
            self.assertEqual(batch[0]["clip_id"], "c1")
            fb = json.loads(macos_bridge.record_shorts_feedback(sid, "c1", "like", 40.0, 90.0))
            self.assertTrue(fb["ok"])
            self.assertEqual(fb["reaction"], "like")
            macos_bridge.close_shorts_session(sid)
            fake_session.close.assert_called_once()

            raw_item = {"shikimori_id": "5114", "title": "FMAB"}
            tr = {"id": "610", "name": "AniLibria", "type": "Озвучка"}
            scoped_init = json.loads(
                macos_bridge.create_shorts_session(
                    720,
                    json.dumps(raw_item, ensure_ascii=False),
                    json.dumps(tr, ensure_ascii=False),
                )
            )
            mock_cls.assert_called_with(preferred_quality=720, anime_item=raw_item, translation=tr)
            macos_bridge.close_shorts_session(scoped_init["session_id"])

        fake_comments = {
            "topic_id": 88387,
            "total_count": 5,
            "page": 1,
            "has_next": False,
            "comments": [{"id": "1", "author": "Tester", "body": "Hi"}],
        }
        with patch("anime_dlp.core.shikimori_comments.get_shikimori_topic_info", return_value={"topic_id": 88387, "comments_count": 5}), \
             patch("anime_dlp.core.shikimori_comments.get_shikimori_comments", return_value=fake_comments):
            meta = json.loads(macos_bridge.load_shikimori_topic_meta("16498", None))
            self.assertEqual(meta["comments_count"], 5)
            comms = json.loads(macos_bridge.load_shikimori_comments("16498", None, 1, 20, False))
            self.assertEqual(comms["comments"][0]["author"], "Tester")

    def test_clear_all_caches_closes_shorts_sessions_and_prefetch_bridge(self):
        from unittest.mock import MagicMock, patch

        fake_session = MagicMock()
        with patch("anime_dlp.core.shorts.ShortsFeedSession", return_value=fake_session):
            init = json.loads(macos_bridge.create_shorts_session(720))
            sid = init["session_id"]
            self.assertIn(sid, macos_bridge._shorts_sessions)

            with patch("anime_dlp.core.refresh.clear_all_caches") as mock_refresh:
                macos_bridge.clear_all_caches()
                mock_refresh.assert_called_once()

            fake_session.close.assert_called_once()
            self.assertEqual(macos_bridge._shorts_sessions, {})

        with patch("anime_dlp.core.shorts.start_background_prefetch", return_value=True) as mock_start, \
             patch("anime_dlp.core.shorts.cancel_background_prefetch") as mock_cancel, \
             patch("anime_dlp.core.shorts.prefetched_clips_count", return_value=2), \
             patch("anime_dlp.core.prefetch.is_idle", return_value=True):
            self.assertTrue(macos_bridge.start_shorts_prefetch(4, 720))
            mock_start.assert_called_once_with(target_count=4, preferred_quality=720)
            status = json.loads(macos_bridge.get_shorts_prefetch_status())
            self.assertEqual(status, {"ready_count": 2, "info_prefetch_idle": True})
            macos_bridge.cancel_shorts_prefetch(True)
            mock_cancel.assert_called_once_with(clear_queue=True)

        macos_bridge.set_setting_value("clips_prefetch", "false")
        s = json.loads(macos_bridge.get_settings())
        self.assertFalse(s["clips_prefetch"])


if __name__ == "__main__":
    unittest.main()
