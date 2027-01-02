"""PythonKit adapter layer between Swift Apple GUI (macOS / iOS / iPadOS) and anime_dlp.core."""

from __future__ import annotations

import base64
import json
import os
import queue
import re
import sys
import threading
from pathlib import Path
from typing import Any

_init_lock = threading.Lock()
_initialized = False

_download_lock = threading.Lock()
_next_download_id = 1
_downloads: dict[int, "_DownloadSession"] = {}

_player_lock = threading.Lock()
_next_player_id = 1
_players: dict[int, Any] = {}

_shorts_lock = threading.Lock()
_next_shorts_id = 1
_shorts_sessions: dict[int, Any] = {}


def init_runtime(is_bundled: bool = False) -> str:
    """Initializes runtime flags and directories, returning app metadata JSON."""
    global _initialized
    with _init_lock:
        if is_bundled and not getattr(sys, "frozen", False):
            sys.frozen = True  # type: ignore[attr-defined]

        # Ensure Homebrew /usr/local binaries (e.g. ffmpeg for HLS fallback) are discoverable from .app
        current_path = os.environ.get("PATH", "")
        extra_paths = ["/opt/homebrew/bin", "/usr/local/bin"]
        path_parts = [p for p in current_path.split(":") if p]
        for ep in reversed(extra_paths):
            if ep not in path_parts:
                path_parts.insert(0, ep)
        os.environ["PATH"] = ":".join(path_parts)

        from anime_dlp import config

        e2e_sandbox = os.environ.get("ANIME_DLP_E2E_SANDBOX_DIR", "").strip()
        if e2e_sandbox:
            sb = Path(e2e_sandbox)
            config.DATA_DIR = sb / "data"
            config.CACHE_DIR = sb / "cache"
            config.DOWNLOAD_DIR = sb / "downloads"

        config.DATA_DIR.mkdir(parents=True, exist_ok=True)
        config.CACHE_DIR.mkdir(parents=True, exist_ok=True)
        config.DOWNLOAD_DIR.mkdir(parents=True, exist_ok=True)

        from anime_dlp import __version__ as core_version, about
        from anime_dlp.core import GENRES, formatting
        _initialized = True

        app_version = os.environ.get("ANIME_DLP_APPLE_VERSION", "").strip() or about.VERSION
        website = "https://github.com/anime-dlp/anime-dlp-apple"
        libraries = [
            {
                "name": f"anime-dlp core ({core_version})",
                "url": "https://github.com/anime-dlp/core",
                "purpose": "ядро поиска, каталога, скачивания и истории просмотра",
            }
        ]
        for name, url, purpose in about.LIBRARIES:
            libraries.append({"name": name, "url": url, "purpose": purpose})
        libraries.extend(
            [
                {
                    "name": "PythonKit",
                    "url": "https://github.com/pvieito/PythonKit",
                    "purpose": "взаимодействие Swift-интерфейса с Python-ядром anime-dlp",
                },
                {
                    "name": "SwiftUI + AVKit (Liquid Glass)",
                    "url": "https://developer.apple.com/xcode/swiftui/",
                    "purpose": "нативный графический интерфейс и медиаплеер для macOS, iOS и iPadOS",
                },
            ]
        )

        return json.dumps(
            {
                "app_name": about.APP_NAME,
                "app_id": about.APP_ID,
                "version": app_version,
                "app_title": f"Anime Downloader v{app_version}",
                "summary": "Нативный клиент anime-dlp для macOS, iOS и iPadOS",
                "developer": about.DEVELOPER,
                "website": website,
                "issue_url": f"{website}/issues",
                "license_name": about.LICENSE_NAME,
                "license_url": f"{website}/blob/main/LICENSE.txt",
                "libraries": libraries,
                "default_download_dir": str(config.DOWNLOAD_DIR),
                "headers": dict(config.HEADERS),
                "genres": list(GENRES),
            },
            ensure_ascii=False,
        )


def _resolve_watch_status(item: dict) -> str:
    """Определяет категорию просмотра, согласованную с is_fully_watched (включая фильмы)."""
    from anime_dlp.core import watch_history

    sid = item.get("shikimori_id")
    sid_str = str(sid) if sid is not None and str(sid).strip() else None
    if sid_str and watch_history.is_fully_watched(sid_str):
        return watch_history.STATUS_WATCHED
    return watch_history.get_watch_status(item)


