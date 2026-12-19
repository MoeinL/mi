"""Static contract tests for the YueTune iOS MVP.

These tests run on Linux and in GitHub Actions before the Xcode build. They verify the
project configuration, Info.plist contract, LRC parser rules, Swift source sanity and
that no leftover identifiers from removed prototypes remain in the repository.
"""

from __future__ import annotations

import pathlib
import plistlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT_DIR = ROOT / "YueTune"


def read(rel_path: str) -> str:
    return (ROOT / rel_path).read_text(encoding="utf-8")


def swift_files() -> list[pathlib.Path]:
    return sorted(SWIFT_DIR.rglob("*.swift"))


# ---------------------------------------------------------------------------
# Python mirror of LRCParser (kept in sync with YueTune/Services/LRCParser.swift)
# ---------------------------------------------------------------------------

TIME_TAG_RE = re.compile(r"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]")
OFFSET_RE = re.compile(r"\[offset:\s*([+-]?\d+)\]")


def parse_lrc(raw: str) -> list[tuple[float, str]]:
    if not raw:
        return []
    match = OFFSET_RE.search(raw)
    global_offset = (float(match.group(1)) / 1000.0) if match else 0.0
    entries: list[tuple[float, str]] = []
    for line in raw.splitlines():
        tags = list(TIME_TAG_RE.finditer(line))
        if not tags:
            continue
        text = TIME_TAG_RE.sub("", line).strip()
        for tag in tags:
            minutes = float(tag.group(1))
            seconds = float(tag.group(2))
            fraction = 0.0
            if tag.group(3):
                frac_text = tag.group(3)
                fraction = float(frac_text) / (10 ** len(frac_text))
            time = minutes * 60 + seconds + fraction - global_offset
            if time < 0:
                time = 0.0
            entries.append((time, text or "♪"))
    entries.sort(key=lambda item: item[0])
    return entries


def active_index(lines: list[tuple[float, str]], time: float) -> int | None:
    if not lines:
        return None
    result = None
    for index, (line_time, _) in enumerate(lines):
        if line_time <= time + 0.15:
            result = index
        else:
            break
    return result


def normalize_text(value: str) -> str:
    return " ".join(value.strip().lower().split())


def dedupe_tracks(tracks: list[dict]) -> list[dict]:
    """Python mirror of Array<Track>.deduplicated() in Models/Track.swift."""
    seen_keys: set[str] = set()
    seen_ids: set[str] = set()
    result: list[dict] = []
    for track in tracks:
        key = f"{normalize_text(track['title'])}|{normalize_text(track['artist'])}"
        if key in seen_keys or track["id"] in seen_ids:
            continue
        seen_keys.add(key)
        seen_ids.add(track["id"])
        result.append(track)
    return result


def strip_swift_noise(source: str) -> str:
    """Remove comments and string literals so delimiter counts are meaningful."""
    pattern = re.compile(
        r"//[^\n]*|/\*.*?\*/|\"\"\"(?:.|\n)*?\"\"\"|\"(?:\\.|[^\"\\\n])*\"",
        re.DOTALL,
    )
    return pattern.sub("", source)


class ProjectConfigTests(unittest.TestCase):
    def test_project_yml_identity(self):
        text = read("project.yml")
        self.assertIn("name: YueTune", text)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.yuetune.app", text)
        self.assertIn("PRODUCT_NAME: YueTune", text)
        self.assertIn('MARKETING_VERSION: "1.5.0"', text)
        self.assertIn('CURRENT_PROJECT_VERSION: "9"', text)
        self.assertIn('IPHONEOS_DEPLOYMENT_TARGET: "16.0"', text)
        self.assertIn("INFOPLIST_FILE: YueTune/Info.plist", text)
        self.assertIn("ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon", text)
        self.assertIn("deploymentTarget:", text)

    def test_project_sources_present(self):
        text = read("project.yml")
        self.assertIn("path: YueTune", text)
        self.assertIn("Assets.xcassets", text)
        self.assertTrue((ROOT / "YueTune" / "Info.plist").is_file())
        self.assertTrue((ROOT / "YueTune" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "Contents.json").is_file())

    def test_asset_catalog_valid_json(self):
        import json

        for path in (ROOT / "YueTune" / "Resources" / "Assets.xcassets").rglob("Contents.json"):
            json.loads(path.read_text(encoding="utf-8"))
        icon_png = ROOT / "YueTune" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
        self.assertTrue(icon_png.is_file())
        self.assertGreater(icon_png.stat().st_size, 1000)


class InfoPlistTests(unittest.TestCase):
    def setUp(self):
        with open(ROOT / "YueTune" / "Info.plist", "rb") as handle:
            self.plist = plistlib.load(handle)

    def test_display_name_and_bundle_name(self):
        self.assertEqual(self.plist["CFBundleDisplayName"], "YueTune")
        self.assertEqual(self.plist["CFBundleName"], "YueTune")

    def test_bundle_identifier_contract(self):
        self.assertEqual(self.plist["CFBundleIdentifier"], "$(PRODUCT_BUNDLE_IDENTIFIER)")
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.yuetune.app", read("project.yml"))

    def test_version_contract(self):
        self.assertEqual(self.plist["CFBundleShortVersionString"], "$(MARKETING_VERSION)")
        self.assertEqual(self.plist["CFBundleVersion"], "$(CURRENT_PROJECT_VERSION)")

    def test_background_audio_mode(self):
        self.assertEqual(self.plist["UIBackgroundModes"], ["audio"])

    def test_allows_arbitrary_loads(self):
        ats = self.plist["NSAppTransportSecurity"]
        self.assertIs(ats["NSAllowsArbitraryLoads"], True)

    def test_portrait_iphone_launch_screen(self):
        self.assertIn("UIInterfaceOrientationPortrait", self.plist["UISupportedInterfaceOrientations"])
        self.assertIn("UILaunchScreen", self.plist)


class SwiftSourceSanityTests(unittest.TestCase):
    EXPECTED_FILES = [
        "App/YueTuneApp.swift",
        "Models/CustomMusicSource.swift",
        "Models/JSSourceScript.swift",
        "Models/PluginModels.swift",
        "Models/Track.swift",
        "Services/AudioPlayerService.swift",
        "Services/ArtworkLoader.swift",
        "Services/AudiusService.swift",
        "Services/CustomSourceService.swift",
        "Services/JSSourceEngine.swift",
        "Services/LRCParser.swift",
        "Services/LibraryStore.swift",
        "Services/LyricsService.swift",
        "Services/MusicSourceService.swift",
        "Services/PluginService.swift",
        "Services/ZipExtractor.swift",
        "Utils/Formatters.swift",
        "Views/Components.swift",
        "Views/DiscoverView.swift",
        "Views/JSSourcesView.swift",
        "Views/LibraryView.swift",
        "Views/LyricsView.swift",
        "Views/MiniPlayerBar.swift",
        "Views/NowPlayingView.swift",
        "Views/PluginAccountView.swift",
        "Views/PluginStoreView.swift",
        "Views/RootView.swift",
        "Views/SearchView.swift",
        "Views/SettingsView.swift",
        "Services/PluginHostSupport.swift",
        "Services/PluginWebViewHost.swift",
    ]

    def test_expected_swift_files_exist(self):
        for rel in self.EXPECTED_FILES:
            path = SWIFT_DIR / rel
            self.assertTrue(path.is_file(), f"missing {rel}")
            text = path.read_text(encoding="utf-8")
            self.assertGreater(len(text.strip()), 50, f"{rel} is suspiciously empty")

    def test_no_extra_unknown_swift_files(self):
        on_disk = {p.relative_to(SWIFT_DIR).as_posix() for p in swift_files()}
        self.assertEqual(on_disk, set(self.EXPECTED_FILES))

    def test_balanced_delimiters(self):
        for path in swift_files():
            cleaned = strip_swift_noise(path.read_text(encoding="utf-8"))
            pairs = {"{": "}", "(": ")", "[": "]"}
            for opener, closer in pairs.items():
                self.assertEqual(
                    cleaned.count(opener),
                    cleaned.count(closer),
                    f"unbalanced {opener}{closer} in {path.relative_to(ROOT)}",
                )

    def test_braces_nest_correctly(self):
        for path in swift_files():
            cleaned = strip_swift_noise(path.read_text(encoding="utf-8"))
            depth = 0
            for char in cleaned:
                if char == "{":
                    depth += 1
                elif char == "}":
                    depth -= 1
                    self.assertGreaterEqual(depth, 0, f"extra closing brace in {path.name}")
            self.assertEqual(depth, 0, f"unclosed brace in {path.name}")

    def test_import_order_and_main_entry(self):
        app = read("YueTune/App/YueTuneApp.swift")
        self.assertIn("import SwiftUI", app)
        self.assertIn("@main", app)
        self.assertIn("struct YueTuneApp: App", app)
        self.assertIn("RootView()", app)

    def test_no_suspicious_tokens(self):
        for path in swift_files():
            text = path.read_text(encoding="utf-8")
            self.assertNotIn("TODO", text, f"leftover TODO in {path.name}")
            self.assertNotIn("FIXME", text, f"leftover FIXME in {path.name}")


class AudioEngineContractTests(unittest.TestCase):
    def setUp(self):
        self.engine = read("YueTune/Services/AudioPlayerService.swift")

    def test_avplayer_and_session(self):
        for token in [
            "import AVFoundation",
            "AVPlayer",
            "AVAudioSession",
            "setCategory(.playback",
            "setActive(true)",
            "AVPlayerItemDidPlayToEndTime",
        ]:
            self.assertIn(token, self.engine)

    def test_remote_commands_and_now_playing(self):
        for token in [
            "import MediaPlayer",
            "MPRemoteCommandCenter",
            "MPNowPlayingInfoCenter",
            "MPChangePlaybackPositionCommandEvent",
            "MPMediaItemArtwork",
            "MPMediaItemPropertyTitle",
        ]:
            self.assertIn(token, self.engine)

    def test_interruption_and_route_handling(self):
        for token in [
            "AVAudioSession.interruptionNotification",
            "AVAudioSession.routeChangeNotification",
            "oldDeviceUnavailable",
            "shouldResume",
        ]:
            self.assertIn(token, self.engine)

    def test_playback_persistence_keys(self):
        for token in [
            "yuetune.player.queue",
            "yuetune.player.track",
            "yuetune.player.shuffle",
            "yuetune.player.repeat",
        ]:
            self.assertIn(token, self.engine)


class LyricsContractTests(unittest.TestCase):
    def test_parser_source_rules(self):
        source = read("YueTune/Services/LRCParser.swift")
        self.assertIn(r"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]", source)
        self.assertIn("offsetPattern", source)
        self.assertIn("entries.sort", source)
        self.assertIn("static func parse(", source)
        self.assertIn("static func activeIndex(", source)
        # must implement offset, multi-tag support and empty line placeholder
        self.assertIn("time -= globalOffset", source)
        self.assertIn('entry.1.isEmpty ? "♪" : entry.1', source)

    def test_sample_lrc_reference_parse(self):
        raw = (ROOT / "tests" / "fixtures" / "sample.lrc").read_text(encoding="utf-8")
        expected = [
            (0.5, "First line"),
            (5.0, "Second line"),
            (9.5, "Chorus line"),
            (14.75, "Third line"),
            (19.5, "Chorus line"),
            (29.5, "♪"),
        ]
        parsed = parse_lrc(raw)
        self.assertEqual(len(parsed), len(expected))
        for (got_time, got_text), (exp_time, exp_text) in zip(parsed, expected):
            self.assertAlmostEqual(got_time, exp_time, places=3)
            self.assertEqual(got_text, exp_text)

    def test_lrc_parser_edge_cases(self):
        # No tags at all (plain lyrics) -> nothing timed
        self.assertEqual(parse_lrc("just plain words\nno timing"), [])
        # Hundredths / thousandths / colon fractions
        parsed = parse_lrc("[01:02.5]a\n[01:02.50]b\n[01:02.500]c\n[00:03:50]d")
        times = [round(t, 3) for t, _ in parsed]
        self.assertEqual(times, [3.5, 62.5, 62.5, 62.5])

    def test_active_index_contract(self):
        lines = parse_lrc((ROOT / "tests" / "fixtures" / "sample.lrc").read_text(encoding="utf-8"))
        self.assertIsNone(active_index(lines, 0.0))
        self.assertEqual(active_index(lines, 0.4), 0)
        self.assertEqual(active_index(lines, 9.7), 2)
        self.assertEqual(active_index(lines, 15.0), 3)
        self.assertEqual(active_index(lines, 60.0), len(lines) - 1)

    def test_lyrics_service_uses_lrclib(self):
        source = read("YueTune/Services/LyricsService.swift")
        self.assertIn("lrclib.net", source)
        self.assertIn("/api/get", source)
        self.assertIn("/api/search", source)
        self.assertIn("syncedLyrics", source)


