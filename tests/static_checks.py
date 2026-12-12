#!/usr/bin/env python3
"""Offline static contract checks for NOCTRA iOS; no network or dependencies."""
from pathlib import Path
import plistlib, re, sys
root=Path(__file__).resolve().parents[1]
swift='\n'.join(p.read_text() for p in (root/'NOCTRA').glob('*.swift'))
project=(root/'NOCTRA.xcodeproj/project.pbxproj').read_text()
checks={
 'native SwiftUI entry': '@main' in swift and 'import SwiftUI' in swift,
 'AVFoundation and AVKit player': 'import AVKit' in swift and 'AVPlayerViewController' in swift,
 'PlaybackSupport imports AVKit for controller': 'import AVKit' in (root/'NOCTRA/PlaybackSupport.swift').read_text(),
 'Emby media type maps without Swift keyword collision': 'var mediaType: String?' in swift and 'case mediaType = "Type"' in swift and 'var Type:' not in swift,
 'resume seek awaits AVPlayer async API': 'await candidate.seek(to:' in swift,
 'SwiftUI labels and catch bindings avoid compiler collisions': 'LabeledContent("播放器",value:' in swift and 'catch let caught{self.error=caught.localizedDescription}' in swift,
 'Keychain token storage': 'kSecClassGenericPassword' in swift and 'NOCTRA.Emby.Token' in swift,
 'no password in persisted server model': 'struct ServerProfile: Codable' in swift and 'var password' not in swift.split('struct ServerProfile: Codable',1)[1].split('}',1)[0],
 'no automatic connect modal': not re.search(r'(?:sheet|fullScreenCover)\([^\n]*\)\s*\{\s*ServersView\(', swift) and 'fullScreenCover(isPresented:$showingOnboarding)' in swift,
 'independent server page': 'struct ServersView' in swift and 'TabView' in swift,
 'first-run onboarding can be dismissed and replayed': 'onboardingSixPagesDone' in swift and 'OnboardingView { onboardingDone=true }' in swift and '重看引导页' in swift and 'LaunchExperienceView' not in swift,
 'reduce motion respected': 'accessibilityReduceMotion' in swift,
 'Emby PlaybackInfo': 'Items/\\(item.Id)/PlaybackInfo' in swift,
 'resume shelf and progress': 'Items/Resume' in swift and 'endpointSuffix="Progress"' in swift and 'endpointSuffix="Start"' in swift,
 'ATS does not enable arbitrary HTTP': 'NSAllowsArbitraryLoads' in (root/'NOCTRA/Info.plist').read_text() and '<false/>' in (root/'NOCTRA/Info.plist').read_text() and 'NSAllowsLocalNetworking' in (root/'NOCTRA/Info.plist').read_text(),
 'background audio capability for PiP playback': '<key>UIBackgroundModes</key>' in (root/'NOCTRA/Info.plist').read_text() and '<string>audio</string>' in (root/'NOCTRA/Info.plist').read_text(),
 'AVPlayer failure triggers one transcode retry': 'failedToPlayToEndTimeNotification' in swift and 'retryTranscode(reason:' in swift and 'didRetryTranscode' in swift,
 'HDR/MKV limits explained': 'MKV' in swift and 'Dolby Vision' in swift,
 'all production files have build references': all(x in project for x in ['NOCTRA.swift in Sources','PlaybackSupport.swift in Sources','NativeViews.swift in Sources']),
 'XCTest target and test source are in project': 'product-type.bundle.unit-test' in project and 'PlaybackNegotiationTests.swift' in project and 'XCTest.framework' in project,
 'poster images use authenticated native loader': 'AsyncImage' not in (root/'NOCTRA/NOCTRA.swift').read_text() and 'AsyncImage' not in (root/'NOCTRA/NativeViews.swift').read_text() and 'struct AuthenticatedPoster' in swift and 'X-Emby-Authorization' in swift,
 'Emby library fallback populates the home shelf': 'if latestItems.isEmpty' in swift and 'let views=try await libraries()' in swift and 'libraryItems(library.Id,start:0)' in swift,
 'home can refresh and reload when server changes': '.refreshable { await store.loadHome() }' in swift and '.task(id:store.active?.id)' in swift,
 'TMDB credit is based on actual Emby provider IDs': 'var ProviderIds: [String:String]?' in swift and 'var hasTMDBMetadata: Bool' in swift and '影片資訊來源' in swift and 'TheMovieDB' in swift,
 'home requests TMDB provider identifiers': 'ProviderIds' in swift and 'Fields":fields' in swift,
 'no GPL media payloads': not any(root.rglob('*.so')) and not any(root.rglob('*.dylib')),
}
onboarding=(root/'NOCTRA/OnboardingView.swift').read_text()
checks.update({
 'six separate onboarding scenes': all('struct OBPage'+str(i)+':' in onboarding for i in range(1,7)),
 'onboarding has per-page five-second timer and last-page stop': '.task(id: TimerID(' in onboarding and '5_000_000_000' in onboarding and 'timerID.page < 5' in onboarding,
 'onboarding entry button is temporarily disabled': '.disabled(isTransitioning)' in onboarding and 'transitioning = true' in onboarding,
 'Discover is integrated into root tabs': 'case 0: DiscoverDashboardView()' in (root/'NOCTRA/NOCTRA.swift').read_text(),
 'Discover defines all eight editable modules': all(re.search(r'\b'+name+r'\s*=\s*"'+value+r'"', (root/'NOCTRA/DiscoverView.swift').read_text()) for name,value in [('hero','hero'),('continueWatching','continue'),('ranked','ranked'),('filmScenes','scenes'),('animation','animation'),('shortcuts','shortcuts'),('topTen','top10'),('providers','providers')]),
 'onboarding uses local-only artwork': 'Image("demo-poster-' in onboarding and not any(x in onboarding for x in ['URLSession','AsyncImage','api_key','URLRequest']),
 'twelve bundled poster images are nonempty': all((root/f'NOCTRA/Assets.xcassets/demo-poster-{i:02}.imageset/poster.jpg').stat().st_size>10000 for i in range(1,13)),
 'onboarding source and assets are target members': 'OnboardingView.swift in Sources' in project and 'PBXResourcesBuildPhase' in project and 'Assets.xcassets in Resources' in project and 'DemoPosterCredits.json in Resources' in project,
 'all Discover API requests use Chinese locale': 'URLQueryItem(name: "language", value: "zh-CN")' in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'Discover section headers link to three-column all-results screen': 'DDiscoverSeeAllView(title: title, items: items, embyItems: embyItems)' in (root/'NOCTRA/DiscoverView.swift').read_text() and 'GridItem(.flexible(), spacing: 10), count: 3' in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'Discover uses pull-to-refresh and bottom-only layout editor': '.refreshable {' in (root/'NOCTRA/DiscoverView.swift').read_text() and 'Label("編輯發現頁布局", systemImage: "slider.horizontal.3")' in (root/'NOCTRA/DiscoverView.swift').read_text() and '.overlay(alignment: .topTrailing)' not in (root/'NOCTRA/DiscoverView.swift').read_text() and '.overlay(alignment: .topLeading)' not in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'Hero fades into white page background': '.white.opacity(0.82)' in (root/'NOCTRA/DiscoverView.swift').read_text() and '.frame(height: 132)' in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'TMDB metadata body has uniform horizontal inset': '.padding(.horizontal, 16)' in (root/'NOCTRA/DiscoverView.swift').read_text() and 'frame(maxWidth: .infinity, alignment: .leading)' in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'TMDB See All list includes exact dates': 'var exactDate: String { releaseDate.isEmpty ? firstAirDate : releaseDate }' in (root/'NOCTRA/DiscoverView.swift').read_text() and 'Text(item.exactDate.isEmpty ? "日期未公布" : item.exactDate)' in (root/'NOCTRA/DiscoverView.swift').read_text(),
 'deployment target remains iOS16': 'IPHONEOS_DEPLOYMENT_TARGET = 16.0;' in project and '.topBarTrailing' not in swift and '.scrollBounceBehavior' not in onboarding,
})
failed=[name for name,ok in checks.items() if not ok]
for name,ok in checks.items(): print(('PASS' if ok else 'FAIL')+' '+name)
# project file braces sanity, respecting comments and string quotes approximately
stripped=re.sub(r'/\\*.*?\\*/|//[^\\n]*','',project,flags=re.S)
if stripped.count('{') != stripped.count('}'):
 print('FAIL project brace balance');failed.append('project brace balance')
else: print('PASS project brace balance')
if failed: sys.exit(1)