def _resolve_shikimori_url(item: dict, sid_str: str | None) -> str | None:
    shiki_url = (item.get("material_data") or {}).get("shikimori_url")
    if isinstance(shiki_url, str) and shiki_url.strip():
        return shiki_url.strip()
    if sid_str:
        shiki_sid = sid_str.strip()
        shiki_sid = shiki_sid if shiki_sid.startswith("z") else f"z{shiki_sid}"
        return f"https://shikimori.one/animes/{shiki_sid}"
    return None


def _serialize_item(item: dict, idx: int = 0) -> dict:
    from anime_dlp.core import watch_history
    from anime_dlp.core.anime_info import extract_anime_info
    from anime_dlp.labels import TYPE_MAP

    sid = item.get("shikimori_id")
    sid_str = str(sid) if sid is not None and str(sid).strip() else None
    info = extract_anime_info(item)
    raw_type = item.get("type", "") or ""
    anime_type = TYPE_MAP.get(raw_type, raw_type)
    year = info.year or item.get("year")
    try:
        year_int = int(year) if year else None
    except (TypeError, ValueError):
        year_int = None

    title = str(item.get("title") or "Unknown")
    stable_id = sid_str or f"{title}-{year_int or 0}-{idx}"

    return {
        "id": stable_id,
        "shikimori_id": sid_str,
        "title": title,
        "title_orig": info.title_orig,
        "year": year_int,
        "type_label": anime_type,
        "poster_url": info.poster_url,
        "shikimori_url": _resolve_shikimori_url(item, sid_str),
        "is_fully_watched": watch_history.is_fully_watched(sid_str),
        "watch_status": _resolve_watch_status(item),
        "raw_item_json": json.dumps(item, ensure_ascii=False),
    }


def get_popular_page(cursor: str | None = None, limit: int = 12) -> str:
    from anime_dlp.core.anime_service import get_popular_anime
    from anime_dlp.core import prefetch

    effective_cursor = cursor if cursor else None
    items, next_cursor = get_popular_anime(effective_cursor, int(limit))
    serialized = []
    for i, item in enumerate(items):
        serialized.append(_serialize_item(item, i))
        prefetch.prefetch(item.get("shikimori_id"))
    return json.dumps(
        {"items": serialized, "next_cursor": next_cursor},
        ensure_ascii=False,
    )


def get_genre_page(genre: str, cursor: str | None = None, limit: int = 12) -> str:
    from anime_dlp.core.anime_service import get_genre_anime
    from anime_dlp.core import prefetch

    effective_cursor = cursor if cursor else None
    items, next_cursor = get_genre_anime(genre, effective_cursor, int(limit))
    serialized = []
    for i, item in enumerate(items):
        serialized.append(_serialize_item(item, i))
        prefetch.prefetch(item.get("shikimori_id"))
    return json.dumps(
        {"items": serialized, "next_cursor": next_cursor},
        ensure_ascii=False,
    )


def get_genre_posters() -> str:
    from anime_dlp.core import GENRES
    from anime_dlp.core.genre_posters import get_genre_poster

    result = []
    for genre in GENRES:
        try:
            data = get_genre_poster(genre)
            b64 = base64.b64encode(data).decode("ascii")
        except Exception:
            b64 = ""
        result.append({"genre": genre, "poster_b64": b64})
    return json.dumps(result, ensure_ascii=False)


def get_favorites_grouped() -> str:
    from anime_dlp.core import favorites, watch_history

    items = favorites.load()
    grouped: dict[str, list[dict]] = {
        watch_history.STATUS_WATCHED: [],
        watch_history.STATUS_IN_PROGRESS: [],
        watch_history.STATUS_NOT_STARTED: [],
    }
    for i, item in enumerate(items):
        status = _resolve_watch_status(item)
        grouped.setdefault(status, []).append(_serialize_item(item, i))

    groups = []
    for status in watch_history.WATCH_STATUS_ORDER:
        group_items = grouped.get(status, [])
        if group_items:
            groups.append({"status": status, "items": group_items})

    return json.dumps(
        {"total_count": len(items), "groups": groups},
        ensure_ascii=False,
    )