class FeatureContractTests(unittest.TestCase):
    def test_itunes_builtin_source_removed(self):
        self.assertFalse((ROOT / "YueTune" / "Services" / "ITunesService.swift").exists())
        for rel in [
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Views/DiscoverView.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/SettingsView.swift",
        ]:
            source = read(rel)
            self.assertNotIn("iTunes", source, rel)
            self.assertNotIn("itunes.apple.com", source, rel)

    def test_custom_source_support(self):
        source = read("YueTune/Services/CustomSourceService.swift")
        self.assertIn("{query}", source)
        self.assertIn("stream_url", source)
        self.assertIn("artwork_url", source)
        self.assertIn("results", source)

    def test_discover_plugin_shelves_and_empty_state(self):
        source = read("YueTune/Views/DiscoverView.swift")
        for token in [
            "PluginService.shared.discoverShelves()",
            "尚未添加音乐插件",
            "添加插件源并安装插件后即可浏览推荐与听歌",
            "去添加插件源",
            "最近播放",
            "ForEach(pluginShelves)",
        ]:
            self.assertIn(token, source, token)
        for removed in ["每日精选", "音乐源", "iTunes", "AudiusService"]:
            self.assertNotIn(removed, source, removed)

    def test_now_playing_features(self):
        source = read("YueTune/Views/NowPlayingView.swift")
        for token in [
            "palette",
            "LyricsView(",
            "QueueSheet",
            "AddToPlaylistSheet",
            "toggleShuffle",
            "cycleRepeatMode",
            "Slider(",
            "toggleFavorite",
        ]:
            self.assertIn(token, source)
        lyrics_source = read("YueTune/Views/LyricsView.swift")
        self.assertIn("onSeek(line.time)", lyrics_source)
        self.assertIn("proxy.scrollTo", lyrics_source)
        self.assertIn("activeIndex", lyrics_source)

    def test_dominant_color_extraction(self):
        source = read("YueTune/Services/ArtworkLoader.swift")
        self.assertIn("CoreImage", source)
        self.assertIn("CIAreaAverage", source)
        self.assertIn("PaletteExtractor", source)

    def test_library_features(self):
        lib = read("YueTune/Services/LibraryStore.swift")
        for token in ["favorites", "playlists", "recents", "localTracks", "customAPIURL", "lyricsEnabled"]:
            self.assertIn(token, lib)
        library_view = read("YueTune/Views/LibraryView.swift")
        for token in ["喜欢的音乐", "最近播放", "本地导入", "新建播放列表", ".fileImporter", "SettingsView"]:
            self.assertIn(token, library_view)

    def test_settings_view(self):
        source = read("YueTune/Views/SettingsView.swift")
        for token in ["插件源与插件", "JS 音源脚本", "自定义 JSON 接口", "内置 Audius 免费曲源", "自动获取同步歌词", "清除播放缓存与最近播放", "YueTune", "1.5.0 (9)"]:
            self.assertIn(token, source)
        for removed in ["MusicSourceOption.builtInOptions", "selectBuiltInSource", "iTunes", "默认完整曲源"]:
            self.assertNotIn(removed, source)

    def test_source_picker_persistence(self):
        lib = read("YueTune/Services/LibraryStore.swift")
        self.assertIn("@Published var sourceOption: MusicSourceOption = .plugin", lib)
        self.assertIn("snapshot.sourceOption ?? .plugin", lib)
        self.assertIn("sourceOption: sourceOption", lib)
        self.assertIn("@Published var audiusEnabled: Bool = false", lib)
        self.assertIn("audiusEnabled = snapshot.audiusEnabled ?? false", lib)
        self.assertIn("audiusEnabled: audiusEnabled", lib)
        picker = read("YueTune/Services/MusicSourceService.swift")
        for token in [
            "enum MusicSourceOption",
            "case plugin",
            "case custom",
            "case audius",
            "插件源",
            "自定义 JSON 接口",
            "Audius 免费曲源",
            "case \"audius\":",
        ]:
            self.assertIn(token, picker)

    def test_source_routing_uses_selected_option(self):
        router = read("YueTune/Services/MusicSourceService.swift")
        for token in [
            "static func search(",
            "option: MusicSourceOption",
            "customSource: CustomMusicSource?",
            "PluginService.shared.search(pluginID:",
            "firstSearchablePluginID()",
            "CustomSourceService.shared.search(term: term, apiURL: url, limit: limit)",
            "AudiusService.shared.search(term: term, limit: limit)",
        ]:
            self.assertIn(token, router)
        for removed in ["ITunesService", "iTunes", "automaticSearch"]:
            self.assertNotIn(removed, router)
        for rel in ["YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            view = read(rel)
            self.assertIn("MusicSourceService.search(", view, f"{rel} should route through MusicSourceService")
            self.assertIn("library.sourceOption", view, f"{rel} should pass the selected source")
        # Discover renders plugin shelves only; optional Audius shelf is gated by audiusEnabled
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("PluginService.shared.discoverShelves()", discover)
        self.assertIn("MusicSourceService.audiusDiscover(", discover)
        self.assertNotIn("MusicSourceService.search(", discover)
        for rel in ["YueTune/Views/DiscoverView.swift", "YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            self.assertNotIn("ITunesService", read(rel), f"{rel} still references iTunes")

    def test_audius_public_client(self):
        source = read("YueTune/Services/AudiusService.swift")
        for token in [
            "https://api.audius.co",
            "/v1/tracks/search",
            "/stream?app_name=",
            "app_name",
            "YueTune",
            "query",
            "limit",
            "healthyHost",
            "filterPlayable",
            "isPlayable",
            "httpMethod = \"HEAD\"",
            "is_streamable",
            "is_stream_gated",
            "is_available",
            "audius-",
        ]:
            self.assertIn(token, source)
        readme = read("README.md")
        self.assertIn("Audius", readme)
        self.assertIn("api.audius.co", readme)

    def test_mini_player_rounded_clipping(self):
        mini = read("YueTune/Views/MiniPlayerBar.swift")
        for token in [
            ".regularMaterial",
            "RoundedRectangle(cornerRadius: 18, style: .continuous)",
            "backingColor",
            "colorScheme",
            "clipShape",
            ".shadow(",
        ]:
            self.assertIn(token, mini)
        # the outer clip must come after the progress bar body so the bar is clipped inside the corners
        self.assertGreater(mini.index(".clipShape(cardShape)"), mini.index("GeometryReader"))
        self.assertGreater(mini.index(".clipShape(cardShape)"), mini.index(".frame(height: 2)"))

    def test_concise_settings_hint(self):
        settings = read("YueTune/Views/SettingsView.swift")
        self.assertIn("info.circle", settings)
        self.assertIn("popover", settings)
        self.assertIn("https://example.com/api/search?q={query}", settings)
        # the old verbose schema explanation and bare single URL box must be gone from the form
        self.assertNotIn("同名字段的数组结构", settings)
        self.assertNotIn("支持 { results:", settings)
        self.assertNotIn("可选：填入任意返回 JSON 的音乐 API 地址", settings)
        self.assertNotIn("TextField(\"https://example.com/api/search?q={query}\", text: $library.customAPIURL)", settings)

    def test_bottom_scroll_insets(self):
        mini = read("YueTune/Views/MiniPlayerBar.swift")
        self.assertIn("listBottomPadding: CGFloat = 176", mini)
        self.assertIn("listBottomInset: CGFloat = 76", mini)
        for rel in [
            "YueTune/Views/DiscoverView.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/LibraryView.swift",
        ]:
            self.assertIn("MiniPlayerLayout.listBottomPadding", read(rel), f"{rel} missing bottom padding")
        library_view = read("YueTune/Views/LibraryView.swift")
        self.assertIn(".safeAreaInset(edge: .bottom)", library_view)
        self.assertIn("MiniPlayerLayout.listBottomInset", library_view)

    def test_discover_card_text_truncation(self):
        components = read("YueTune/Views/Components.swift")
        self.assertIn(".truncationMode(.tail)", components)
        self.assertIn(".clipped()", components)

    def test_three_tabs_and_mini_player(self):
        root = read("YueTune/Views/RootView.swift")
        for token in ['Label("发现"', 'Label("搜索"', 'Label("音乐库"', "MiniPlayerBar", "fullScreenCover"]:
            self.assertIn(token, root)
        mini = read("YueTune/Views/MiniPlayerBar.swift")
        self.assertIn("onTap", mini)
        self.assertIn("togglePlayPause", mini)


class WorkflowContractTests(unittest.TestCase):
    def setUp(self):
        self.workflow = read(".github/workflows/build-ipa.yml")

    def test_triggers_and_permissions(self):
        self.assertIn("workflow_dispatch", self.workflow)
        self.assertIn("branches: [main]", self.workflow)
        self.assertNotIn("contents: write", self.workflow)
        self.assertNotIn("pull_request_target", self.workflow)

    def test_macos_runner_and_steps(self):
        for token in [
            "runs-on: macos-15",
            "xcodebuild -project NOCTRA.xcodeproj -scheme NOCTRA",
            "CODE_SIGNING_ALLOWED=NO",
            "NOCTRA-unsigned.ipa",
            "actions/upload-artifact@v4",
            "name: NOCTRA-unsigned-ipa",
        ]:
            self.assertIn(token, self.workflow)

    def test_no_removed_ios_workflow_added(self):
        # The legacy workflow stays untouched because the GitHub connection cannot edit workflows.
        self.assertFalse((ROOT / ".github" / "workflows" / "build-ios.yml").exists())


class CleanlinessTests(unittest.TestCase):
    FORBIDDEN_WORDS = [
        ("Coda", re.compile(r"(?<![A-Za-z])Coda(?![A-Za-z])")),
        ("caicai", re.compile(r"caicai", re.IGNORECASE)),
        ("NOCTRA", re.compile(r"noctra", re.IGNORECASE)),
        ("EmberPlay", re.compile(r"emberplay", re.IGNORECASE)),
        ("NELLO", re.compile(r"nello", re.IGNORECASE)),
        ("fmao.eu.org", re.compile(r"fmao\.eu\.org", re.IGNORECASE)),
        ("9527", re.compile(r"9527")),
        ("MoeinL", re.compile(r"moein", re.IGNORECASE)),
        ("AGPL", re.compile(r"agpl", re.IGNORECASE)),
        ("yuetune_repo", re.compile(r"yuetune_repo", re.IGNORECASE)),
    ]

    TEXT_SUFFIXES = {".swift", ".yml", ".yaml", ".md", ".plist", ".json", ".lrc", ".txt"}

    def scanned_files(self) -> list[pathlib.Path]:
        files: list[pathlib.Path] = []
        for path in ROOT.rglob("*"):
            if not path.is_file():
                continue
            rel = path.relative_to(ROOT).as_posix()
            if rel.startswith(".git/"):
                continue
            if path.suffix.lower() not in self.TEXT_SUFFIXES:
                continue
            files.append(path)
        return files

    def test_no_forbidden_strings_in_repo(self):
        violations = []
        for path in self.scanned_files():
            rel = path.relative_to(ROOT).as_posix()
            if rel in ("tests/test_yuetune.py", ".github/workflows/build-ipa.yml"):
                continue  # test file lists the words; legacy workflow stays untouched
            text = path.read_text(encoding="utf-8", errors="ignore")
            for word, pattern in self.FORBIDDEN_WORDS:
                if pattern.search(text):
                    violations.append(f"{rel}: {word}")
        self.assertEqual(violations, [], f"forbidden leftovers found: {violations}")

    def test_old_prototype_files_removed(self):
        for rel in [
            "NOCTRA",
            "NOCTRATests",
            "ANDROID_RESEARCH.md",
            "DISCOVER.md",
            "ONBOARDING.md",
            "test.txt",
            "tests/static_checks.py",
        ]:
            self.assertFalse((ROOT / rel).exists(), f"old prototype path still exists: {rel}")

    def test_legacy_project_shell_contains_only_yuetune_sources(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        scheme = read("NOCTRA.xcodeproj/xcshareddata/xcschemes/NOCTRA.xcscheme")
        self.assertIn("PRODUCT_NAME = NOCTRA;", pbx)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER = com.yuetune.app;", pbx)
        self.assertIn("INFOPLIST_FILE = YueTune/Info.plist;", pbx)
        self.assertIn("MARKETING_VERSION = 1.5.0;", pbx)
        self.assertIn("CURRENT_PROJECT_VERSION = 9;", pbx)
        self.assertIn("IPHONEOS_DEPLOYMENT_TARGET = 16.0;", pbx)
        self.assertIn("SWIFT_VERSION = 5.0;", pbx)
        self.assertIn("Assets.xcassets in Resources", pbx)
        self.assertIn("BlueprintName=\"NOCTRA\"", scheme)
        self.assertIn("NOCTRA.app", scheme)
        for path in swift_files():
            self.assertIn(f"{path.name} in Sources", pbx, f"missing from project: {path.name}")
        for old in ["NOCTRA.swift", "NativeViews.swift", "MPVKit", "PlaybackSupport.swift", "OnboardingView.swift"]:
            self.assertNotIn(old, pbx)

    def test_pbxproj_balanced(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        self.assertTrue(pbx.startswith("// !$*UTF8*$!"))
        self.assertEqual(pbx.count("{"), pbx.count("}"))
        self.assertEqual(pbx.count("("), pbx.count(")"))

    def test_repo_has_no_secrets(self):
        secret_patterns = [
            re.compile(r"ghp_[A-Za-z0-9]{20,}"),
            re.compile(r"github_pat_[A-Za-z0-9_]{20,}"),
            re.compile(r"sk-[A-Za-z0-9]{20,}"),
            re.compile(r"Bearer\s+[A-Za-z0-9._-]{20,}"),
        ]
        for path in self.scanned_files():
            rel = path.relative_to(ROOT).as_posix()
            if rel == "tests/test_yuetune.py":
                continue
            text = path.read_text(encoding="utf-8", errors="ignore")
            for pattern in secret_patterns:
                self.assertIsNone(pattern.search(text), f"possible secret in {rel}")

    def test_clean_readme(self):
        readme = read("README.md")
        self.assertIn("YueTune", readme)
        self.assertIn("com.yuetune.app", readme)
        self.assertIn("1.5.0", readme)
        self.assertIn("iOS 16", readme)
        self.assertGreater(len(readme), 200)


class BufferingAndSpinnerTests(unittest.TestCase):
    def setUp(self):
        self.engine = read("YueTune/Services/AudioPlayerService.swift")
        self.now = read("YueTune/Views/NowPlayingView.swift")
        self.mini = read("YueTune/Views/MiniPlayerBar.swift")

    def test_fast_start_player_configuration(self):
        for token in [
            "automaticallyWaitsToMinimizeStalling = false",
            "preferredForwardBufferDuration = 2.0",
            "observe(\\.timeControlStatus",
            "observe(\\.status",
            "waitingToPlayAtSpecifiedRate",
        ]:
            self.assertIn(token, self.engine)

    def test_published_buffering_state_and_slow_warning(self):
        for token in [
            "@Published var isBuffering",
            "@Published var isSlowBuffering",
            "@Published var playbackError",
            "item.status == .unknown",
            ".now() + 12",
            "isSlowBuffering = true",
            "播放失败",
            "func retry()",
        ]:
            self.assertIn(token, self.engine)
        self.assertIn("网络较慢，正在缓冲…", self.now)
        self.assertIn("网络较慢，正在缓冲…", self.mini)

    def test_item_failure_sets_error_and_stops_buffering(self):
        self.assertIn("case .failed:", self.engine)
        self.assertIn("failPlayback()", self.engine)
        self.assertIn("AVPlayerItemFailedToPlayToEndTime", self.engine)
        self.assertIn("clearBuffering()", self.engine)
        self.assertIn("wantsPlayback = false", self.engine)

    def test_spinner_inside_play_pause_buttons(self):
        for name, source in [("NowPlayingView", self.now), ("MiniPlayerBar", self.mini)]:
            self.assertIn("player.isBuffering", source, name)
            self.assertIn("ProgressView()", source, name)
            self.assertIn("player.togglePlayPause()", source, name)
        # spinner sits in the same button label as the play/pause icon
        now_idx = self.now.index("player.isBuffering")
        toggle_idx = self.now.index("player.togglePlayPause()")
        self.assertLess(toggle_idx, now_idx)
        mini_idx = self.mini.index("player.isBuffering")
        mini_toggle_idx = self.mini.index("player.togglePlayPause()")
        self.assertLess(mini_toggle_idx, mini_idx)

    def test_slow_buffering_and_error_feedback_in_now_playing(self):
        for token in [
            "player.isSlowBuffering",
            "网络较慢，正在缓冲…",
            "player.playbackError",
            "player.retry()",
            "重试",
        ]:
            self.assertIn(token, self.now)
        self.assertIn("播放失败", self.mini)


class DeduplicationTests(unittest.TestCase):
    def test_track_dedup_helper_source(self):
        track = read("YueTune/Models/Track.swift")
        for token in [
            "var dedupKey",
            "func deduplicated()",
            "lowercased()",
            "trimmingCharacters(in: .whitespacesAndNewlines)",
            "seenKeys.insert(key)",
            "seenIDs.insert(track.id)",
        ]:
            self.assertIn(token, track)

    def test_search_dedup_in_services_and_view(self):
        for rel in [
            "YueTune/Services/AudiusService.swift",
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Views/SearchView.swift",
        ]:
            self.assertIn(".deduplicated()", read(rel), f"{rel} must deduplicate results")

    def test_discover_and_recents_dedup(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("PluginService.shared.discoverShelves()", discover)
        self.assertIn("library.recents.deduplicated()", discover)
        self.assertIn(".deduplicated()", discover)
        library = read("YueTune/Services/LibraryStore.swift")
        self.assertIn("func recordRecent(", library)
        self.assertIn("$0.dedupKey == track.dedupKey", library)
        self.assertIn("snapshot.recents.deduplicated()", library)
        library_view = read("YueTune/Views/LibraryView.swift")
        self.assertIn("library.recents.deduplicated()", library_view)

    def test_dedup_behaviour_mirror(self):
        tracks = [
            {"id": "a1", "title": "Hello World", "artist": "Artist A", "duration": 200.0},
            {"id": "a2", "title": "  hello   world ", "artist": "artist a", "duration": 200.0},
            {"id": "a3", "title": "Long Mix", "artist": "DJ", "duration": 3086.0},
            {"id": "a4", "title": "Long Mix", "artist": "dj", "duration": 3086.0},
        ]
        result = dedupe_tracks(tracks)
        # first valid entry wins; long tracks are preserved untouched (no duration filtering)
        self.assertEqual([t["id"] for t in result], ["a1", "a3"])
        self.assertEqual(result[1]["duration"], 3086.0)
        # repeated ids are collapsed even if the title differs
        same_id = [
            {"id": "x", "title": "One", "artist": "A"},
            {"id": "x", "title": "Two", "artist": "A"},
        ]
        self.assertEqual([t["title"] for t in dedupe_tracks(same_id)], ["One"])

    def test_clean_filter_never_drops_long_audius_tracks(self):
        audius = read("YueTune/Services/AudiusService.swift")
        # Only a short-clip floor (< 60s) exists; no upper duration cap drops long mixes.
        for forbidden in [
            "duration > 12",
            "duration > 15",
            "duration > 60",
            "duration > 720",
            "duration > 900",
            "duration > 1200",
            "720",
            "900",
            "1200",
            "durationFilter",
        ]:
            self.assertNotIn(forbidden, audius)
        self.assertIn("static let minimumCleanDuration: Double = 60", audius)
        self.assertIn("duration < minimumCleanDuration", audius)
        # duration is mapped straight through from the API response
        self.assertIn("duration: item.duration.map { Double($0) }", audius)
        # playability filtering only rejects explicitly gone streams, never long audio
        self.assertIn("[403, 404, 410]", audius)
        for rel in [
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/DiscoverView.swift",
        ]:
            source = read(rel)
            for forbidden in ["duration >", "duration <", "1200", "900"]:
                self.assertNotIn(forbidden, source, f"{rel} should not filter by duration")


class DiscoverCleanShelfTests(unittest.TestCase):
    def test_discover_uses_only_plugin_shelves_and_optional_audius(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("PluginService.shared.discoverShelves()", discover)
        self.assertNotIn("MusicSourceService.search(", discover)
        self.assertNotIn("library.sourceOption", discover)
        self.assertNotIn("ITunesService", discover)
        self.assertNotIn("iTunes", discover)
        self.assertIn("music.note", discover)
        self.assertIn("shelfCard(", discover)
        # Audius shelf is only built behind the user-enabled audiusOn gate
        gate_idx = discover.index("let audiusOn = library.audiusEnabled")
        gate_block = discover[gate_idx:gate_idx + 400]
        self.assertIn("if audiusOn,", gate_block)
        self.assertIn("MusicSourceService.audiusDiscover(", gate_block)
        router = read("YueTune/Services/MusicSourceService.swift")
        self.assertIn("static func audiusDiscover(", router)
        self.assertIn("AudiusService.shared.search(term: term, limit: limit)", router)
        self.assertNotIn("ITunesService", router)

    def test_discover_top_safe_area_protection(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn(".safeAreaInset(edge: .top", discover)
        self.assertIn(".ultraThinMaterial", discover)
        self.assertIn("ignoresSafeAreaEdges: .top", discover)

    def test_search_and_library_keep_system_navigation_bars(self):
        for rel in ["YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            source = read(rel)
            self.assertIn(".navigationTitle(", source, rel)
            self.assertNotIn(".toolbar(.hidden, for: .navigationBar)", source, rel)


class LyricsHygieneTests(unittest.TestCase):
    def test_switching_tracks_clears_previous_lyrics(self):
        engine = read("YueTune/Services/AudioPlayerService.swift")
        for token in [
            "resetLyrics()",
            "lyrics = []",
            "lyricsLoading = true",
            "lyricsLoading = false",
            "lyricsLoaded = false",
            "lyricsLoaded = true",
        ]:
            self.assertIn(token, engine)
        load_start = engine.index("private func load(track:")
        load_end = engine.index("private func loadArtwork(", load_start)
        self.assertIn("resetLyrics()", engine[load_start:load_end])

    def test_lyrics_view_loading_and_empty_states(self):
        view = read("YueTune/Views/LyricsView.swift")
        for token in ["正在加载歌词", "暂无同步歌词", "ProgressView()", "isLoading"]:
            self.assertIn(token, view)


class LayoutAndDarkModeTests(unittest.TestCase):
    def test_all_scrollable_lists_clear_mini_player(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        search = read("YueTune/Views/SearchView.swift")
        library = read("YueTune/Views/LibraryView.swift")
        self.assertIn("MiniPlayerLayout.listBottomPadding", discover)
        self.assertIn("MiniPlayerLayout.listBottomPadding", search)
        self.assertIn("MiniPlayerLayout.listBottomInset", library)
        self.assertIn(".safeAreaInset(edge: .bottom)", library)
        # favorites, recents, local tracks and playlist detail all clear the floating bar
        self.assertGreaterEqual(library.count("MiniPlayerLayout.listBottomPadding"), 4)

    def test_adaptive_dark_mode_colors(self):
        for rel in [
            "YueTune/Views/DiscoverView.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/LibraryView.swift",
            "YueTune/Views/SettingsView.swift",
            "YueTune/Views/MiniPlayerBar.swift",
            "YueTune/Views/Components.swift",
        ]:
            source = read(rel)
            self.assertNotIn(".preferredColorScheme(.light)", source, rel)
            self.assertNotIn("Color(uiColor: .white)", source, rel)
            self.assertNotIn("Color(uiColor: .black)", source, rel)
        mini = read("YueTune/Views/MiniPlayerBar.swift")
        for token in ["colorScheme", ".regularMaterial", "Color(uiColor: .systemBackground)"]:
            self.assertIn(token, mini)
        for rel in [
            "YueTune/Views/DiscoverView.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/LibraryView.swift",
        ]:
            self.assertIn("systemBackground", read(rel), rel)



# ---------------------------------------------------------------------------
# Python mirror of CustomSourceService JSON parsing (kept in sync with
# YueTune/Services/CustomSourceService.swift)
# ---------------------------------------------------------------------------

CS_ARRAY_KEYS = ["results", "data", "songs", "list", "items", "tracks"]


def cs_extract_items(payload):
    if isinstance(payload, list):
        return [item for item in payload if isinstance(item, dict)]
    if not isinstance(payload, dict):
        return []
    for key in CS_ARRAY_KEYS:
        value = payload.get(key)
        if isinstance(value, list):
            return [item for item in value if isinstance(item, dict)]
    for container in ("data", "result", "results"):
        nested = payload.get(container)
        if isinstance(nested, dict):
            for key in CS_ARRAY_KEYS:
                if key == "data":
                    continue
                value = nested.get(key)
                if isinstance(value, list):
                    return [item for item in value if isinstance(item, dict)]
    return []


def cs_first_string(item, keys):
    for key in keys:
        value = item.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return str(value)
    return None


def cs_numeric(raw):
    if isinstance(raw, (int, float)) and not isinstance(raw, bool):
        return float(raw)
    if isinstance(raw, str):
        try:
            return float(raw)
        except ValueError:
            return None
    return None


def cs_artist(item):
    direct = cs_first_string(item, ["artist", "singer", "author", "artistName"])
    if direct:
        return direct
    for key in ("artists", "artist", "singers"):
        value = item.get(key)
        if isinstance(value, list):
            names = []
            for element in value:
                if isinstance(element, str) and element.strip():
                    names.append(element.strip())
                elif isinstance(element, dict):
                    name = cs_first_string(element, ["name", "artistName", "title"])
                    if name:
                        names.append(name)
            if names:
                return " / ".join(names)
        if isinstance(value, dict):
            name = cs_first_string(value, ["name", "artistName"])
            if name:
                return name
    return None


def cs_duration(item):
    for key in ("duration", "length"):
        value = cs_numeric(item.get(key))
        if value is not None:
            return value
    value = cs_numeric(item.get("trackTimeMillis"))
    if value is not None:
        return value / 1000.0
    value = cs_numeric(item.get("dt"))
    if value is not None:
        return value / 1000.0 if value > 1000 else value
    return None


def cs_parse_track(item):
    title = cs_first_string(item, ["title", "name", "songName", "trackName", "song"])
    stream = cs_first_string(
        item,
        [
            "stream_url", "streamUrl", "url", "audio", "playUrl",
            "preview_url", "previewUrl", "audio_url", "src", "play_url",
        ],
    )
    if not title or not stream:
        return None
    artist = cs_artist(item) or "未知歌手"
    album = cs_first_string(item, ["album", "albumName", "collectionName"]) or ""
    artwork = cs_first_string(
        item,
        [
            "artwork_url", "artworkUrl", "cover", "pic", "picUrl",
            "artwork", "image", "artworkUrl100", "cover_url", "coverUrl",
        ],
    )
    raw_id = cs_first_string(item, ["id", "trackId", "songId", "mid"]) or f"{title}-{artist}"
    return {
        "id": f"custom-{raw_id}",
        "title": title,
        "artist": artist,
        "album": album,
        "artworkURL": artwork,
        "streamURL": stream,
        "duration": cs_duration(item),
    }


class KeyboardMiniPlayerTests(unittest.TestCase):
    def setUp(self):
        self.root = read("YueTune/Views/RootView.swift")
        self.search = read("YueTune/Views/SearchView.swift")

    def test_keyboard_safe_area_ignored_on_root_and_mini_player_overlay(self):
        token = ".ignoresSafeArea(.keyboard, edges: .bottom)"
        self.assertGreaterEqual(self.root.count(token), 2, "root container and mini-player overlay must ignore the keyboard safe area")
        self.assertIn("MiniPlayerBar(onTap:", self.root)
        self.assertIn("proxy.safeAreaInsets.bottom", self.root)
        self.assertIn("bottomInset + 52", self.root)
        # the overlay itself must carry the ignore-keyboard modifier before its transition
        overlay_idx = self.root.index("MiniPlayerBar(onTap:")
        ignore_idx = self.root.find(token, overlay_idx)
        transition_idx = self.root.index(".transition(", overlay_idx)
        self.assertNotEqual(ignore_idx, -1)
        self.assertLess(ignore_idx, transition_idx)

    def test_search_header_layout_while_typing(self):
        # search field and source status label sit above the scrolling results
        field_idx = self.search.index("searchField")
        badge_idx = self.search.index("sourceBadge", field_idx)
        scroll_idx = self.search.index("ScrollView {", field_idx)
        self.assertLess(field_idx, badge_idx)
        self.assertLess(badge_idx, scroll_idx)
        self.assertIn(".scrollDismissesKeyboard(.interactively)", self.search)
        self.assertIn("activeSourceLabel", self.search)


class MultiSourceManagerTests(unittest.TestCase):
    def setUp(self):
        self.model = read("YueTune/Models/CustomMusicSource.swift")
        self.store = read("YueTune/Services/LibraryStore.swift")
        self.settings = read("YueTune/Views/SettingsView.swift")
        self.router = read("YueTune/Services/MusicSourceService.swift")

    def test_custom_music_source_model(self):
        for token in [
            "struct CustomMusicSource: Identifiable, Codable, Hashable",
            "var id: UUID",
            "var name: String",
            "var urlTemplate: String",
            "var trimmedURL: String",
            "var displayName: String",
            "static func defaultName(for urlTemplate: String) -> String",
        ]:
            self.assertIn(token, self.model)

    def test_library_store_persists_custom_sources_in_userdefaults(self):
        for token in [
            "@Published var customSources: [CustomMusicSource]",
            "@Published var activeCustomSourceID: UUID?",
            'static let customSourcesDefaultsKey = "yuetune.custom.sources"',
            'static let activeCustomSourceDefaultsKey = "yuetune.custom.activeSourceID"',
            "persistCustomSources()",
            "loadCustomSources()",
            "func addCustomSource(name: String, urlTemplate: String)",
            "func updateCustomSource(_ source: CustomMusicSource)",
            "func deleteCustomSource(_ source: CustomMusicSource)",
            "func selectCustomSource(_ source: CustomMusicSource)",
            "func selectPluginSource(_ id: String)",
            "var activeCustomSource: CustomMusicSource?",
            "var activeCustomAPIURL: String",
            "UserDefaults.standard",
        ]:
            self.assertIn(token, self.store)

    def test_legacy_single_url_migrates_automatically(self):
        for token in [
            "var customAPIURL: String? = nil",
            "legacySnapshotURL = snapshot.customAPIURL",
            "legacyCustomAPIURLDefaultsKey",
            "migrateLegacyCustomSourceIfNeeded",
            "customSources = [migrated]",
            "activeCustomSourceID = migrated.id",
        ]:
            self.assertIn(token, self.store)

    def test_optional_audius_and_custom_list_ui(self):
        for token in [
            "enum MusicSourceOption",
            "case plugin",
            "case custom",
            "case audius",
            '"插件源"',
            '"自定义 JSON 接口"',
            '"Audius 免费曲源"',
        ]:
            self.assertIn(token, self.router)
        self.assertNotIn("builtInOptions", self.router)
        for token in [
            'Text("插件源与插件")',
            'Text("JS 音源脚本")',
            'Text("自定义 JSON 接口")',
            'Text("内置 Audius 免费曲源")',
            "ForEach(library.customSources)",
            ".swipeActions(edge: .trailing",
            "Menu {",
            "selectCustomSource(source)",
            "deleteCustomSource(source)",
            'Label("添加音乐源", systemImage: "plus.circle.fill")',
            ".sheet(item: $presentation.sheet)",
            "CustomSourceEditorView(existing: editingSource)",
            'Text("名称")',
            'Text("接口地址")',
            'TextField("https://example.com/api/search?q={query}", text: $urlTemplate)',
        ]:
            self.assertIn(token, self.settings)
        for removed in [
            "MusicSourceOption.builtInOptions",
            "selectBuiltInSource",
            "iTunes",
            "默认完整曲源",
        ]:
            self.assertNotIn(removed, self.settings)

    def test_test_button_calls_real_endpoint_and_shows_result(self):
        for token in [
            'Label("测试接口", systemImage: "antenna.radiowaves.left.and.right")',
            "CustomSourceService.shared.testConnection(apiURL: url, term: \"hello\")",
            '"连接成功 · 返回 \\(count) 首"',
            "error.localizedDescription",
            "jsonObject(with:",
            "CustomSourceError.httpStatus",
            "CustomSourceError.invalidJSON",
        ]:
            self.assertIn(token, self.settings + read("YueTune/Services/CustomSourceService.swift"))

    def test_search_views_route_active_custom_source(self):
        for rel in ["YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            view = read(rel)
            self.assertIn("library.activeCustomSource", view, rel)
            self.assertIn("customSource: customSource", view, rel)
            self.assertNotIn("library.customAPIURL", view, rel)


class CustomSourceParsingTests(unittest.TestCase):
    def setUp(self):
        self.source = read("YueTune/Services/CustomSourceService.swift")

    def test_expanded_json_shape_tokens_in_swift(self):
        for token in [
            "static func isSupportedShape(",
            "static func extractItems(",
            "static func track(from item: [String: Any]) -> Track?",
            "func testConnection(apiURL: String, term: String = \"hello\")",
            ".deduplicated()",
            "durationValue",
            "artistString",
        ]:
            self.assertIn(token, self.source)
        for key in ['"results"', '"data"', '"songs"', '"list"', '"items"', '"tracks"', '"result"']:
            self.assertIn(key, self.source)
        for field in [
            '"songName"', '"singer"', '"author"', '"artists"', '"albumName"',
            '"pic"', '"picUrl"', '"playUrl"', '"dt"', '"length"',
        ]:
            self.assertIn(field, self.source)

    def test_extract_items_all_shapes(self):
        item = {"title": "Hello", "artist": "Adele", "stream_url": "https://x/a.mp3"}
        shapes = [
            [item],
            {"results": [item]},
            {"data": [item]},
            {"songs": [item]},
            {"list": [item]},
            {"items": [item]},
            {"tracks": [item]},
            {"data": {"songs": [item]}},
            {"data": {"list": [item]}},
            {"result": {"songs": [item]}},
        ]
        for payload in shapes:
            self.assertEqual(len(cs_extract_items(payload)), 1, payload)
        self.assertEqual(cs_extract_items({"unknown": []}), [])

    def test_track_field_variants(self):
        variants = [
            {"title": "T1", "artist": "A1", "stream_url": "https://x/1.mp3", "artwork_url": "https://x/1.jpg", "duration": 200.0},
            {"name": "T2", "singer": "A2", "url": "https://x/2.mp3", "cover": "https://x/2.jpg", "length": 95},
            {"songName": "T3", "author": "A3", "audio": "https://x/3.mp3", "pic": "https://x/3.jpg", "dt": 245000},
            {"title": "T4", "artists": ["A4", "B4"], "playUrl": "https://x/4.mp3", "picUrl": "https://x/4.jpg", "dt": 180},
            {"title": "T5", "artists": [{"name": "A5"}], "preview_url": "https://x/5.mp3", "artworkUrl": "https://x/5.jpg", "duration": "120"},
            {"name": "T6", "artist": "A6", "streamUrl": "https://x/6.mp3", "cover_url": "https://x/6.jpg", "albumName": "Album6", "duration": 60},
        ]
        parsed = [cs_parse_track(item) for item in variants]
        for track in parsed:
            self.assertIsNotNone(track)
        self.assertEqual([t["title"] for t in parsed], ["T1", "T2", "T3", "T4", "T5", "T6"])
        self.assertEqual([t["artist"] for t in parsed], ["A1", "A2", "A3", "A4 / B4", "A5", "A6"])
        self.assertEqual([t["streamURL"] for t in parsed], [f"https://x/{i}.mp3" for i in range(1, 7)])
        self.assertEqual([t["artworkURL"] for t in parsed], [f"https://x/{i}.jpg" for i in range(1, 7)])
        self.assertEqual(parsed[0]["duration"], 200.0)
        self.assertEqual(parsed[1]["duration"], 95.0)
        self.assertEqual(parsed[2]["duration"], 245.0)
        self.assertEqual(parsed[3]["duration"], 180.0)
        self.assertEqual(parsed[4]["duration"], 120.0)
        self.assertEqual(parsed[5]["album"], "Album6")
        # items without a playable stream are skipped
        self.assertIsNone(cs_parse_track({"title": "No Stream", "artist": "X"}))

    def test_long_mixes_are_never_filtered(self):
        long_mix = {"title": "Long Mix", "artist": "DJ", "stream_url": "https://x/long.mp3", "duration": 3086}
        parsed = cs_parse_track(long_mix)
        self.assertEqual(parsed["duration"], 3086.0)
        for forbidden in ["duration >", "duration <", "720", "900", "1200", "filterLong"]:
            self.assertNotIn(forbidden, self.source)


class Version150ContractTests(unittest.TestCase):
    def test_version_bumped_everywhere(self):
        self.assertIn('MARKETING_VERSION: "1.5.0"', read("project.yml"))
        self.assertIn('CURRENT_PROJECT_VERSION: "9"', read("project.yml"))
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        self.assertEqual(pbx.count("MARKETING_VERSION = 1.5.0;"), 2)
        self.assertEqual(pbx.count("CURRENT_PROJECT_VERSION = 9;"), 2)
        for name in [
            "CustomMusicSource.swift",
            "JSSourceEngine.swift",
            "JSSourceScript.swift",
            "JSSourcesView.swift",
            "PluginModels.swift",
            "ZipExtractor.swift",
            "PluginService.swift",
            "PluginStoreView.swift",
            "PluginHostSupport.swift",
            "PluginWebViewHost.swift",
            "PluginAccountView.swift",
        ]:
            self.assertIn(f"{name} in Sources", pbx, name)
        self.assertNotIn("ITunesService.swift", pbx)
        self.assertIn("AudiusService.swift", pbx)
        self.assertIn("1.5.0 (9)", read("YueTune/Views/SettingsView.swift"))
        self.assertIn("YueTune/1.5.0 (iOS music player)", read("YueTune/Services/LyricsService.swift"))
        self.assertIn("YueTune/1.5.0", read("YueTune/Services/PluginService.swift"))
        self.assertIn("YueTune/1.5.0", read("YueTune/Services/JSSourceEngine.swift"))
        readme = read("README.md")
        self.assertIn("1.5.0", readme)
        self.assertIn("Build 9", readme)
        self.assertIn("自定义 JSON 接口", readme)
        self.assertIn("JS 音源脚本", readme)
        self.assertIn("插件源与插件", readme)
        self.assertIn("内置 Audius 免费曲源", readme)
        self.assertIn(".codaplugin", readme)
        self.assertIn("index.json", readme)

    def test_no_old_version_leftovers(self):
        for rel in [
            "project.yml",
            "README.md",
            "YueTune/Views/SettingsView.swift",
            "YueTune/Services/LyricsService.swift",
            "YueTune/Services/JSSourceEngine.swift",
            "YueTune/Services/PluginService.swift",
            "YueTune/Views/PluginStoreView.swift",
        ]:
            source = read(rel)
            self.assertNotIn("1.1.1", source, rel)
            self.assertNotIn("1.1.2", source, rel)
            self.assertNotIn("1.2.0", source, rel)
            self.assertNotIn("1.3.0", source, rel)
            self.assertNotIn("1.3.1", source, rel)
            self.assertNotIn("1.4.0", source, rel)
            self.assertNotIn("Build 8", source, rel)


# ---------------------------------------------------------------------------
# Python mirror of JS source header metadata / platform detection
# ---------------------------------------------------------------------------

JS_PLATFORMS = ["wy", "tx", "kg", "kw", "mg"]
JS_PLATFORM_RE = re.compile(r"(?m)(?:^|[,{\s])[\"']?(wy|tx|kg|kw|mg)[\"']?\s*:\s*\{")


def js_parse_metadata(code: str) -> dict:
    """Python mirror of JSScriptMetadata.parse(from:) in Models/JSSourceScript.swift."""
    meta = {"name": "", "description": "", "version": "", "author": "", "homepage": ""}
    lines = code.splitlines()[:120]
    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith("/*!"):
            line = line[3:]
        elif line.startswith("/**"):
            line = line[3:]
        elif line.startswith("/*"):
            line = line[2:]
        elif line.startswith("//"):
            line = line[2:]
        elif line.startswith("*"):
            line = line[1:]
        line = line.strip()
        if line.endswith("*/"):
            line = line[:-2].strip()
        if not line.startswith("@"):
            continue
        body = line[1:]
        parts = body.split(" ", 1)
        key = parts[0].lower()
        value = parts[1].strip() if len(parts) > 1 else ""
        if not value:
            continue
        if key == "name":
            if not meta["name"]:
                meta["name"] = value
        elif key in ("description", "desc"):
            if not meta["description"]:
                meta["description"] = value
        elif key == "version":
            if not meta["version"]:
                meta["version"] = value
        elif key in ("author", "authors"):
            if not meta["author"]:
                meta["author"] = value
        elif key in ("homepage", "repository", "repo", "url"):
            if not meta["homepage"]:
                meta["homepage"] = value
    return meta


def js_detect_platforms(code: str) -> list[str]:
    """Python mirror of JSSourceScript.detectPlatforms(in:)."""
    found = {m.group(1).lower() for m in JS_PLATFORM_RE.finditer(code)}
    ordered = [p for p in JS_PLATFORMS if p in found]
    extras = sorted(found - set(ordered))
    return ordered + extras


class JSSourceMetadataParserTests(unittest.TestCase):
    def test_header_metadata_parser_tokens_in_swift(self):
        model = read("YueTune/Models/JSSourceScript.swift")
        for token in [
            "struct JSScriptMetadata: Codable, Equatable",
            "static func parse(from code: String) -> JSScriptMetadata",
            "lines.prefix(120)",
            'line.hasPrefix("/*!")',
            'line.hasPrefix("/**")',
            'line.hasPrefix("//")',
            'line.hasPrefix("@")',
            'case "name"',
            'case "description", "desc"',
            'case "version"',
            'case "author", "authors"',
            'case "homepage", "repository", "repo", "url"',
        ]:
            self.assertIn(token, model, token)

    def test_metadata_parser_mirror_block_comment(self):
        code = """/*!
 * @name 测试音源
 * @description 一个用于测试的 LX 风格脚本
 * @version 1.2.3
 * @author 测试作者
 * @homepage https://example.com/source
 */
module.exports = {}
"""
        meta = js_parse_metadata(code)
        self.assertEqual(meta["name"], "测试音源")
        self.assertEqual(meta["description"], "一个用于测试的 LX 风格脚本")
        self.assertEqual(meta["version"], "1.2.3")
        self.assertEqual(meta["author"], "测试作者")
        self.assertEqual(meta["homepage"], "https://example.com/source")

    def test_metadata_parser_mirror_line_comments_and_repository_alias(self):
        code = """// @name LineSource
// @version 0.9.0
// @author Someone
// @repository https://github.com/example/repo
// @description Line description
const x = 1
"""
        meta = js_parse_metadata(code)
        self.assertEqual(meta["name"], "LineSource")
        self.assertEqual(meta["version"], "0.9.0")
        self.assertEqual(meta["author"], "Someone")
        self.assertEqual(meta["homepage"], "https://github.com/example/repo")
        self.assertEqual(meta["description"], "Line description")

    def test_metadata_parser_mirror_ignores_missing_and_keeps_first(self):
        code = "@name First\n@name Second\n@version 1.0\n"
        meta = js_parse_metadata(code)
        self.assertEqual(meta["name"], "First")
        self.assertEqual(meta["version"], "1.0")
        self.assertEqual(meta["description"], "")
        self.assertEqual(js_parse_metadata(""), {"name": "", "description": "", "version": "", "author": "", "homepage": ""})

    def test_platform_detection_mirror(self):
        code = """
send(EVENT_NAMES.inited, {
  status: true,
  sources: {
    'wy': { name: '网易云', actions: ['musicUrl'], qualitys: ['128k', '320k'] },
    tx: { name: 'QQ', actions: ['musicUrl'] },
    kg: { name: '酷狗' },
    kw: { name: '酷我' },
    mg: { name: '咪咕' }
  }
})
"""
        self.assertEqual(js_detect_platforms(code), ["wy", "tx", "kg", "kw", "mg"])
        self.assertEqual(js_detect_platforms("const sources = { 'tx': { name: 'x' } }"), ["tx"])
        self.assertEqual(js_detect_platforms("const nothing = {}"), [])
        model = read("YueTune/Models/JSSourceScript.swift")
        self.assertIn('static let knownPlatforms = ["wy", "tx", "kg", "kw", "mg"]', model)
        self.assertIn("static func detectPlatforms(in code: String) -> [String]", model)
        self.assertIn("(?m)(?:^|[,{\\\\s])[\\\"']?(wy|tx|kg|kw|mg)[\\\"']?\\\\s*:\\\\s*\\\\{", model)


class JSSourceEngineContractTests(unittest.TestCase):
    def setUp(self):
        self.engine = read("YueTune/Services/JSSourceEngine.swift")

    def test_engine_is_clean_room_javascriptcore(self):
        for token in [
            "import Foundation",
            "import JavaScriptCore",
            "import CryptoKit",
            "import Compression",
            "JSContext",
            "evaluateScript",
            "invokeMethod",
            "URLSession",
            "HTTPURLResponse",
            "Insecure.MD5",
            "session.dataTask",
        ]:
            self.assertIn(token, self.engine, token)
        self.assertNotIn("import WebKit", self.engine)
        self.assertNotIn("WKWebView", self.engine)
        self.assertNotIn("yuetune_repo", self.engine)

    def test_lx_global_api_surface(self):
        for token in [
            "globalThis.lx = lx",
            "EVENT_NAMES",
            "request: 'request'",
            "inited: 'inited'",
            "updateAlert: 'updateAlert'",
            "env: 'mobile'",
            "version: '2.6.0'",
            "currentScriptInfo",
            "on: function (eventName, handler)",
            "send: function (eventName, data)",
            "request: function (url, options, callback)",
            "globalThis.__ytSetScriptInfo",
            "globalThis.__ytInvokeRequest",
            "globalThis.__ytCompleteHttp",
            "__ytOnHandler",
            "__ytSend",
            "__ytLog",
        ]:
            self.assertIn(token, self.engine, token)

    def test_request_bridge_supports_method_headers_body_form_timeout(self):
        for token in [
            "options.method",
            "options.headers",
            "options.body",
            "options.form",
            "options.timeout",
            "request.httpMethod",
            "request.httpBody",
            "application/x-www-form-urlencoded",
            "\"statusCode\": http.statusCode",
            "\"statusMessage\"",
            "\"headers\"",
            "\"body\"",
            "cb(new Error(String(errMsg)), null, null)",
            "cb(null, resp, body",
        ]:
            self.assertIn(token, self.engine, token)

    def test_utils_crypto_buffer_zlib_timers_console(self):
        for token in [
            "cryptoApi",
            "md5: function (input)",
            "__ytMd5",
            "YTBuffer",
            "YTBuffer.from = function",
            "toString = function (encoding)",
            "base64",
            "hex",
            "zlibApi",
            "inflate: function",
            "deflate: function",
            "__ytZlibInflate",
            "__ytZlibDeflate",
            "globalThis.btoa",
            "globalThis.atob",
            "globalThis.setTimeout",
            "globalThis.clearTimeout",
            "__ytSetTimer",
            "__ytClearTimer",
            "globalThis.console",
            "console",
        ]:
            self.assertIn(token, self.engine, token)

    def test_runtime_logs_are_bounded(self):
        for token in [
            "private let maxLogs = 200",
            "func appendLog(level: String, message: String)",
            "logs.removeFirst(logs.count - maxLogs)",
            "func logsSnapshot() -> [String]",
            "logger",
            "func logs(for scriptID: UUID) -> [String]",
        ]:
            if token == "logger":
                continue
            self.assertIn(token, self.engine, token)

    def test_resolve_stream_url_async_signature_and_timeout(self):
        compact = re.sub(r"\s+", " ", self.engine)
        self.assertIn(
            "func resolveStreamURL( source: String, action: String, musicInfo: [String: Any], quality: String ) async throws -> URL",
            compact,
        )
        self.assertIn("func resolveStreamURL(\n        source: String,\n        action: String,\n        musicInfo: [String: Any],\n        quality: String\n    ) async throws -> URL", self.engine)
        self.assertIn("static let requestTimeout: TimeInterval = 15", self.engine)
        self.assertIn("JSSourceError.requestTimeout", self.engine)
        self.assertIn("DispatchQueue(label:", self.engine)
        self.assertIn("qos: .userInitiated", self.engine)

    def test_clean_error_messages(self):
        for token in [
            "case emptyScript",
            "case loadFailed(String)",
            "case initFailed(String)",
            "case noRequestHandler",
            "case unsupportedSource(String)",
            "case requestTimeout",
            "case scriptError(String)",
            "case emptyResult",
            "case invalidURL(String)",
            "脚本未注册 request 处理器",
            "脚本解析超时（15 秒）",
            "脚本返回的地址无效",
            "脚本加载失败",
            "初始化失败",
        ]:
            self.assertIn(token, self.engine, token)

    def test_init_and_request_handler_capture(self):
        for token in [
            "hasRequestHandler = true",
            "handleSend(eventName: String, dataJSON: String)",
            "guard eventName == \"inited\" else",
            "sources[\"sources\"]" if False else 'dict["sources"]',
            "qualitys",
            "actions",
            "finishInit(.success(JSSourceInitResult(sources: sourceOrder, message: nil)))",
            "脚本未调用 send(inited) 注册音源，也未注册 request 处理器",
            "func resolve(",
            "if !self.sourceConfigs.isEmpty && self.sourceConfigs[source] == nil",
            "self.hasRequestHandler",
        ]:
            self.assertIn(token, self.engine, token)

    def test_metadata_helper_and_thinking_about_raw_script_info(self):
        for token in [
            "static func parseMetadata(from code: String) -> JSScriptMetadata",
            '"rawScript": script.code',
            '"description": meta.description',
            '"homepage": meta.homepage',
            '"author": script.author',
            '"version": script.version',
        ]:
            self.assertIn(token, self.engine, token)

    def test_download_helper_for_url_import(self):
        for token in [
            "static func downloadScript(from urlString: String) async throws -> String",
            "URLSession.shared.data(for: request)",
            "HTTP \\(http.statusCode)",
            "YueTune/1.5.0",
        ]:
            self.assertIn(token, self.engine, token)


class JSSourceScriptStorageTests(unittest.TestCase):
    def setUp(self):
        self.model = read("YueTune/Models/JSSourceScript.swift")
        self.store = read("YueTune/Services/LibraryStore.swift")

    def test_model_fields_match_contract(self):
        for token in [
            "struct JSSourceScript: Identifiable, Codable, Hashable",
            "var id: UUID",
            "var name: String",
            "var version: String",
            "var author: String",
            "var sourceURL: String?",
            "var code: String",
            "var supportedSources: [String]",
            "var isEnabled: Bool",
            "var addedAt: Date",
            "enum JSSourceStatus: Equatable",
            "case notChecked",
            "case initializing",
            "case ready([String])",
            "case failed(String)",
            'return "就绪"',
            'return "加载失败"',
            "var platformTags: [String]",
        ]:
            self.assertIn(token, self.model, token)

    def test_script_body_saved_in_documents_js_sources_folder(self):
        for token in [
            'static let jsSourcesDefaultsKey = "yuetune.js.sources"',
            'static let activeJSSourceDefaultsKey = "yuetune.js.activeSourceID"',
            'static let jsSourcesFolderName = "js-sources"',
            'documents.appendingPathComponent(LibraryStore.jsSourcesFolderName, isDirectory: true)',
            'jsSourcesDirectory.appendingPathComponent("\\(id.uuidString).js")',
            "try? script.code.write(to: jsScriptFileURL(for: script.id), atomically: true, encoding: .utf8)",
            "String(contentsOf: bodyURL, encoding: .utf8)",
            "removeJSScriptBody",
        ]:
            self.assertIn(token, self.store, token)

    def test_metadata_only_in_userdefaults_body_kept_out(self):
        for token in [
            "private func persistJSSources()",
            "let metadataOnly = jsSources.map { script -> JSSourceScript in",
            'copy.code = ""',
            "UserDefaults.standard.set(data, forKey: LibraryStore.jsSourcesDefaultsKey)",
            "defaults.data(forKey: LibraryStore.jsSourcesDefaultsKey)",
        ]:
            self.assertIn(token, self.store, token)

    def test_library_store_management_api(self):
        for token in [
            "@Published var jsSources: [JSSourceScript]",
            "@Published var activeJSSourceID: UUID?",
            "@Published var jsSourceStatuses: [UUID: JSSourceStatus]",
            "func importJSSource(code: String, sourceURL: String? = nil) -> JSSourceScript?",
            "func verifyJSSource(_ id: UUID) async",
            "func activateJSSource(_ script: JSSourceScript)",
            "func deactivateJSSource()",
            "func toggleJSSourceActive(_ script: JSSourceScript)",
            "func setJSSourceEnabled(_ script: JSSourceScript, enabled: Bool)",
            "func deleteJSSource(_ script: JSSourceScript)",
            "func updateJSSource(_ script: JSSourceScript)",
            "var activeJSSource: JSSourceScript?",
            "var hasActiveJSSource: Bool",
            "func jsSourceStatus(for id: UUID) -> JSSourceStatus",
            "func jsSourceLogs(for id: UUID) -> [String]",
            "JSSourceEngine.shared.verify(script)",
            "JSSourceEngine.shared.invalidate(scriptID:",
            "JSSourceEngine.shared.setActiveScript(activeJSSource)",
        ]:
            self.assertIn(token, self.store, token)

    def test_import_replaces_duplicate_and_selects_active(self):
        for token in [
            "if let index = jsSources.firstIndex(where: {",
            "script.isEnabled = true",
            "jsSources.append(script)",
            "activeJSSourceID = script.id",
            "syncActiveJSSourceToEngine()",
        ]:
            self.assertIn(token, self.store, token)


class JSSourceImportUITests(unittest.TestCase):
    def setUp(self):
        self.view = read("YueTune/Views/JSSourcesView.swift")
        self.settings = read("YueTune/Views/SettingsView.swift")

    def test_settings_has_js_source_section_alongside_custom_json_sources(self):
        for token in [
            'Text("插件源与插件")',
            'Text("JS 音源脚本")',
            'Text("自定义 JSON 接口")',
            "JSSourcesView()",
            "ForEach(library.customSources)",
            "CustomSourceEditorView(existing: editingSource)",
        ]:
            self.assertIn(token, self.settings, token)
        plugin_idx = self.settings.index('Text("插件源与插件")')
        js_idx = self.settings.index('Text("JS 音源脚本")')
        custom_idx = self.settings.index('Text("自定义 JSON 接口")')
        self.assertLess(plugin_idx, js_idx)
        self.assertLess(js_idx, custom_idx)

    def test_list_row_shows_name_version_author_tags_and_status(self):
        for token in [
            "struct JSSourcesView: View",
            "ForEach(library.jsSources) { script in",
            "Text(script.name)",
            'Text("v\\(script.version)")',
            'Text("作者：\\(script.author)")',
            "ForEach(script.platformTags, id: \\.self) { tag in",
            "Text(tag.uppercased())",
            "Text(status.title)",
            "status.failureReason",
            'Image(systemName: "checkmark.circle.fill")',
            "library.activeJSSourceID == script.id && script.isEnabled",
        ]:
            self.assertIn(token, self.view, token)

    def test_three_import_methods_file_url_paste(self):
        source = self.view + self.settings
        for token in [
            "from-file" if False else '.fileImporter(',
            'UTType(filenameExtension: "js")',
            'Label("从文件导入", systemImage: "doc.badge.plus")',
            'Label("从 URL 下载导入", systemImage: "link")',
            'Label("粘贴脚本代码", systemImage: "square.and.pencil")',
            'Label("导入脚本", systemImage: "plus.circle.fill")',
            "handleFileImport",
            "startAccessingSecurityScopedResource()",
            "JSSourceURLImportSheet",
            "downloadAndImport()",
            "JSSourceEngine.downloadScript(from: link)",
            "JSSourcePasteSheet",
            "TextEditor(text: $presentation.jsPasteCode)",
            "pasteAndImport()",
        ]:
            self.assertIn(token, source, token)

    def test_detail_sheet_shows_info_logs_verify_toggle_delete(self):
        for token in [
            "struct JSSourceDetailView: View",
            "infoRow(\"名称\", script.name)",
            "infoRow(\"平台\", script.platformTags.isEmpty",
            'Section("运行日志")',
            "library.jsSourceLogs(for: scriptID)",
            'Label("验证初始化", systemImage: "checkmark.seal")',
            "Text(\"启用为当前 JS 音源\")",
            "library.activateJSSource(script)",
            "library.deactivateJSSource()",
            'Label("删除脚本", systemImage: "trash")',
            "library.deleteJSSource(script)",
            "showDeleteConfirm",
        ]:
            self.assertIn(token, self.view, token)

    def test_verifying_and_status_labels(self):
        for token in [
            "await library.verifyJSSource(",
            "library.jsSourceStatus(for:",
            "case .ready(let sources):",
            'sources.isEmpty ? "就绪" : "就绪 · \\(sources.joined(separator: " / "))"',
            'return "加载失败 · \\(reason)"',
        ]:
            self.assertIn(token, self.view, token)


class JSSourcePlaybackHookTests(unittest.TestCase):
    def setUp(self):
        self.player = read("YueTune/Services/AudioPlayerService.swift")
        self.search = read("YueTune/Views/SearchView.swift")
        self.router = read("YueTune/Services/MusicSourceService.swift")

    def test_search_badge_shows_active_js_source(self):
        for token in [
            "library.activeJSSource",
            'return "JS 音源 · \\(jsSource.name)"',
            "jsSource.isEnabled",
        ]:
            self.assertIn(token, self.search, token)

    def test_player_resolves_js_url_then_falls_back_to_direct_stream(self):
        for token in [
            "JSSourceEngine.shared.activeScriptSnapshot()",
            "activeScript.isEnabled",
            "JSSourceEngine.shared.resolveStreamURL(for: track)",
            "hasDirectStream",
            "playable.streamURL = url.absoluteString",
            "self.startPlayback(track: playable, autoplay: autoplay, startAt: startAt)",
            "self.startPlayback(track: track, autoplay: autoplay, startAt: startAt)",
            "self.player.pause()",
            "private func startPlayback(track: Track, autoplay: Bool, startAt: TimeInterval)",
            "!track.isLocal",
        ]:
            self.assertIn(token, self.player, token)

    def test_plugin_custom_and_optional_audius_sources(self):
        for token in [
            "PluginService.shared.search(pluginID:",
            "firstSearchablePluginID()",
            "AudiusService.shared.search(term: term, limit: limit)",
            "CustomSourceService.shared.search(term: term, apiURL: url, limit: limit)",
            "case .plugin",
            "case .audius",
            "case .custom",
        ]:
            self.assertIn(token, self.router, token)
        self.assertNotIn("ITunesService", self.router)
        self.assertNotIn("iTunes", self.router)

    def test_engine_has_track_musicinfo_and_convenience_resolver(self):
        engine = read("YueTune/Services/JSSourceEngine.swift")
        for token in [
            "func resolveStreamURL(for track: Track, preferredQuality: String = \"320k\") async -> Result<URL, Error>?",
            "static func musicInfo(for track: Track, platform: String?) -> [String: Any]",
            "\"songmid\": rawID",
            "\"hash\": rawID",
            "\"keyword\": keyword",
            "action: \"musicUrl\"",
        ]:
            self.assertIn(token, engine, token)
        track = read("YueTune/Models/Track.swift")
        for token in ["var sourcePlatform: String?", "var sourceID: String?"]:
            self.assertIn(token, track, token)


class JSSourceProjectRegistrationTests(unittest.TestCase):
    NEW_FILES = ["JSSourceScript.swift", "JSSourceEngine.swift", "JSSourcesView.swift"]

    def test_all_new_swift_files_registered_in_pbxproj(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        for name in self.NEW_FILES:
            self.assertTrue((SWIFT_DIR / ("Models/" + name)).is_file() or (SWIFT_DIR / ("Services/" + name)).is_file() or (SWIFT_DIR / ("Views/" + name)).is_file(), name)
            self.assertIn(f"{name} in Sources", pbx, name)
            self.assertIn(f"/* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name};", pbx, name)
            self.assertIn(f"/* {name} in Sources */ = {{isa = PBXBuildFile; fileRef =", pbx, name)
        services_line = [line for line in pbx.splitlines() if "/* Services */ = {isa = PBXGroup" in line][0]
        models_line = [line for line in pbx.splitlines() if "/* Models */ = {isa = PBXGroup" in line][0]
        views_line = [line for line in pbx.splitlines() if "/* Views */ = {isa = PBXGroup" in line][0]
        self.assertIn("JSSourceEngine.swift", services_line)
        self.assertIn("JSSourceScript.swift", models_line)
        self.assertIn("JSSourcesView.swift", views_line)

    def test_every_swift_file_is_registered(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        for path in swift_files():
            self.assertIn(f"{path.name} in Sources", pbx, path.name)

    def test_clean_room_js_engine_has_no_copied_or_forbidden_markers(self):
        patterns = [
            ("yuetune_repo", re.compile(r"yuetune_repo", re.IGNORECASE)),
            ("Coda", re.compile(r"(?<![A-Za-z])Coda(?![A-Za-z])")),
            ("caicai", re.compile(r"caicai", re.IGNORECASE)),
            ("EmberPlay", re.compile(r"emberplay", re.IGNORECASE)),
            ("NELLO", re.compile(r"nello", re.IGNORECASE)),
            ("Moein", re.compile(r"moein", re.IGNORECASE)),
            ("AGPL", re.compile(r"agpl", re.IGNORECASE)),
            ("WKWebView", re.compile(r"WKWebView")),
            ("WebKit", re.compile(r"WebKit")),
            ("github.com", re.compile(r"github\.com/")),
        ]
        for rel in ["YueTune/Services/JSSourceEngine.swift", "YueTune/Models/JSSourceScript.swift", "YueTune/Views/JSSourcesView.swift"]:
            source = read(rel)
            for label, pattern in patterns:
                self.assertIsNone(pattern.search(source), f"{rel} contains {label}")


class JSSourcePythonMirrorBehaviourTests(unittest.TestCase):
    def test_python_metadata_parser_handles_crlf_and_star_lines(self):
        code = "/*!\r\n * @name CRLF Source\r\n * @version 2.0.0\r\n * @author 作者甲\r\n */\r\nconst lx = globalThis.lx\r\n"
        meta = js_parse_metadata(code)
        self.assertEqual(meta["name"], "CRLF Source")
        self.assertEqual(meta["version"], "2.0.0")
        self.assertEqual(meta["author"], "作者甲")

    def test_python_platform_detection_orders_known_platforms(self):
        code = "sources: { mg: {}, kw: {}, 'tx': {} }"
        self.assertEqual(js_detect_platforms(code), ["tx", "kw", "mg"])

    def test_lx_event_names_contract_values(self):
        engine = read("YueTune/Services/JSSourceEngine.swift")
        event_block = engine[engine.index("EVENT_NAMES"): engine.index("version: '2.6.0'")]
        self.assertIn("request: 'request'", event_block)
        self.assertIn("inited: 'inited'", event_block)
        self.assertIn("updateAlert: 'updateAlert'", event_block)

# ---------------------------------------------------------------------------
# Python mirror of PluginModels / index.json decoding
# ---------------------------------------------------------------------------


def localized_resolve(value) -> str:
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, dict):
        for key in ["zh-Hans", "zh_CN", "zh", "zh-Hant", "en", "en-US"]:
            candidate = value.get(key)
            if isinstance(candidate, str) and candidate.strip():
                return candidate.strip()
        for key in sorted(value):
            candidate = value.get(key)
            if isinstance(candidate, str) and candidate.strip():
                return candidate.strip()
    return ""


def plugin_catalog_from_entry(entry: dict) -> dict:
    raw_name = entry.get("name")
    if isinstance(raw_name, (str, dict)):
        name_text = localized_resolve(raw_name)
    else:
        name_text = str(entry.get("id", ""))
    raw_description = entry.get("description")
    description_text = localized_resolve(raw_description) if isinstance(raw_description, (str, dict)) else ""
    raw_author = entry.get("author")
    if isinstance(raw_author, str):
        author = raw_author
    elif isinstance(raw_author, dict):
        author = localized_resolve(raw_author)
    else:
        author = "未知作者"
    return {
        "id": entry.get("id", ""),
        "name": name_text,
        "version": entry.get("version", "0.0.0"),
        "description": description_text,
        "author": author,
        "url": entry.get("url", ""),
        "sha256": entry.get("sha256"),
        "channel": entry.get("channel"),
        "tag": entry.get("tag"),
    }


def decode_plugin_index(payload: dict) -> dict:
    name = localized_resolve(payload.get("name")) if isinstance(payload.get("name"), (str, dict)) else ""
    raw_plugins = payload.get("plugins")
    plugins = []
    if isinstance(raw_plugins, list):
        for entry in raw_plugins:
            if isinstance(entry, dict):
                plugins.append(plugin_catalog_from_entry(entry))
    return {"name": name, "plugins": plugins}


def zip_entry_name_is_safe(name: str) -> bool:
    if not isinstance(name, str):
        return False
    trimmed = name.strip()
    if not trimmed:
        return False
    if trimmed.startswith("/") or trimmed.startswith("\\"):
        return False
    if "\\" in trimmed or "\x00" in trimmed:
        return False
    if len(trimmed) >= 2 and trimmed[0].isalpha() and trimmed[1] == ":":
        return False
    if ".." in trimmed.split("/"):
        return False
    return True


def sha256_matches(expected: str, actual_hex: str) -> bool:
    normalized = (expected or "").strip().lower()
    if not normalized:
        return True
    return normalized == actual_hex.strip().lower()


def build_plugin_zip(compression: int) -> bytes:
    import io
    import json
    import zipfile

    buffer = io.BytesIO()
    manifest = {
        "id": "aloha-channels",
        "name": {"zh-Hans": "映匣", "en": "Yingxia"},
        "version": "2.3.4",
        "author": "Aloha",
        "description": {"zh-Hans": "测试插件", "en": "Sample plugin"},
        "main": "index.js",
        "host": ">=0.1.0",
        "permissions": ["net", "storage"],
    }
    with zipfile.ZipFile(buffer, "w", compression=compression) as archive:
        archive.writestr("plugin.json", json.dumps(manifest, ensure_ascii=False))
        archive.writestr("index.js", "module.exports.activate = function (coda) { coda.sources.register({ id: 'demo' }); };\n")
    return buffer.getvalue()


class PluginModelsContractTests(unittest.TestCase):
    def setUp(self):
        self.model = read("YueTune/Models/PluginModels.swift")

    def test_model_types_and_fields(self):
        for token in [
            "struct LocalizedText: Codable, Hashable",
            "init(from decoder: Decoder) throws",
            "singleValueContainer()",
            '"zh-Hans"',
            "var resolved: String",
            "struct PluginCatalogItem: Identifiable, Codable, Hashable",
            "var id: String",
            "var name: LocalizedText",
            "var version: String",
            "var description: LocalizedText",
            "var author: String",
            "var url: String",
            "var sha256: String?",
            "var channel: String?",
            "var tag: String?",
            "struct PluginStoreIndex: Codable, Hashable",
            "struct PluginRepository: Identifiable, Codable, Hashable",
            "var id: UUID",
            "var addedAt: Date",
            "var lastUpdated: Date?",
            "var plugins: [PluginCatalogItem]",
            "struct PluginManifest: Codable, Hashable",
            "var main: String",
            "var host: String?",
            "var permissions: [String]",
            "struct InstalledPlugin: Identifiable, Codable, Hashable",
            "var mainFile: String",
            "var sourceURL: String?",
            "var repositoryURL: String?",
            "var isEnabled: Bool",
            "var installedAt: Date",
            "var entryPaths: [String]",
            "enum PluginStatus: Equatable",
            "case notChecked",
            "case verifying",
            "case ready(exportKeys: [String], sources: [String])",
            "case failed(String)",
            "struct PluginVerifyResult: Equatable",
        ]:
            self.assertIn(token, self.model, token)

    def test_localized_text_resolution_mirror(self):
        self.assertEqual(localized_resolve("映匣"), "映匣")
        self.assertEqual(localized_resolve({"zh-Hans": "映匣", "en": "Yingxia"}), "映匣")
        self.assertEqual(localized_resolve({"en": "Yingxia"}), "Yingxia")
        self.assertEqual(localized_resolve({"ja": "サンプル"}), "サンプル")
        self.assertEqual(localized_resolve({}), "")
        self.assertEqual(localized_resolve({"zh-Hans": "  ", "en": "Fallback"}), "Fallback")

    def test_index_json_decoding_mirror_plain_and_localized(self):
        import json

        payload = {
            "name": {"zh-Hans": "测试插件源", "en": "Test Store"},
            "plugins": [
                {
                    "id": "aloha-channels",
                    "name": "映匣",
                    "version": "2.3.4",
                    "description": "说明文字",
                    "author": "Aloha",
                    "url": "https://example.com/plugins/aloha-channels.codaplugin",
                    "sha256": "cbcd6f70",
                    "channel": "stable",
                    "tag": "正式版",
                },
                {
                    "id": "localized-plugin",
                    "name": {"zh-Hans": "本地化插件", "en": "Localized"},
                    "version": "1.0.0",
                    "description": {"zh-Hans": "中文说明", "en": "English description"},
                    "author": "Tester",
                    "url": "https://example.com/plugins/localized.codaplugin",
                },
            ],
        }
        decoded = decode_plugin_index(json.loads(json.dumps(payload, ensure_ascii=False)))
        self.assertEqual(decoded["name"], "测试插件源")
        self.assertEqual(len(decoded["plugins"]), 2)
        self.assertEqual(decoded["plugins"][0]["name"], "映匣")
        self.assertEqual(decoded["plugins"][0]["tag"], "正式版")
        self.assertEqual(decoded["plugins"][0]["sha256"], "cbcd6f70")
        self.assertEqual(decoded["plugins"][1]["name"], "本地化插件")
        self.assertEqual(decoded["plugins"][1]["description"], "中文说明")
        self.assertIsNone(decoded["plugins"][1]["sha256"])
        self.assertEqual(decode_plugin_index({})["plugins"], [])


class ZipExtractorContractTests(unittest.TestCase):
    def setUp(self):
        self.source = read("YueTune/Services/ZipExtractor.swift")

    def test_zip_parser_tokens_and_clean_room(self):
        for token in [
            "enum ZipExtractor",
            "import Compression",
            "import CryptoKit",
            "static let eocdSignature: UInt32 = 0x06054b50",
            "static let centralDirectorySignature: UInt32 = 0x02014b50",
            "static let localFileHeaderSignature: UInt32 = 0x04034b50",
            "COMPRESSION_ZLIB",
            "compression_decode_buffer",
            "case 0:",
            "case 8:",
            "unsupportedCompression",
            "pathTraversal",
            "symbolicLinkNotAllowed",
            "isValidEntryName",
            'component == ".."',
            'name.hasPrefix("/")',
            r'name.contains("\\")',
            "standardizedFileURL",
            "symbolicLinkNotAllowed",
            "static func extractEntries(from data: Data) throws -> [ZipEntry]",
            "static func extract(from data: Data, to destination: URL) throws -> [String]",
            "SHA256.hash(data: data)",
            "static func verifySHA256(data: Data, expected: String) throws",
            "sha256Mismatch",
            "crc32",
            "0xEDB88320",
            "maxEntrySize = 64 * 1024 * 1024",
        ]:
            self.assertIn(token, self.source, token)
        self.assertNotIn("import WebKit", self.source)
        self.assertNotIn("WKWebView", self.source)

    def test_stored_and_deflate_zip_roundtrip_mirror(self):
        import hashlib
        import io
        import zipfile

        for compression, expected_method in [
            (zipfile.ZIP_STORED, zipfile.ZIP_STORED),
            (zipfile.ZIP_DEFLATED, zipfile.ZIP_DEFLATED),
        ]:
            payload = build_plugin_zip(compression)
            self.assertEqual(payload[:4], b"PK\x03\x04")
            self.assertIn(b"PK\x01\x02", payload)
            self.assertIn(b"PK\x05\x06", payload)
            with zipfile.ZipFile(io.BytesIO(payload)) as archive:
                infos = archive.infolist()
                self.assertEqual([info.filename for info in infos], ["plugin.json", "index.js"])
                self.assertTrue(all(info.compress_type == expected_method for info in infos))
                self.assertIn(b"module.exports.activate", archive.read("index.js"))
            digest = hashlib.sha256(payload).hexdigest()
            self.assertTrue(sha256_matches(digest, digest))
            self.assertTrue(sha256_matches(digest.upper(), digest))
            self.assertFalse(sha256_matches("0" * 64, digest))

    def test_path_traversal_rejection_mirror(self):
        bad_names = [
            "../evil.js",
            "..",
            "/etc/passwd",
            "/plugin.json",
            "a/../../b.js",
            "a\\..\\b.js",
            "..\\evil.js",
            "C:/evil.js",
            "plugin.json\x00.js",
            "",
            "   ",
        ]
        for name in bad_names:
            self.assertFalse(zip_entry_name_is_safe(name), repr(name))
        for name in ["plugin.json", "index.js", "assets/icon.png", "js/./main.js"]:
            self.assertTrue(zip_entry_name_is_safe(name), name)
        self.assertIn("ZipExtractError.pathTraversal(entry.name)", self.source)


class PluginServiceContractTests(unittest.TestCase):
    def setUp(self):
        self.service = read("YueTune/Services/PluginService.swift")

    def test_service_persistence_and_install_contract(self):
        for token in [
            "enum PluginError: LocalizedError",
            "final class PluginService",
            'static let repositoriesDefaultsKey = "yuetune.plugins.repositories"',
            'static let installedDefaultsKey = "yuetune.plugins.installed"',
            'static let pluginsFolderName = "plugins"',
            'static let userAgent = "YueTune/1.5.0"',
            "var pluginsDirectory: URL",
            "func pluginDirectory(for id: String) -> URL",
            "func loadRepositories() -> [PluginRepository]",
            "func saveRepositories(",
            "func loadInstalledPlugins() -> [InstalledPlugin]",
            "func saveInstalledPlugins(",
            "func fetchRepository(from urlString: String) async throws -> PluginRepository",
            "static func decodeRepository(data: Data, url: String, baseURL: URL?) throws -> PluginRepository",
            "func refreshRepository(_ repository: PluginRepository) async throws -> PluginRepository",
            "func installPlugin(_ item: PluginCatalogItem, repositoryURL: String? = nil) async throws -> InstalledPlugin",
            "func importPlugin(from fileURL: URL, repositoryURL: String? = nil) async throws -> InstalledPlugin",
            "func setEnabled(_ plugin: InstalledPlugin, enabled: Bool) -> InstalledPlugin?",
            "func uninstallPlugin(_ plugin: InstalledPlugin)",
            "func verifyPlugin(_ plugin: InstalledPlugin) async -> PluginVerifyResult",
            "func pluginLogs(for id: String) -> [String]",
            "func invalidateRuntime(for id: String)",
            "ZipExtractor.verifySHA256(data: data, expected: expected)",
            "try ZipExtractor.extract(from: data, to: tempDirectory)",
            "PluginManifest.parse(data: manifestData)",
            "isSafePluginID",
            "isZipData",
            "installDirectScriptSync",
            "installZipPackageSync",
        ]:
            self.assertIn(token, self.service, token)

    def test_plugin_runtime_bridges_and_shims(self):
        for token in [
            "final class PluginRuntime",
            "import JavaScriptCore",
            "JSContext",
            "context.evaluateScript",
            "URLSession",
            "HTTPURLResponse",
            "__ytPHost",
            "__ytPAsyncStart",
            "__ytPAsyncComplete",
            "__ytPCapDone",
            "__ytPLog",
            "__ytPSetTimer",
            "__ytPClearTimer",
            "__ytPReadFile",
            "__ytInvokeCapability",
            "__ytDescribeSources",
            "globalThis.fetch",
            "globalThis.console",
            "globalThis.module = { exports: {} }",
            "globalThis.exports = globalThis.module.exports",
            "globalThis.setTimeout",
            "globalThis.clearTimeout",
            "globalThis.btoa",
            "globalThis.atob",
            "globalThis.lx = lx",
            "globalThis.__ytRunActivate",
            "globalThis.__ytPluginInfo",
            "module.exports.activate",
            "mod.activate(globalThis.coda)",
            "globalThis.require",
            "sourcesApi.error",
            "register: function (registration)",
            "codec: codecApi",
            "crypto: cryptoApi",
            "storage: storageApi",
            "secrets: secretsApi",
            "files: filesApi",
            "ui: uiApi",
            "static let maxLogs = 200",
            "func logsSnapshot() -> [String]",
            "func verify() async -> PluginVerifyResult",
            "验证通过：导出",
            "脚本未导出 activate，也未注册 lx 处理器",
        ]:
            self.assertIn(token, self.service, token)
        self.assertNotIn("import WebKit", self.service)
        self.assertNotIn("WKWebView", self.service)

    def test_plugin_manifest_and_installed_folder_contract(self):
        self.assertIn("pluginsFolderName", self.service)
        self.assertIn("appendingPathComponent(PluginService.pluginsFolderName, isDirectory: true)", self.service)
        self.assertIn("plugin.json", self.service)
        self.assertIn("entryPaths", self.service)
        self.assertIn("actualSHA256", self.service)
        self.assertIn("pluginDirectory(for: finalID)", self.service)


class PluginStoreViewContractTests(unittest.TestCase):
    def setUp(self):
        self.view = read("YueTune/Views/PluginStoreView.swift")
        self.settings = read("YueTune/Views/SettingsView.swift")

    def test_settings_plugin_section_is_first_then_js_and_custom_json_and_audius(self):
        self.assertIn('Text("插件源与插件")', self.settings)
        self.assertIn("PluginStoreView()", self.settings)
        plugin_idx = self.settings.index('Text("插件源与插件")')
        js_idx = self.settings.index('Text("JS 音源脚本")')
        custom_idx = self.settings.index('Text("自定义 JSON 接口")')
        audius_idx = self.settings.index('Text("内置 Audius 免费曲源")')
        lyrics_idx = self.settings.index('Section("歌词")')
        self.assertLess(plugin_idx, js_idx)
        self.assertLess(js_idx, custom_idx)
        self.assertLess(custom_idx, audius_idx)
        self.assertLess(audius_idx, lyrics_idx)
        self.assertIn("JSSourcesView()", self.settings)
        self.assertIn("library.setAudiusEnabled($0)", self.settings)

    def test_repository_list_and_add_sheet(self):
        for token in [
            "struct PluginStoreView: View",
            'subheader("已订阅插件源")',
            'subheader("已安装插件")',
            "final class PluginStoreModel: ObservableObject",
            'Label("添加插件源", systemImage: "plus.circle.fill")',
            "struct AddPluginRepositorySheet: View",
            'TextField("https://.../index.json", text: $urlText)',
            'TextField("可选，留空使用索引里的名称", text: $nameText)',
            "index.json 地址",
            "插件源名称",
            "model.addRepository(url: url, name: nameText)",
            'Image(systemName: "arrow.clockwise")',
            ".swipeActions(edge: .trailing",
            "model.deleteRepository(repository)",
            "model.refresh(repository)",
            "repositoryRow(",
        ]:
            self.assertIn(token, self.view, token)

    def test_catalog_browser_shows_fields_tag_pill_and_install_states(self):
        for token in [
            "struct PluginRepositoryDetailView: View",
            "catalogRow(",
            "Text(item.name.resolved)",
            'Text("v\\(item.version)")',
            "item.author",
            "item.tag",
            "Capsule()",
            "item.description.resolved",
            "item.channel",
            "enum PluginInstallAction: Equatable",
            'return "安装"',
            'return "更新"',
            'return "已安装"',
            '"安装中…"',
            '"更新中…"',
            "ProgressView()",
            "model.installAction(for: item)",
            "model.install(item, repository: repository)",
            ".alert(",
            "Text(errorMessage)",
            "showError = true",
        ]:
            self.assertIn(token, self.view, token)

    def test_installed_list_detail_verify_logs_uninstall(self):
        for token in [
            "installedRow(",
            "Toggle(",
            "model.setEnabled(plugin, enabled: newValue)",
            "struct PluginDetailView: View",
            "plugin.json 权限",
            "SHA256",
            "plugin.sha256",
            'Label("验证加载", systemImage: "checkmark.seal")',
            "await model.verify(plugin)",
            "logs = model.logs(for: plugin)",
            "model.logs(for: plugin)",
            'Section("运行日志")',
            "model.status(for: plugin)",
            'Label("卸载插件", systemImage: "trash")',
            "showUninstallConfirm",
            "model.uninstall(plugin)",
        ]:
            self.assertIn(token, self.view, token)

    def test_file_importer_accepts_codaplugin_and_zip(self):
        source = self.view + self.settings + self.service_all()
        for token in [
            ".fileImporter(",
            'UTType(filenameExtension: "codaplugin")',
            "types.append(.zip)",
            "allowedContentTypes: activeImportTypes",
            "PluginStoreView.pluginFileTypes",
            'Label("从文件导入 .codaplugin / .zip", systemImage: "doc.badge.plus")',
            "handleFileImport",
            "model.importFile(url)",
            "startAccessingSecurityScopedResource",
        ]:
            self.assertIn(token, source, token)

    def service_all(self) -> str:
        return read("YueTune/Services/PluginService.swift")


class PluginProjectRegistrationTests(unittest.TestCase):
    NEW_FILES = ["PluginModels.swift", "ZipExtractor.swift", "PluginService.swift", "PluginStoreView.swift"]

    def test_all_new_plugin_files_registered_in_pbxproj(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        for name in self.NEW_FILES:
            self.assertIn(f"{name} in Sources", pbx, name)
            self.assertIn(
                f"/* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name};",
                pbx,
                name,
            )
            self.assertIn(f"/* {name} in Sources */ = {{isa = PBXBuildFile; fileRef =", pbx, name)
        models_line = [line for line in pbx.splitlines() if "/* Models */ = {isa = PBXGroup" in line][0]
        services_line = [line for line in pbx.splitlines() if "/* Services */ = {isa = PBXGroup" in line][0]
        views_line = [line for line in pbx.splitlines() if "/* Views */ = {isa = PBXGroup" in line][0]
        self.assertIn("PluginModels.swift", models_line)
        self.assertIn("ZipExtractor.swift", services_line)
        self.assertIn("PluginService.swift", services_line)
        self.assertIn("PluginStoreView.swift", views_line)

    def test_every_swift_file_is_registered(self):
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        for path in swift_files():
            self.assertIn(f"{path.name} in Sources", pbx, path.name)

    def test_plugin_files_are_clean_room(self):
        patterns = [
            ("yuetune_repo", re.compile(r"yuetune_repo", re.IGNORECASE)),
            ("Coda", re.compile(r"(?<![A-Za-z])Coda(?![A-Za-z])")),
            ("caicai", re.compile(r"caicai", re.IGNORECASE)),
            ("EmberPlay", re.compile(r"emberplay", re.IGNORECASE)),
            ("NELLO", re.compile(r"nello", re.IGNORECASE)),
            ("Moein", re.compile(r"moein", re.IGNORECASE)),
            ("AGPL", re.compile(r"agpl", re.IGNORECASE)),
            ("WKWebView", re.compile(r"WKWebView")),
            ("WebKit", re.compile(r"WebKit")),
            ("github.com", re.compile(r"github\.com/")),
        ]
        for rel in [
            "YueTune/Models/PluginModels.swift",
            "YueTune/Services/ZipExtractor.swift",
            "YueTune/Services/PluginService.swift",
            "YueTune/Views/PluginStoreView.swift",
        ]:
            source = read(rel)
            for label, pattern in patterns:
                self.assertIsNone(pattern.search(source), f"{rel} contains {label}")


def swift_brace_span(source: str, marker: str) -> tuple[int, int]:
    """Return (open_brace_index, matching_close_brace_index) for `marker {`.

    Skips string literals and comments so braces inside them do not confuse
    the matcher. Raises AssertionError when the marker or braces are missing.
    """
    start = source.index(marker)
    open_index = source.index("{", start)
    depth = 0
    i = open_index
    in_string = False
    in_line_comment = False
    in_block_comment = False
    while i < len(source):
        ch = source[i]
        nxt = source[i + 1] if i + 1 < len(source) else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
        elif in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 1
        elif in_string:
            if ch == "\\":
                i += 1
            elif ch == '"':
                in_string = False
        else:
            if ch == "/" and nxt == "/":
                in_line_comment = True
                i += 1
            elif ch == "/" and nxt == "*":
                in_block_comment = True
                i += 1
            elif ch == '"':
                in_string = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return open_index, i
        i += 1
    raise AssertionError(f"unbalanced braces after {marker!r}")


class SettingsPresentationRegressionTests(unittest.TestCase):
    """Regression for 1.3.1:「+ 添加插件源」tapping did nothing because `.sheet`
    and `.fileImporter` modifiers were attached inside `Form` `Section` rows.
    iOS silently drops presentations configured inside row content, so every
    sheet / file importer must live at the outer `Form` container in
    `SettingsView` and the embedded section views may only mutate shared
    presentation state."""

    def setUp(self):
        self.settings = read("YueTune/Views/SettingsView.swift")
        self.plugin = read("YueTune/Views/PluginStoreView.swift")
        self.js = read("YueTune/Views/JSSourcesView.swift")

    def test_settings_has_no_sheet_or_file_importer_inside_form_sections(self):
        open_index, close_index = swift_brace_span(self.settings, "Form {")
        form_body = self.settings[open_index:close_index + 1]
        self.assertNotIn(".sheet(", form_body)
        self.assertNotIn(".fileImporter(", form_body)
        self.assertNotIn(".sheet(", self.settings[open_index:self.settings.index("Section")])

    def test_settings_presents_exactly_one_sheet_item_and_one_file_importer(self):
        code_only = strip_swift_noise(self.settings)
        self.assertEqual(code_only.count(".sheet("), 1)
        self.assertEqual(code_only.count(".fileImporter("), 1)
        self.assertIn(".sheet(item: $presentation.sheet)", code_only)
        self.assertIn("allowedContentTypes: activeImportTypes", code_only)
        _, close_index = swift_brace_span(self.settings, "Form {")
        outer_container = self.settings[close_index:]
        self.assertIn(".sheet(item: $presentation.sheet)", outer_container)
        self.assertIn(".fileImporter(", outer_container)

    def test_embedded_section_views_never_own_sheets_or_file_importers(self):
        for rel, source in [
            ("YueTune/Views/PluginStoreView.swift", self.plugin),
            ("YueTune/Views/JSSourcesView.swift", self.js),
        ]:
            self.assertNotIn(".sheet(", source, rel)
            self.assertNotIn(".fileImporter(", source, rel)
            self.assertIn("SettingsPresentation", source, rel)

    def test_settings_owns_model_and_presentation_for_sections(self):
        self.assertIn("@StateObject private var presentation = SettingsPresentation()", self.settings)
        self.assertIn("@StateObject private var pluginModel = PluginStoreModel()", self.settings)
        self.assertIn(".environmentObject(presentation)", self.settings)
        self.assertIn(".environmentObject(pluginModel)", self.settings)
        self.assertIn("PluginStoreView.handleFileImport(result, model: pluginModel, presentation: presentation)", self.settings)
        self.assertIn("JSSourcesView.handleFileImport(result, library: library, presentation: presentation)", self.settings)

    def test_plugin_section_buttons_set_shared_presentation_state(self):
        for token in [
            "presentation.sheet = .addPluginRepository",
            "presentation.presentPluginFileImporter()",
            "presentation.sheet = .pluginRepository(repository)",
            "presentation.sheet = .pluginDetail(plugin)",
        ]:
            self.assertIn(token, self.plugin, token)
        # the old buried state and modifiers are gone
        self.assertNotIn("showAddSheet = true", self.plugin)
        self.assertNotIn("showFileImporter = true", self.plugin)

    def test_js_section_buttons_set_shared_presentation_state(self):
        for token in [
            "presentation.presentJSFileImporter()",
            "presentation.sheet = .jsURLImport",
            "presentation.sheet = .jsPasteEditor",
            "presentation.sheet = .jsSourceDetail(script)",
            "struct JSSourceURLImportSheet: View",
            "struct JSSourcePasteSheet: View",
        ]:
            self.assertIn(token, self.js, token)
        self.assertNotIn("showURLImport = true", self.js)
        self.assertNotIn("showFileImporter = true", self.js)


class PluginHostRuntimeContractTests(unittest.TestCase):
    def setUp(self):
        self.service = read("YueTune/Services/PluginService.swift")
        self.support = read("YueTune/Services/PluginHostSupport.swift")
        self.web = read("YueTune/Services/PluginWebViewHost.swift")
        self.models = read("YueTune/Models/PluginModels.swift")
        self.account = read("YueTune/Views/PluginAccountView.swift")

    def test_prelude_exposes_full_clean_room_host_api(self):
        for token in [
            "net: netApi",
            "fetch: function (url, init)",
            "upload: function (url, init)",
            "makeHeaders",
            "getSetCookie",
            "arrayBuffer",
            "bytes: function",
            "text: function",
            "json: function",
            "codec: codecApi",
            "codecApi",
            "utf8:",
            "hex:",
            "base64:",
            "concat: function",
            "crypto: cryptoApi",
            "cryptoApi",
            "hmacSha1",
            "hmacSha256",
            "randomBytes",
            "uuid: function",
            "aes: {",
            "storage: storageApi",
            "storageApi",
            "secrets: secretsApi",
            "secretsApi",
            "legacy: function",
            "files: filesApi",
            "filesApi",
            "describe: function",
            "ui: uiApi",
            "uiApi",
            "openPage: function",
            "openWebSession: function",
            "page.evaluate",
            "page.runScript",
            "page.cookies",
            "page.show",
            "page.hide",
            "page.load",
            "page.close",
            "sources: sourcesApi",
            "register: function (registration)",
            "error: function (code, message, details)",
            "__ytInvokeCapability",
            "__ytDescribeSources",
        ]:
            self.assertIn(token, self.service, token)

    def test_swift_host_support_implements_storage_secrets_crypto_http_files(self):
        for token in [
            "PluginKeyValueStore",
            "PluginSecretStore",
            "SecItemCopyMatching",
            "SecItemUpdate",
            "deleteAll(pluginID:",
            "PluginCrypto",
            "Insecure.MD5",
            "Insecure.SHA1",
            "SHA256.hash",
            "HMAC<SHA256>",
            "kCCAlgorithmAES",
            "kCCOptionPKCS7Padding",
            "kCCOptionECBMode",
            "PluginCookieJar",
            "PluginHTTPDelegate",
            "willPerformHTTPRedirection",
            "splitSetCookieHeader",
            "PluginFileHandleStore",
            "audioExtensions",
        ]:
            self.assertIn(token, self.support, token)
        for token in ["httpShouldSetCookies = false", "httpCookieStorage = nil", "PluginService.userAgent", "redirect", "manual", "setCookies"]:
            self.assertIn(token, self.service, token)

    def test_plugin_service_routes_search_playback_lyrics_discover_and_auth(self):
        for token in [
            "func activePlugins() -> [InstalledPlugin]",
            "func searchSources() async -> [PluginSearchSource]",
            "func search(pluginID: String, query: String, limit: Int = 25) async throws -> [Track]",
            "func resolveStreamURL(pluginID: String, track: Track) async throws -> URL?",
            "func resolveAudioSource(",
            "func resolveWithResolverPlugins(track: Track) async -> URL?",
            "func fetchLyrics(pluginID: String, track: Track) async -> String?",
            "func discoverShelves() async -> [PluginDiscoverShelf]",
            "func createQr(pluginID: String) async throws -> PluginQrChallenge",
            "func checkLogin(pluginID: String, key: String) async throws -> PluginLoginCheck",
            "func sendSmsCode(pluginID: String, phone: String, countryCode: String) async throws -> Int",
            "func smsLogin(pluginID: String, phone: String, countryCode: String, code: String) async throws -> PluginLoginResult",
            "func webLogin(pluginID: String) async throws -> PluginLoginResult",
            "func logout(pluginID: String) async",
            "host.credentials",
            "qualityOptions",
            "getAudioSource",
            "getToplists",
            "getHomeFeed",
            "getToplistPreview",
            "getPlaylistDetail",
            "restoreSession",
            "__ytInvokeCapability",
            "__ytPCapDone",
            "__ytPAsyncStart",
            "__ytPAsyncComplete",
            "isAuthRequired",
        ]:
            self.assertIn(token, self.service, token)

    def test_webview_host_bridges_open_page_and_web_sign_in(self):
        for token in [
            "import WebKit",
            "WKWebView",
            "WKScriptMessageHandler",
            "WKWebsiteDataStore.nonPersistent",
            "httpCookieStore.getAllCookies",
            "codaFetch",
            "ytPageFetch",
            "__ytBridgeResolve",
            "callAsyncJavaScript",
            "openPage(",
            "openWebSession(",
            "finishCookieName",
            "handleDone",
            "PluginWebSession",
        ]:
            self.assertIn(token, self.web, token)

    def test_account_ui_has_qr_sms_web_login_and_logout(self):
        for token in [
            "struct PluginAccountSection",
            'Section("账号登录")',
            "CIQRCodeGenerator",
            "qrCodeImage",
            "startQrLogin",
            "startQrPolling",
            "checkLogin",
            "cancelQr",
            "sendSmsCode",
            "smsLogin",
            "startWebLogin",
            "退出登录",
            "短信登录",
            "扫码登录",
            "打开网页登录",
            "刷新二维码",
            "PluginAccountModel",
        ]:
            self.assertIn(token, self.account, token)
        plugin_view = read("YueTune/Views/PluginStoreView.swift")
        self.assertIn("PluginAccountSection(pluginID: pluginID)", plugin_view)

    def test_search_view_lists_plugins_and_surfaces_exact_errors(self):
        search = read("YueTune/Views/SearchView.swift")
        for token in [
            "@State private var pluginSources: [PluginSearchSource] = []",
            "sourceSelector",
            "library.activePluginID",
            "library.selectPluginSource",
            "PluginService.shared.searchSources()",
            "pluginID: pluginID",
            "readableError",
            "请到「设置 → 插件详情 → 账号登录」完成登录",
            "播放解析",
            "ForEach(searchablePlugins)",
        ]:
            self.assertIn(token, search, token)
        router = read("YueTune/Services/MusicSourceService.swift")
        for token in ["pluginID: String? = nil", "PluginService.shared.search(pluginID:"]:
            self.assertIn(token, router, token)
        library = read("YueTune/Services/LibraryStore.swift")
        for token in ["@Published var activePluginID: String?", "yuetune.plugins.activeSourceID", "func selectPluginSource(", "func clearPluginSource()"]:
            self.assertIn(token, library, token)

    def test_player_resolves_plugin_streams_and_plugin_lyrics(self):
        player = read("YueTune/Services/AudioPlayerService.swift")
        for token in [
            "if !track.isLocal, let pluginID = track.sourcePluginID, !pluginID.isEmpty",
            "PluginService.shared.resolveStreamURL(pluginID: pluginID, track: track)",
            "PluginService.shared.resolveWithResolverPlugins(track: track)",
            "self.failPlayback(message: failureMessage)",
            "private func failPlayback(message: String? = nil)",
            "PluginService.shared.fetchLyrics(pluginID: pluginID, track: track)",
            "readablePluginError",
        ]:
            self.assertIn(token, player, token)

    def test_discover_view_appends_plugin_shelves(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        for token in [
            "@State private var pluginShelves: [MusicShelf] = []",
            "PluginService.shared.discoverShelves()",
            "private func loadPluginShelves() async",
            "ForEach(pluginShelves)",
            ".pluginStoreDidChange",
            "let audiusOn = library.audiusEnabled",
        ]:
            self.assertIn(token, discover, token)

    def test_track_model_and_mapper_carry_plugin_metadata(self):
        track = read("YueTune/Models/Track.swift")
        for token in ["var sourcePluginID: String?", "var sourceItemJSON: String?", "sourcePluginID: String? = nil", "sourceItemJSON: String? = nil"]:
            self.assertIn(token, track, token)
        for token in ["enum PluginTrackMapper", "static func qualityRank", "static func lyricsText(fromJSON json: String) -> String?", "convertWordTimed", "static func shelves(", "itemDictionary(for track: Track"]:
            self.assertIn(token, read("YueTune/Services/PluginService.swift"), token)

    def test_new_plugin_files_are_clean_room(self):
        patterns = [
            ("yuetune_repo", re.compile(r"yuetune_repo", re.IGNORECASE)),
            ("Coda", re.compile(r"(?<![A-Za-z])Coda(?![A-Za-z])")),
            ("caicai", re.compile(r"caicai", re.IGNORECASE)),
            ("EmberPlay", re.compile(r"emberplay", re.IGNORECASE)),
            ("NELLO", re.compile(r"nello", re.IGNORECASE)),
            ("Moein", re.compile(r"moein", re.IGNORECASE)),
            ("AGPL", re.compile(r"agpl", re.IGNORECASE)),
        ]
        for rel in [
            "YueTune/Services/PluginHostSupport.swift",
            "YueTune/Services/PluginWebViewHost.swift",
            "YueTune/Services/PluginService.swift",
            "YueTune/Views/PluginAccountView.swift",
        ]:
            source = read(rel)
            for label, pattern in patterns:
                self.assertIsNone(pattern.search(source), f"{rel} contains {label}")

    def test_plugin_models_new_types(self):
        for token in [
            "struct PluginCapabilityInfo",
            "struct PluginSourceSummary",
            "struct PluginHostError",
            "struct PluginAudioSource",
            "struct PluginQrChallenge",
            "struct PluginLoginCheck",
            "struct PluginLoginResult",
            "struct PluginAccountState",
            "struct PluginDiscoverShelf",
            "struct PluginSearchSource",
            "static let pluginStoreDidChange",
            "static let pluginAccountDidChange",
        ]:
            self.assertIn(token, self.models, token)


# ---------------------------------------------------------------------------
# Python mirror of AudiusService clean quality filter (kept in sync with
# YueTune/Services/AudiusService.swift)
# ---------------------------------------------------------------------------

NOISY_KEYWORDS = [
    "remix", "mashup", "slowed", "reverb", "nightcore", "sped up",
    "bootleg", "flip", "vip edit", "dj mix", "dj set", "nonstop",
    "club mix", "best remixes", "megamix", "type beat", "karaoke",
    "cover", "8d audio", "bass boosted", "live set", "podcast",
    "freestyle", "demo", "leak", "teaser", "snippet",
]


def is_clean_text(text: str) -> bool:
    lower = (text or "").lower()
    if not lower:
        return True
    for keyword in NOISY_KEYWORDS:
        escaped = re.escape(keyword)
        if re.search(rf"(?<![a-z0-9]){escaped}(?![a-z0-9])", lower):
            return False
    return True


def is_clean_track(track: dict) -> bool:
    duration = track.get("duration")
    if duration is not None and 0 < duration < 60:
        return False
    return is_clean_text(track.get("title") or "")


def is_clean_item(item: dict) -> bool:
    duration = item.get("duration")
    if duration is not None and 0 < duration < 60:
        return False
    if not is_clean_text(item.get("title") or ""):
        return False
    if not is_clean_text(item.get("genre") or ""):
        return False
    tags = item.get("tags") or []
    if isinstance(tags, str):
        tags = [part.strip() for part in tags.split(",") if part.strip()]
    return all(is_clean_text(tag) for tag in tags)


def filter_clean_tracks(tracks: list[dict]) -> list[dict]:
    return dedupe_tracks([track for track in tracks if is_clean_track(track)])


class AudiusCleanFilterTests(unittest.TestCase):
    def setUp(self):
        self.audius = read("YueTune/Services/AudiusService.swift")

    def test_filter_helpers_exist_in_swift(self):
        for token in [
            "static let noisyKeywords: [String]",
            "static let minimumCleanDuration: Double = 60",
            "static func isCleanText(_ text: String) -> Bool",
            "static func isCleanItem(_ item: AudiusTrack) -> Bool",
            "static func isCleanTrack(_ track: Track) -> Bool",
            "static func filterCleanTracks(_ tracks: [Track]) -> [Track]",
            "filterCleanTracks(playable).deduplicated()",
            "decoded.data\n            .filter { AudiusService.isCleanItem($0) }",
            "let genre: String?",
            "let tags: AudiusTags?",
            "struct AudiusTags: Decodable",
            "NSRegularExpression.escapedPattern(for: keyword)",
        ]:
            self.assertIn(token, self.audius, token)
        for keyword in NOISY_KEYWORDS:
            self.assertIn(f'"{keyword}"', self.audius, keyword)

    def test_noisy_keyword_filter_mirror(self):
        for noisy in [
            "Song (Remix)", "MASHUP 2024", "slowed + reverb", "Nightcore version",
            "sped up", "Bootleg edit", "flip mix", "VIP EDIT", "DJ Mix vol 2",
            "dj set live", "Nonstop hits", "Club Mix", "Best Remixes", "MegaMix",
            "Type Beat 2024", "Karaoke version", "Cover of Something", "8D Audio",
            "Bass Boosted", "Live Set", "Podcast ep 1", "Freestyle session",
            "Demo track", "Leak", "Teaser", "Snippet",
        ]:
            self.assertFalse(is_clean_text(noisy), noisy)
        # Whole-word boundaries keep real songs like "Demons" / "Discover" alive
        for clean in ["Demons", "Discover", "Peaceful Piano", "Night Drive", "Hello", "情歌"]:
            self.assertTrue(is_clean_text(clean), clean)

    def test_short_clips_dropped_and_long_tracks_kept(self):
        tracks = [
            {"id": "short", "title": "Short Clip", "artist": "A", "duration": 30.0},
            {"id": "edge", "title": "Exactly One Minute", "artist": "B", "duration": 60.0},
            {"id": "long", "title": "Long Mix", "artist": "C", "duration": 3086.0},
            {"id": "remix", "title": "Song (Remix)", "artist": "D", "duration": 200.0},
            {"id": "dup1", "title": "Hello", "artist": "E", "duration": 180.0},
            {"id": "dup2", "title": " hello ", "artist": "e", "duration": 180.0},
        ]
        result = filter_clean_tracks(tracks)
        self.assertEqual([t["id"] for t in result], ["edge", "long", "dup1"])
        self.assertTrue(is_clean_item({"title": "Song", "duration": 61, "genre": "Pop", "tags": ["chill"]}))
        self.assertFalse(is_clean_item({"title": "Song", "duration": 61, "genre": "Remix", "tags": []}))
        self.assertFalse(is_clean_item({"title": "Song", "duration": 61, "genre": "Pop", "tags": ["nightcore"]}))
        self.assertFalse(is_clean_item({"title": "Song", "duration": 45, "genre": "Pop", "tags": []}))
        self.assertTrue(is_clean_item({"title": "Demons", "duration": 61, "genre": "Rock", "tags": ["rock"]}))


class PluginShellV150Tests(unittest.TestCase):
    def test_itunes_removed_everywhere_in_app(self):
        self.assertFalse((ROOT / "YueTune" / "Services" / "ITunesService.swift").exists())
        for rel in [
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Views/DiscoverView.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/SettingsView.swift",
            "YueTune/Services/LibraryStore.swift",
            "YueTune/Services/AudioPlayerService.swift",
            "README.md",
        ]:
            source = read(rel)
            self.assertNotIn("iTunes", source, rel)
            self.assertNotIn("itunes.apple.com", source, rel)
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        self.assertNotIn("ITunesService.swift", pbx)
        self.assertIn("AudiusService.swift in Sources", pbx)

    def test_audius_defaults_off_and_pure_empty_shell(self):
        lib = read("YueTune/Services/LibraryStore.swift")
        self.assertIn("@Published var audiusEnabled: Bool = false", lib)
        self.assertIn("audiusEnabled = snapshot.audiusEnabled ?? false", lib)
        self.assertIn("audiusEnabled: audiusEnabled", lib)
        self.assertIn("func setAudiusEnabled(_ enabled: Bool)", lib)
        self.assertIn("func selectAudiusSource()", lib)
        search = read("YueTune/Views/SearchView.swift")
        self.assertIn("尚未添加音乐插件", search)
        self.assertIn("去添加插件源", search)
        self.assertIn("if library.audiusEnabled", search)
        self.assertIn("library.selectAudiusSource()", search)
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("尚未添加音乐插件", discover)
        self.assertIn("添加插件源并安装插件后即可浏览推荐与听歌", discover)
        self.assertIn("去添加插件源", discover)
        self.assertIn("let audiusOn = library.audiusEnabled", discover)
        self.assertIn("if audiusOn,", discover)
        gate_idx = discover.index("let audiusOn = library.audiusEnabled")
        gate_block = discover[gate_idx:gate_idx + 450]
        self.assertIn("MusicSourceService.audiusDiscover(", gate_block)

    def test_settings_optional_audius_toggle_below_plugin_and_js(self):
        settings = read("YueTune/Views/SettingsView.swift")
        self.assertIn('Text("插件源与插件")', settings)
        self.assertIn('Text("JS 音源脚本")', settings)
        self.assertIn('Text("自定义 JSON 接口")', settings)
        self.assertIn('Text("内置 Audius 免费曲源")', settings)
        self.assertIn("library.setAudiusEnabled($0)", settings)
        plugin_idx = settings.index('Text("插件源与插件")')
        js_idx = settings.index('Text("JS 音源脚本")')
        custom_idx = settings.index('Text("自定义 JSON 接口")')
        audius_idx = settings.index('Text("内置 Audius 免费曲源")')
        lyrics_idx = settings.index('Section("歌词")')
        self.assertLess(plugin_idx, js_idx)
        self.assertLess(js_idx, custom_idx)
        self.assertLess(custom_idx, audius_idx)
        self.assertLess(audius_idx, lyrics_idx)
        self.assertNotIn("MusicSourceOption.builtInOptions", settings)
        self.assertNotIn("selectBuiltInSource", settings)
        self.assertIn('Text("1.5.0 (9)")', settings)

    def test_discover_and_search_never_call_removed_builtin_sources(self):
        for rel in ["YueTune/Views/DiscoverView.swift", "YueTune/Views/SearchView.swift"]:
            source = read(rel)
            for banned in [
                "AudiusService",
                "ITunesService",
                "iTunes",
                "MusicSourceService.discover(",
                "automaticSearch",
            ]:
                self.assertNotIn(banned, source, f"{rel} still references {banned}")
        router = read("YueTune/Services/MusicSourceService.swift")
        self.assertNotIn("ITunesService", router)
        self.assertNotIn("iTunes", router)
        self.assertIn("PluginService.shared.search(pluginID:", router)
        self.assertIn("firstSearchablePluginID()", router)
        self.assertIn("CustomSourceService.shared.search(term: term, apiURL: url, limit: limit)", router)
        self.assertIn("AudiusService.shared.search(term: term, limit: limit)", router)
        player = read("YueTune/Services/AudioPlayerService.swift")
        self.assertNotIn("Audius", player)
        self.assertNotIn("iTunes", player)
        for token in [
            "PluginService.shared.resolveStreamURL(pluginID: pluginID, track: track)",
            "PluginService.shared.resolveWithResolverPlugins(track: track)",
            "JSSourceEngine.shared.resolveStreamURL(for: track)",
            "没有可用的播放来源，请先添加音乐插件",
            "LyricsService.fetchLyrics(for: track)",
        ]:
            self.assertIn(token, player, token)
        plugin_lyrics = player.index("PluginService.shared.fetchLyrics(pluginID: pluginID, track: track)")
        fallback_lyrics = player.index("LyricsService.fetchLyrics(for: track)")
        self.assertLess(plugin_lyrics, fallback_lyrics)

    def test_clean_empty_states_with_add_plugin_source_button(self):
        for rel in ["YueTune/Views/DiscoverView.swift", "YueTune/Views/SearchView.swift"]:
            source = read(rel)
            self.assertIn("尚未添加音乐插件", source, rel)
            self.assertIn("去添加插件源", source, rel)
            self.assertIn("music.note", source, rel)
            self.assertIn("@State private var showSettings = false", source, rel)
            self.assertIn("showSettings = true", source, rel)
            self.assertIn("SettingsView()", source, rel)

    def test_search_defaults_to_first_searchable_plugin(self):
        search = read("YueTune/Views/SearchView.swift")
        for token in [
            "private var activeSearchPlugin: PluginSearchSource?",
            "library.activePluginID == nil",
            "let first = searchable.first",
            "library.selectPluginSource(first.id)",
            "ForEach(searchablePlugins)",
            "library.selectPluginSource(plugin.id)",
        ]:
            self.assertIn(token, search, token)
        service = read("YueTune/Services/PluginService.swift")
        self.assertIn("func firstSearchablePluginID() async -> String?", service)
        self.assertIn("sources.first(where: { $0.canSearch })?.id", service)

    def test_plugin_search_home_charts_playback_and_login_host_bridge_intact(self):
        service = read("YueTune/Services/PluginService.swift")
        for token in [
            "search@1.searchSongs",
            "playback.audio@1",
            "getAudioSource",
            "coda.home@1",
            "getHomeFeed",
            "coda.charts@1",
            "getToplists",
            "getToplistPreview",
            "auth@1",
            "createQr",
            "checkLogin",
            "sendSmsCode",
            "smsLogin",
            "webLogin",
            "openWebSession",
            "fetchLyrics",
        ]:
            self.assertIn(token, service, token)
        account = read("YueTune/Views/PluginAccountView.swift")
        for token in ["扫码登录", "短信登录", "打开网页登录", "退出登录"]:
            self.assertIn(token, account, token)
        web = read("YueTune/Services/PluginWebViewHost.swift")
        for token in ["openPage(", "openWebSession(", "codaFetch", "finishCookieName"]:
            self.assertIn(token, web, token)



if __name__ == "__main__":
    unittest.main()
