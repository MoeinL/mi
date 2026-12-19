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
        self.assertIn('MARKETING_VERSION: "1.1.2"', text)
        self.assertIn('CURRENT_PROJECT_VERSION: "4"', text)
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
        "Models/Track.swift",
        "Services/AudioPlayerService.swift",
        "Services/ArtworkLoader.swift",
        "Services/AudiusService.swift",
        "Services/CustomSourceService.swift",
        "Services/ITunesService.swift",
        "Services/LRCParser.swift",
        "Services/LibraryStore.swift",
        "Services/LyricsService.swift",
        "Services/MusicSourceService.swift",
        "Utils/Formatters.swift",
        "Views/Components.swift",
        "Views/DiscoverView.swift",
        "Views/LibraryView.swift",
        "Views/LyricsView.swift",
        "Views/MiniPlayerBar.swift",
        "Views/NowPlayingView.swift",
        "Views/RootView.swift",
        "Views/SearchView.swift",
        "Views/SettingsView.swift",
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
    def test_public_music_source(self):
        source = read("YueTune/Services/ITunesService.swift")
        self.assertIn("https://itunes.apple.com/search", source)
        self.assertIn("media", source)
        self.assertIn("entity", source)
        self.assertIn("previewUrl", source)

    def test_custom_source_support(self):
        source = read("YueTune/Services/CustomSourceService.swift")
        self.assertIn("{query}", source)
        self.assertIn("stream_url", source)
        self.assertIn("artwork_url", source)
        self.assertIn("results", source)

    def test_discover_chips_and_shelves(self):
        source = read("YueTune/Views/DiscoverView.swift")
        for chip in ["流行", "华语", "欧美", "日语", "纯音乐", "摇滚"]:
            self.assertIn(chip, source)
        self.assertIn("最近播放", source)
        self.assertIn("每日精选", source)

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
        for token in ["自定义音乐源", "音乐源", "MusicSourceOption.builtInOptions", "sourceOption", "自动获取同步歌词", "清除播放缓存与最近播放", "YueTune", "1.1.2 (4)"]:
            self.assertIn(token, source)

    def test_source_picker_persistence(self):
        lib = read("YueTune/Services/LibraryStore.swift")
        self.assertIn("@Published var sourceOption: MusicSourceOption = .automatic", lib)
        self.assertIn("snapshot.sourceOption ?? .automatic", lib)
        self.assertIn("sourceOption: sourceOption", lib)
        picker = read("YueTune/Services/MusicSourceService.swift")
        for token in ["enum MusicSourceOption", "case automatic", "case itunes", "case custom", "默认完整曲源", "iTunes 试听", "自定义源"]:
            self.assertIn(token, picker)

    def test_source_routing_uses_selected_option(self):
        router = read("YueTune/Services/MusicSourceService.swift")
        for token in [
            "static func search(",
            "option: MusicSourceOption",
            "customSource: CustomMusicSource?",
            "ITunesService.shared.search",
            "CustomSourceService.shared.search",
            "AudiusService.shared.search",
            "automaticSearch",
        ]:
            self.assertIn(token, router)
        for rel in ["YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            view = read(rel)
            self.assertIn("MusicSourceService.search(", view, f"{rel} should route through MusicSourceService")
            self.assertIn("library.sourceOption", view, f"{rel} should pass the selected source")
        # Discover shelves always use the clean iTunes catalog through MusicSourceService
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("MusicSourceService.discover(", discover)
        self.assertNotIn("MusicSourceService.search(", discover)
        # direct iTunes calls should only live inside the router/services
        for rel in ["YueTune/Views/DiscoverView.swift", "YueTune/Views/SearchView.swift", "YueTune/Views/LibraryView.swift"]:
            self.assertNotIn("ITunesService.shared.search", read(rel), f"{rel} still bypasses the source picker")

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
        self.assertIn("MARKETING_VERSION = 1.1.2;", pbx)
        self.assertIn("CURRENT_PROJECT_VERSION = 4;", pbx)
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
        self.assertIn("1.1.2", readme)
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
            "YueTune/Services/ITunesService.swift",
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Views/SearchView.swift",
        ]:
            self.assertIn(".deduplicated()", read(rel), f"{rel} must deduplicate results")

    def test_discover_and_recents_dedup(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("MusicSourceService.discover(", discover)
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

    def test_no_duration_filter_drops_long_audius_tracks(self):
        audius = read("YueTune/Services/AudiusService.swift")
        for forbidden in [
            "duration > 12",
            "duration > 15",
            "duration <",
            "duration <=",
            "720",
            "900",
            "1200",
            "durationFilter",
        ]:
            self.assertNotIn(forbidden, audius)
        # duration is mapped straight through from the API response
        self.assertIn("duration: item.duration.map { Double($0) }", audius)
        # playability filtering only rejects explicitly gone streams, never long audio
        self.assertIn("[403, 404, 410]", audius)
        for rel in [
            "YueTune/Services/MusicSourceService.swift",
            "YueTune/Services/ITunesService.swift",
            "YueTune/Views/SearchView.swift",
            "YueTune/Views/DiscoverView.swift",
        ]:
            source = read(rel)
            for forbidden in ["duration >", "duration <", "1200", "900"]:
                self.assertNotIn(forbidden, source, f"{rel} should not filter by duration")


class DiscoverCleanShelfTests(unittest.TestCase):
    def test_discover_uses_clean_itunes_shelves(self):
        discover = read("YueTune/Views/DiscoverView.swift")
        self.assertIn("MusicSourceService.discover(", discover)
        self.assertNotIn("MusicSourceService.search(", discover)
        self.assertNotIn("library.sourceOption", discover)
        router = read("YueTune/Services/MusicSourceService.swift")
        self.assertIn("static func discover(", router)
        start = router.index("static func discover(")
        block = router[start:start + 320]
        self.assertIn("ITunesService.shared.search(term: term, limit: limit)", block)
        self.assertIn(".deduplicated()", block)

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
            "func selectBuiltInSource(_ option: MusicSourceOption)",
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

    def test_builtin_sources_and_custom_list_ui(self):
        for token in [
            '"默认完整曲源 · Audius"',
            '"iTunes 试听"',
            "static let builtInOptions: [MusicSourceOption] = [.automatic, .itunes]",
        ]:
            self.assertIn(token, self.router)
        for token in [
            "ForEach(MusicSourceOption.builtInOptions)",
            'Text("自定义音乐源")',
            "ForEach(library.customSources)",
            ".swipeActions(edge: .trailing",
            "Menu {",
            "selectCustomSource(source)",
            "deleteCustomSource(source)",
            'Label("添加音乐源", systemImage: "plus.circle.fill")',
            "sheet(isPresented: $showSourceEditor)",
            "CustomSourceEditorView(existing: editingSource)",
            'Text("名称")',
            'Text("接口地址")',
            'TextField("https://example.com/api/search?q={query}", text: $urlTemplate)',
        ]:
            self.assertIn(token, self.settings)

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


class Version112ContractTests(unittest.TestCase):
    def test_version_bumped_everywhere(self):
        self.assertIn('MARKETING_VERSION: "1.1.2"', read("project.yml"))
        self.assertIn('CURRENT_PROJECT_VERSION: "4"', read("project.yml"))
        pbx = read("NOCTRA.xcodeproj/project.pbxproj")
        self.assertEqual(pbx.count("MARKETING_VERSION = 1.1.2;"), 2)
        self.assertEqual(pbx.count("CURRENT_PROJECT_VERSION = 4;"), 2)
        self.assertIn("CustomMusicSource.swift in Sources", pbx)
        self.assertIn("1.1.2 (4)", read("YueTune/Views/SettingsView.swift"))
        self.assertIn("YueTune/1.1.2 (iOS music player)", read("YueTune/Services/LyricsService.swift"))
        readme = read("README.md")
        self.assertIn("1.1.2", readme)
        self.assertIn("Build 4", readme)
        self.assertIn("自定义音乐源", readme)

    def test_no_old_version_leftovers(self):
        for rel in ["project.yml", "README.md", "YueTune/Views/SettingsView.swift", "YueTune/Services/LyricsService.swift"]:
            source = read(rel)
            self.assertNotIn("1.1.1", source, rel)

if __name__ == "__main__":
    unittest.main()