def search_anime_items(query: str) -> str:
    from anime_dlp.core.anime_service import search_anime
    from anime_dlp.core import prefetch

    items = search_anime(query)
    serialized = []
    for i, item in enumerate(items):
        serialized.append(_serialize_item(item, i))
        prefetch.prefetch(item.get("shikimori_id"))
    return json.dumps(serialized, ensure_ascii=False)


def clear_all_caches() -> None:
    with _shorts_lock:
        active_sessions = list(_shorts_sessions.values())
        _shorts_sessions.clear()
    for session in active_sessions:
        try:
            session.close()
        except Exception:
            pass

    from anime_dlp.core.refresh import clear_all_caches as _clear

    _clear()


def fetch_image_b64(url: str) -> str:
    if not url:
        return ""
    from anime_dlp.core.cache import fetch_image_cached

    try:
        data = fetch_image_cached(url, timeout=10)
        return base64.b64encode(data).decode("ascii")
    except Exception:
        return ""


def _build_watch_state_dict(shikimori_id: str | None) -> dict:
    from anime_dlp.core import watch_history
    from anime_dlp.core.formatting import format_time

    if not shikimori_id:
        return {
            "watched_episodes": [],
            "positions": {},
            "formatted_positions": {},
            "is_fully_watched": False,
        }
    watched = sorted(watch_history.watched_episodes(shikimori_id))
    positions: dict[str, float] = {}
    formatted: dict[str, str] = {}
    # Inspect known positions from watch_history
    with watch_history._lock:
        entry = (watch_history._load_locked().get(str(shikimori_id)) or {}).get("positions", {})
        raw_positions = dict(entry)
    for ep_str, sec in raw_positions.items():
        val = float(sec or 0.0)
        if val > 0:
            positions[str(ep_str)] = val
            formatted[str(ep_str)] = format_time(val)

    return {
        "watched_episodes": watched,
        "positions": positions,
        "formatted_positions": formatted,
        "is_fully_watched": watch_history.is_fully_watched(str(shikimori_id)),
    }


def get_watch_state(shikimori_id: str) -> str:
    return json.dumps(_build_watch_state_dict(shikimori_id), ensure_ascii=False)


def is_fully_watched(shikimori_id: str) -> bool:
    from anime_dlp.core import watch_history

    return bool(watch_history.is_fully_watched(shikimori_id))


def load_anime_details(raw_item_json: str) -> str:
    from anime_dlp.core import favorites, translations as translations_storage, watch_history
    from anime_dlp.core.anime_info import build_detail_rows, extract_anime_info
    from anime_dlp.core.anime_service import get_anime_by_shikimori_id, get_shikimori_rating
    from anime_dlp.core import prefetch

    item = json.loads(raw_item_json)
    sid = item.get("shikimori_id")
    sid_str = str(sid) if sid is not None and str(sid).strip() else ""

    if sid_str and not (item.get("material_data") or {}).get("description"):
        full_item = get_anime_by_shikimori_id(sid_str)
        if full_item:
            for k, v in full_item.items():
                if k not in item or not item[k]:
                    item[k] = v
            if "material_data" in full_item and isinstance(full_item["material_data"], dict):
                md = item.setdefault("material_data", {})
                for mk, mv in full_item["material_data"].items():
                    if mk not in md or not md[mk]:
                        md[mk] = mv

    info_res = prefetch.get_or_fetch(sid_str)
    translations_raw = info_res.get("translations") or []
    series_count = info_res.get("series_count")

    watch_history.set_series_count(sid_str, series_count)

    info = extract_anime_info(item)
    rows = [{"label": k, "value": v} for k, v in build_detail_rows(info, include_rating=False)]

    shiki_url = _resolve_shikimori_url(item, sid_str or None)
    shiki_rating = get_shikimori_rating(sid_str or None, shiki_url) if (sid_str or shiki_url) else {}
    score = shiki_rating.get("score") if isinstance(shiki_rating, dict) else None
    votes = shiki_rating.get("votes") if isinstance(shiki_rating, dict) else None
    if score is None:
        score = info.score
    if votes is None:
        votes = info.votes

    norm_translations = []
    for t in translations_raw:
        sr = t.get("series_range")
        if isinstance(sr, (list, tuple)) and len(sr) == 2:
            first_ep, last_ep = int(sr[0]), int(sr[1])
        else:
            first_ep = 1
            last_ep = int(series_count) if series_count else 1
        norm_translations.append(
            {
                "id": str(t["id"]),
                "name": str(t.get("name", "")),
                "type": str(t.get("type", "")),
                "first_episode": first_ep,
                "last_episode": last_ep,
                "raw_json": json.dumps(t, ensure_ascii=False),
            }
        )

    matched_idx = translations_storage.find_matching_translation_index(translations_raw, sid_str)
    if matched_idx is None:
        matched_idx = 0 if norm_translations else -1

    is_movie = series_count == 0 or series_count is None

    payload = {
        "shikimori_id": sid_str,
        "title": str(item.get("title") or "Anime"),
        "title_orig": info.title_orig,
        "description": info.description,
        "genres": info.genres,
        "detail_rows": rows,
        "score": score,
        "votes": votes,
        "poster_url": info.poster_url,
        "shikimori_url": shiki_url,
        "duration": info.duration,
        "is_favorite": favorites.is_favorite(sid_str),
        "is_movie": is_movie,
        "series_count": int(series_count) if series_count is not None else 0,
        "translations": norm_translations,
        "selected_translation_index": matched_idx,
        "watch_state": _build_watch_state_dict(sid_str),
        "raw_item_json": json.dumps(item, ensure_ascii=False),
    }
    return json.dumps(payload, ensure_ascii=False)


def load_related_anime(shikimori_id: str, shikimori_url: str | None = None) -> str:
    from anime_dlp.core.anime_service import get_shikimori_additional_info

    info = get_shikimori_additional_info(shikimori_id, shikimori_url or None)
    raw_related = info.get("related", []) if isinstance(info, dict) else []
    result = []
    for idx, rel in enumerate(raw_related):
        if not isinstance(rel, dict):
            continue
        url = str(rel.get("url") or "")
        if "/animes/" not in url:
            continue
        m = re.search(r"/animes/(?:z)?(\d+)", url)
        target_sid = m.group(1) if m else None
        name = str(rel.get("name") or "Anime")
        relation = str(rel.get("relation") or "").strip()
        kind = str(rel.get("type") or "").strip()
        badge = " • ".join(p for p in (relation, kind) if p)
        pic = rel.get("picture")
        pic_str = str(pic) if pic else None

        synth_item = {
            "title": name,
            "shikimori_id": target_sid,
            "material_data": {
                "title": name,
                "anime_title": name,
                "poster_url": pic_str,
                "anime_poster_url": pic_str,
                "anime_kind": kind or None,
            },
        }
        result.append(
            {
                "id": f"{target_sid or idx}-{idx}",
                "shikimori_id": target_sid,
                "title": name,
                "badge": badge,
                "picture_url": pic_str,
                "url": url,
                "raw_item_json": json.dumps(synth_item, ensure_ascii=False),
            }
        )
    return json.dumps(result, ensure_ascii=False)


def load_shikimori_reviews(
    shikimori_id: str,
    shikimori_url: str | None = None,
    opinion: str = "all",
    page: int = 1,
) -> str:
    from anime_dlp.core.shikimori_reviews import get_shikimori_reviews

    data = get_shikimori_reviews(
        shikimori_id,
        shikimori_url or None,
        opinion=opinion,
        page=int(page),
    )
    return json.dumps(data, ensure_ascii=False)


def get_favorite_ids() -> str:
    from anime_dlp.core import favorites

    ids = []
    for item in favorites.load():
        sid = item.get("shikimori_id")
        if sid is not None and str(sid).strip():
            ids.append(str(sid).strip())
    return json.dumps(ids, ensure_ascii=False)


def toggle_favorite(raw_item_json: str) -> bool:
    from anime_dlp.core import favorites

    item = json.loads(raw_item_json)
    return bool(favorites.toggle(item))


def save_selected_translation(shikimori_id: str, translation_raw_json: str) -> None:
    from anime_dlp.core import translations as translations_storage

    trans = json.loads(translation_raw_json)
    translations_storage.save_selected_translation(shikimori_id, trans)


# ---------------------------------------------------------------------------
# Settings & Backup
# ---------------------------------------------------------------------------


def get_settings() -> str:
    from anime_dlp.core import settings as app_settings

    return json.dumps(app_settings.load_settings(), ensure_ascii=False)


def set_setting_value(key: str, value_json: str) -> None:
    from anime_dlp.core import settings as app_settings

    app_settings.set_setting(key, json.loads(value_json))


def reset_download_dir() -> str:
    from anime_dlp.config import DOWNLOAD_DIR
    from anime_dlp.core import settings as app_settings

    default_str = str(DOWNLOAD_DIR)
    app_settings.set_setting("download_dir", default_str)
    return default_str


def export_backup(filepath: str) -> None:
    from anime_dlp.core import settings as app_settings

    app_settings.export_all_data_to_file(Path(filepath))


def import_backup(filepath: str) -> str:
    from anime_dlp.core import settings as app_settings

    ok = app_settings.import_all_data_from_file(Path(filepath))
    return json.dumps(
        {
            "ok": bool(ok),
            "settings": app_settings.load_settings(),
        },
        ensure_ascii=False,
    )


# ---------------------------------------------------------------------------
# Batch Downloader (queue-polled from Swift via PythonKit)
# ---------------------------------------------------------------------------


class _DownloadSession:
    def __init__(
        self,
        item: dict,
        translation_id: str,
        episodes: list[int],
        download_dir: Path,
    ):
        self.item = item
        self.translation_id = translation_id
        self.episodes = episodes
        self.download_dir = download_dir
        self.cancel_event = threading.Event()
        self.events_queue: queue.Queue[dict] = queue.Queue()
        self.finished = False
        self._speed_trackers: dict[str, Any] = {}
        self._last_speeds: dict[str, str] = {}

    def start(self) -> None:
        threading.Thread(target=self._worker, daemon=True, name="macos-dl-worker").start()

    def _worker(self) -> None:
        from anime_dlp.core.episodes import BatchResult, DownloadEvents, EpisodeJob, download_episodes
        from anime_dlp.core.formatting import SpeedTracker, humanize_bytes, summarize_result

        session = self

        class _QueueEvents(DownloadEvents):
            def on_start(self, job: EpisodeJob, quality: int) -> None:
                session._speed_trackers[job.filename] = SpeedTracker()
                session._last_speeds[job.filename] = ""
                session.events_queue.put(
                    {
                        "type": "start",
                        "filename": job.filename,
                        "filepath": str(job.filepath),
                        "index": job.index,
                        "total": job.total,
                        "quality": quality,
                    }
                )

            def on_progress(self, job: EpisodeJob, downloaded: int, total: int) -> None:
                tracker = session._speed_trackers.get(job.filename)
                if tracker is not None:
                    sp = tracker.update(downloaded)
                    if sp:
                        session._last_speeds[job.filename] = sp
                speed_str = session._last_speeds.get(job.filename, "")
                fraction = (downloaded / total) if total > 0 else 0.0
                status_text = f"{humanize_bytes(downloaded)} / {humanize_bytes(total)}"
                if speed_str:
                    status_text += f"  {speed_str}"
                session.events_queue.put(
                    {
                        "type": "progress",
                        "filename": job.filename,
                        "downloaded": downloaded,
                        "total": total,
                        "fraction": fraction,
                        "status_text": status_text,
                    }
                )

            def on_done(self, job: EpisodeJob) -> None:
                session.events_queue.put(
                    {
                        "type": "done",
                        "filename": job.filename,
                        "filepath": str(job.filepath),
                    }
                )

            def on_error(self, job: EpisodeJob, message: str) -> None:
                session.events_queue.put(
                    {
                        "type": "error",
                        "filename": job.filename,
                        "message": message,
                    }
                )

        try:
            result = download_episodes(
                self.item,
                self.translation_id,
                self.episodes,
                self.download_dir,
                _QueueEvents(),
                self.cancel_event,
            )
            top_error = None
        except Exception as exc:
            top_error = str(exc)
            result = BatchResult(done=[], failed=[], cancelled=False)

        title, description = summarize_result(result, self.download_dir)
        self.events_queue.put(
            {
                "type": "all_done",
                "title": title,
                "description": description,
                "cancelled": result.cancelled,
                "has_failures": bool(result.failed) or bool(top_error),
                "top_error": top_error,
                "done_paths": [str(j.filepath) for j in result.done],
            }
        )
        self.finished = True


def start_batch_download(
    raw_item_json: str,
    translation_id: str,
    episodes_json: str,
    download_dir: str,
) -> int:
    global _next_download_id
    item = json.loads(raw_item_json)
    episodes = [int(e) for e in json.loads(episodes_json)]
    dl_session = _DownloadSession(item, str(translation_id), episodes, Path(download_dir))
    with _download_lock:
        did = _next_download_id
        _next_download_id += 1
        _downloads[did] = dl_session
    dl_session.start()
    return did


def poll_download_events(session_id: int) -> str:
    with _download_lock:
        dl_session = _downloads.get(int(session_id))
    if dl_session is None:
        return "[]"

    events: list[dict] = []
    try:
        first = dl_session.events_queue.get(timeout=0.08)
        events.append(first)
    except queue.Empty:
        pass

    # Coalesce rapid progress updates for the same file within one tick
    while True:
        try:
            ev = dl_session.events_queue.get_nowait()
            if (
                ev.get("type") == "progress"
                and events
                and events[-1].get("type") == "progress"
                and events[-1].get("filename") == ev.get("filename")
            ):
                events[-1] = ev
            else:
                events.append(ev)
        except queue.Empty:
            break

    if any(e.get("type") == "all_done" for e in events):
        with _download_lock:
            _downloads.pop(int(session_id), None)

    return json.dumps(events, ensure_ascii=False)


def cancel_batch_download(session_id: int) -> None:
    with _download_lock:
        dl_session = _downloads.get(int(session_id))
    if dl_session is not None:
        dl_session.cancel_event.set()


# ---------------------------------------------------------------------------
# Online Playback (PlaybackSource + watch_history)
# ---------------------------------------------------------------------------


def create_playback_session(
    shikimori_id: str,
    translation_raw_json: str,
    series_count: int,
) -> str:
    from anime_dlp.core.playback import PlaybackSource, episode_range

    global _next_player_id
    translation = json.loads(translation_raw_json)
    sc = int(series_count) if series_count and int(series_count) > 0 else None
    eps = episode_range(sc, translation)
    src = PlaybackSource(str(shikimori_id), str(translation["id"]), eps)
    with _player_lock:
        pid = _next_player_id
        _next_player_id += 1
        _players[pid] = src
    return json.dumps({"player_id": pid, "episodes": eps}, ensure_ascii=False)


def resolve_episode(player_id: int, episode: int, preferred_quality: int) -> str:
    from anime_dlp.core import watch_history

    with _player_lock:
        source = _players.get(int(player_id))
    if source is None:
        raise RuntimeError("Сессия воспроизведения уже закрыта")

    ep = int(episode)
    src = source.resolve(ep)
    picked = src.pick_quality(int(preferred_quality))
    saved_pos = watch_history.get_position(source.shikimori_id, ep)
    next_ep = source.next_episode(ep)
    prev_ep = source.previous_episode(ep)
    source.prefetch(next_ep)

    return json.dumps(
        {
            "episode": ep,
            "qualities": list(src.qualities),
            "picked_quality": picked,
            "stream_url": src.stream_url(picked),
            "hls_url": src.hls_url(picked),
            "supports_mp4": bool(src.supports_mp4),
            "stream_urls": {str(q): src.stream_url(q) for q in src.qualities},
            "hls_urls": {str(q): src.hls_url(q) for q in src.qualities},
            "skip_segments": [[int(a), int(b)] for a, b in src.skip_segments],
            "saved_position": float(saved_pos or 0.0),
            "previous_episode": prev_ep,
            "next_episode": next_ep,
        },
        ensure_ascii=False,
    )


def invalidate_episode(player_id: int, episode: int) -> None:
    with _player_lock:
        source = _players.get(int(player_id))
    if source is not None:
        source.invalidate(int(episode))


def close_playback_session(player_id: int) -> None:
    with _player_lock:
        source = _players.pop(int(player_id), None)
    if source is not None:
        source.close()


def save_watch_position(
    shikimori_id: str,
    episode: int,
    position: float,
    duration: float,
    series_count: int,
) -> None:
    from anime_dlp.core import watch_history

    sc = int(series_count) if series_count and int(series_count) > 0 else 0
    watch_history.save_position(
        str(shikimori_id), int(episode), float(position), float(duration), sc
    )


def mark_episode_watched(
    shikimori_id: str,
    episode: int,
    series_count: int,
) -> None:
    from anime_dlp.core import watch_history

    sc = int(series_count) if series_count and int(series_count) > 0 else 0
    watch_history.mark_watched(str(shikimori_id), int(episode), sc, True)


# ---------------------------------------------------------------------------
# Shikimori Comments (Topic discussions)
# ---------------------------------------------------------------------------


def load_shikimori_topic_meta(
    shikimori_id: str,
    shikimori_url: str | None = None,
) -> str:
    from anime_dlp.core.shikimori_comments import get_shikimori_topic_info

    data = get_shikimori_topic_info(
        shikimori_id,
        shikimori_url or None,
        include_count=True,
    )
    return json.dumps(data, ensure_ascii=False)


def load_shikimori_comments(
    shikimori_id: str,
    shikimori_url: str | None = None,
    page: int = 1,
    limit: int = 20,
    force_refresh: bool = False,
) -> str:
    from anime_dlp.core.shikimori_comments import get_shikimori_comments

    data = get_shikimori_comments(
        shikimori_id,
        shikimori_url or None,
        page=int(page),
        limit=int(limit),
        force_refresh=bool(force_refresh),
    )
    return json.dumps(data, ensure_ascii=False)


# ---------------------------------------------------------------------------
# Clips / Shorts Feed
# ---------------------------------------------------------------------------


def create_shorts_session(
    preferred_quality: int = 720,
    raw_item_json: str | None = None,
    translation_raw_json: str | None = None,
) -> str:
    from anime_dlp.core.shorts import ShortsFeedSession

    global _next_shorts_id
    anime_item = json.loads(raw_item_json) if raw_item_json else None
    translation = json.loads(translation_raw_json) if translation_raw_json else None
    session = ShortsFeedSession(
        preferred_quality=int(preferred_quality),
        anime_item=anime_item,
        translation=translation,
    )
    session.warm_up()
    with _shorts_lock:
        sid = _next_shorts_id
        _next_shorts_id += 1
        _shorts_sessions[sid] = session
    return json.dumps({"session_id": sid}, ensure_ascii=False)


def next_shorts_batch(
    session_id: int,
    count: int = 1,
    preferred_quality: int | None = None,
) -> str:
    with _shorts_lock:
        session = _shorts_sessions.get(int(session_id))
    if session is None:
        return "[]"
    pref_q = int(preferred_quality) if preferred_quality is not None else None
    batch = session.next_batch(count=int(count), preferred_quality=pref_q)
    return json.dumps(batch, ensure_ascii=False)


def record_shorts_feedback(
    session_id: int,
    clip_id: str,
    event: str,
    watch_seconds: float = 0.0,
    clip_duration: float = 0.0,
) -> str:
    with _shorts_lock:
        session = _shorts_sessions.get(int(session_id))
    if session is None:
        return json.dumps({"ok": False, "reaction": None}, ensure_ascii=False)
    res = session.record_feedback(
        str(clip_id),
        str(event),
        watch_seconds=float(watch_seconds),
        clip_duration=float(clip_duration),
    )
    return json.dumps(res, ensure_ascii=False)


def close_shorts_session(session_id: int) -> None:
    with _shorts_lock:
        session = _shorts_sessions.pop(int(session_id), None)
    if session is not None:
        session.close()


def start_shorts_prefetch(count: int = 4, preferred_quality: int = 720) -> bool:
    from anime_dlp.core import shorts

    return bool(
        shorts.start_background_prefetch(
            target_count=int(count),
            preferred_quality=int(preferred_quality),
        )
    )


def cancel_shorts_prefetch(clear_queue: bool = False) -> None:
    from anime_dlp.core import shorts

    shorts.cancel_background_prefetch(clear_queue=bool(clear_queue))


def get_shorts_prefetch_status() -> str:
    from anime_dlp.core import prefetch, shorts

    return json.dumps(
        {
            "ready_count": int(shorts.prefetched_clips_count()),
            "info_prefetch_idle": bool(prefetch.is_idle()),
        },
        ensure_ascii=False,
    )
