# Kulcs-dependenciák: VidCore, torrent-preview, QLArchives

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

Ez a három a legjobban újrahasznosítható, aktív projekt a mappában.

---

# 1. `VidCore.framework` — a videó motor

## 1.1 ⚠️ FONTOS: ez NEM előre buildelt framework

`/Users/janosorcsik/Developer/quicklook/VidCore.framework` egy **forrás git repository**,
nem lefordított `.framework` bundle. A `.framework` suffix a **GitHub repo nevének** része
(`https://github.com/ptaru/VidCore.framework`), a `git clone` szó szerint reprodukálta.

```
$ file VidCore.framework                 →  directory
$ ls VidCore.framework/Versions          →  No such file or directory
```

Nincs `Versions/`, `Headers/`, Mach-O bináris, `Info.plist`, `Modules/VidCore.swiftmodule/`.

⚠️ **Finder/OS veszély:** macOS minden `.framework`-re végződő könyvtárat **bundle package**-nek
tekint. A Finder opaque „package"-ként mutatja; egyes toolok (`xcodebuild` workspace
resolution, `rsync`, backup toolok, code signing scannerek) félreértelmezhetik.

## 1.2 Repo adatok

| | |
|---|---|
| origin | `https://github.com/ptaru/VidCore.framework` |
| branch | `main` |
| HEAD | `6003d5f` — 2026-02-12 12:13:07 +0000 |
| HEAD msg | *„Harden close-path cleanup and fix zero-copy packet lifetime"* |
| méret | 1.5 MB |
| submodule | nincs |
| **licenc** | **GNU LGPL v2.1** (458 sor) — konzisztens a statikusan linkelt FFmpeg/libass-szal |

## 1.3 Fa

```
VidCore.framework/
├── LICENSE                       (LGPL v2.1)
├── README.md                     (21.5 KB)
├── Scripts/build-ffmpeg.sh       (~635 sor)
├── VidCore.xcodeproj/
├── VidCore/
│   ├── VidCore.h                 (umbrella header)
│   ├── VidCore.swift             (üres stub)
│   ├── VidCore.docc/VidCore.md
│   ├── Buffers/         Buffers.swift, PacketQueue.swift
│   ├── Decoding/        FFmpegDecoder.{h,mm}, MediaDecoder.swift + 7 extension,
│   │                    SampleBufferBuilder.swift
│   ├── Demuxing/        FFmpegBridge.h, FFmpegDemuxer.{h,mm}
│   ├── Playback/        MediaPlayer.swift + 5 extension, MediaPlayerError.swift,
│   │                    PlaybackClock.swift, PlaybackState.swift,
│   │                    PlaybackWorker.swift, DisplayLink.swift
│   ├── Rendering/
│   │   ├── Audio/       AudioEngineRenderer.swift, AudioRendering.swift,
│   │   │                SystemAudioRenderer.swift
│   │   └── Video/       AVSystemVideoRenderer.swift, FrameRefWrapper.{h,mm},
│   │                    PixelFormatConverter.{h,mm}, VideoRendererTarget.swift
│   ├── Subtitles/       ASSSubtitlePipeline.swift, LibASSRenderer.{h,mm}
│   ├── SwiftUI/         VidPlayer.swift, SubtitleView.swift, VidPlayerDebugOverlay.swift
│   └── Types/           VideoInfo.swift, VideoFrame.swift, DecodedFrame.swift,
│                        SubtitleFrame.swift, AudioTrackInfo.swift, SubtitleTrackInfo.swift
└── VidCoreTests/                 (8 XCTest fájl)
```

## 1.4 Mit linkel

Tíz **statikus** archívum, mind `$(PROJECT_DIR)/Frameworks/FFmpeg/lib` alatt:

```
libavcodec.a  libavformat.a  libavutil.a  libswresample.a  libswscale.a
libdav1d.a    (AV1 dekóder)
libass.a      (ASS/SSA subtitle renderelés)
libfreetype.a libfribidi.a   libharfbuzz.a   (libass szöveg-dependenciák)
```

A headerek `-isystem $(PROJECT_DIR)/Frameworks/FFmpeg/include`-on jönnek be
(`OTHER_CFLAGS` és `OTHER_CPLUSPLUSFLAGS`); a `HEADER_SEARCH_PATHS` szándékosan üres.

Verziók a `Scripts/build-ffmpeg.sh`-ban:

```
FFMPEG_VERSION="8.1.3"      DAV1D_VERSION="1.5.4"
FREETYPE_VERSION="2.14.1"   FRIBIDI_VERSION="1.0.16"
HARFBUZZ_VERSION="12.3.2"   LIBASS_VERSION="0.17.4"
OUTPUT_DIR="$ROOT_DIR/Frameworks/FFmpeg"
```

Apple frameworkök: **AVFoundation** (`AVSampleBufferDisplayLayer`,
`AVSampleBufferAudioRenderer`, `AVAudioEngine`, `AVAudioPCMBuffer`),
**CoreMedia** (`CMSampleBuffer`), **CoreVideo** (`CVPixelBuffer`/`CVPixelBufferPool`),
CoreImage/CoreGraphics, SwiftUI, AppKit.

⭐ A `VideoToolbox`-ot **nem** használja közvetlenül — a HW dekódolás úgy jön ki, hogy
**a komprimált sample buffereket átpasszolja az `AVSampleBufferDisplayLayer`-nek**,
és a rendszer dekódol.

## 1.5 Build settings

| Setting | Érték |
|---|---|
| productType | `com.apple.product-type.framework` (+ 1 unit-test bundle) |
| `MACOSX_DEPLOYMENT_TARGET` | **26.2** ⚠️ (a README „macOS 15.0+"-t állít — elavult) |
| `DEVELOPMENT_TEAM` | **`CM6PR6R3U2`** (bedrótozva, projekt szinten) |
| `CODE_SIGN_STYLE` | `Automatic` |
| `SWIFT_VERSION` | 5.0 |
| `DEFINES_MODULE` | YES |
| `DYLIB_INSTALL_NAME_BASE` | `@rpath` |
| `LD_RUNPATH_SEARCH_PATHS` | `@executable_path/../Frameworks`, `@loader_path/Frameworks` |
| `LIBRARY_SEARCH_PATHS` | `$(PROJECT_DIR)/Frameworks/FFmpeg/lib` |
| `ENABLE_MODULE_VERIFIER` | YES (`objective-c objective-c++`) |
| shared scheme | **nincs** a `VidCore.xcodeproj/xcshareddata`-ban |

## 1.6 ⚠️ A VidPreview referencia-eltérés — pontos részlet

VidPreview (`https://github.com/ptaru/VidPreview.git`, HEAD `6eea854` 2026-02-22,
sokatmondó címmel: *„Update VidCore link to point to the framework"*) tartalmazza:

```
VidPreview.xcodeproj/project.pbxproj:79
  58AB7A4E2F37B5030058B125 /* VidCore.xcodeproj */ = {
      isa = PBXFileReference;
      lastKnownFileType = "wrapper.pb-project";
      name = VidCore.xcodeproj;
      path = ../VidCore/VidCore.xcodeproj;      ← ★ A PROBLÉMA
      sourceTree = "<group>";
  };
```

| | |
|---|---|
| VidPreview elvárja | `…/quicklook/**VidCore**/VidCore.xcodeproj` |
| A lemezen van | `…/quicklook/**VidCore.framework**/VidCore.xcodeproj` |
| Eltérés | a szülő könyvtárnak van egy fölösleges `.framework` suffixe |

**Jó hír:** mivel forrás Xcode projekt (nem prebuilt bináris), a meglévő VidPreview
wiring **már helyes fajtájú**, nem kell átstrukturálni:

- `PBXReferenceProxy` (line 342): `path = VidCore.framework`,
  `sourceTree = BUILT_PRODUCTS_DIR` — helyes, a subproject *buildelt termékét* fogyasztja.
- `PBXContainerItemProxy` (`remoteInfo = VidCore`), `ProjectRef`, `PBXTargetDependency` — helyesek.
- Három `Frameworks` build-phase bejegyzés (app + QuickLook appex + Thumbnail appex)
  + egy `Embed Frameworks` bejegyzés `CodeSignOnCopy, RemoveHeadersOnCopy`-val — helyesek.
- Van egy shared scheme `VidPreview.xcodeproj/xcshareddata/xcschemes/VidCore.xcscheme`.

### ✅ Javítás (válassz egyet)

1. **Nevezd át a könyvtárat** `VidCore.framework` → `VidCore`.
   Nulla projekt-módosítás, és megszünteti a Finder-bundle veszélyt is. ← **javasolt**
2. Vagy symlink: `ln -s VidCore.framework VidCore`
3. Vagy szerkeszd a `project.pbxproj` 79. sorát: `path = ../VidCore.framework/VidCore.xcodeproj;`

❌ **NE** cseréld a projekt-referenciát direkt framework linkre — nincs mit linkelni.

⚠️ Emellett: VidPreview `MACOSX_DEPLOYMENT_TARGET`-je **15.6** néhány targetnél és **26.2**
másoknál, míg a VidCore **26.2**. Egy frameworknek nem lehet magasabb deployment targetje
mint a fogyasztójának → warning vagy hiba.

## 1.7 ⭐ PUBLIKUS API (forrásból kinyerve)

### `MediaPlayer` — a fő high-level objektum

```swift
@Observable @MainActor
public class MediaPlayer {
    // Observable state
    public internal(set) var state: PlaybackState = .idle
    public internal(set) var currentTime: Double = 0
    public internal(set) var duration: Double = 0
    public internal(set) var videoInfo: VideoInfo?
    public internal(set) var currentFrame: VideoFrame?
    public internal(set) var currentSubtitle: SubtitleFrame?
    public internal(set) var hasAudio: Bool = false
    public internal(set) var debugStats: PlayerDebugStats

    // Mutable config
    public var viewSize: CGSize = .zero
    public var contentScale: CGFloat = 2.0
    public var volume: Double = 1.0
    public var playbackRate: Double = 1.0
    public var isMuted: Bool { get set }

    public init(buffers: Buffers = .auto)
    public convenience init(url: URL, buffers: Buffers = .auto)

    public func setRenderer(_ target: VideoRendererTarget?) async
    public func setDisplayLinkSource(_ source: DisplayLinkSource?)

    public func load(url: URL) async throws
    public func close() async

    public var isPlaying: Bool { get }
    public func play()
    public func pause()
    public func togglePlayPause()
    public func toggleMute()
    public func seek(to seconds: Double) async
}

// MediaPlayer+Seeking.swift
extension MediaPlayer {
    public func beginScrub() async
    public func scrub(to time: Double) async
    public func endScrub() async
}

// MediaPlayer+Tracks.swift
extension MediaPlayer {
    public var audioTracks: [AudioTrackInfo] { get }
    public func selectAudioTrack(at index: Int) async
    public var subtitleTracks: [SubtitleTrackInfo] { get }
    public func selectSubtitleTrack(at index: Int) async
}

// MediaPlayer+Debug.swift
public struct PlayerDebugStats: Sendable {
    public var packetQueueCount: Int = 0
    public var packetQueueMax: Int = 0
    public var videoRendererReady: Bool = false
    public var audioBackend: String = "Unknown"
    public var lastVideoPTS: Double = 0
    public var decoderName: String = "Unknown"
    public var syncRate: Double = 0.0
}
```

### `MediaDecoder` — a low-level objektum (ez kell a thumbnailerhez)

```swift
public final class MediaDecoder: @unchecked Sendable {
    public enum HardwareDecodeMode { /* .decode, ... */ }

    public let hardwareDecodeMode: HardwareDecodeMode
    public let videoInfo: VideoInfo                       // ★ metaadat, AZONNAL elérhető
    public var assRenderer: LibASSRenderer? { get }
    public var isASSActive: Bool { get }

    public static func willUseHardwareAcceleration(for url: URL) -> Bool
    public init(url: URL, hardwareDecodeMode: HardwareDecodeMode = .decode) throws
    public func close()

    public func requestDemuxAbort() async
    public func clearDemuxAbort() async
    public func demuxNextPacket() async -> FFmpegDemuxerPacket?
    public func decodePacket(_ packet: FFmpegDemuxerPacket) async -> [DecodedFrame]
    public func flushMediaDecoder() async
    public func flushAudioDecoder() async
    public func drainVideoFrame() async -> VideoFrame?
    public func drainAudioFrame() async -> (AVAudioPCMBuffer, Double)?

    public func extractCoverImage() async -> Data?          // ★ BORÍTÓKÉP
}

extension MediaDecoder {   // +Seeking
    public func seek(to seconds: Double) async throws -> VideoFrame?
}
extension MediaDecoder {   // +TrackManagement
    public func getAudioTracks() -> [AudioTrackInfo]
    public func selectedAudioStreamIndex() async -> Int
    public func switchAudioTrack(to streamIndex: Int) async -> Bool
    public func getSubtitleTracks() -> [SubtitleTrackInfo]
    public func selectedSubtitleStreamIndex() async -> Int
    public func switchSubtitleTrack(to streamIndex: Int) async -> Bool
}
extension MediaDecoder {   // +Subtitles
    public var isCurrentSubtitleTrackASS: Bool { get }
    public func getSubtitleImage(...)
    public func resetSubtitleState() async
}
extension MediaDecoder {   // +Passthrough
    public func consumePendingPassthroughFrames() async -> [VideoFrame]
}
```

### `VideoInfo` — a metaadat struct ⭐ (ez kell a metainfo overlay-hez)

```swift
public struct VideoInfo {
    public let width: Int
    public let height: Int
    public let frameRate: Double            // fps
    public let duration: Double             // másodperc
    public let containerName: String        // "Matroska / WebM"
    public let codecName: String            // "h264", "vp9", "hevc"
    public let isHardwareAccelerated: Bool
    public let isHDR: Bool
    public let sampleAspectRatioNum: Int
    public let sampleAspectRatioDen: Int
    public let decoderName: String?
    public let decoderDescription: String?
    public let didSynthesizeExtradata: Bool

    // Szín-metaadat
    public let colorPrimaries: Int          // AVCOL_PRI_*  (1=BT.709, 9=BT.2020)
    public let colorTransfer: Int           // AVCOL_TRC_*  (1=BT.709, 16=PQ, 18=HLG)
    public let colorSpace: Int              // AVCOL_SPC_*
    public let colorRange: Int              // 1=limited, 2=full
    public let bitsPerComponent: Int        // 8, 10, 12
    public let isDolbyVision: Bool
    public let doviProfile: Int?            // 5, 7, 8

    // HDR statikus metaadat
    public let maxContentLightLevel: UInt?          // MaxCLL
    public let maxFrameAverageLightLevel: UInt?     // MaxFALL
    public let masteringDisplayMaxLuminance: Float?
    public let masteringDisplayMinLuminance: Float?

    // Audio
    public let audioCodecName: String?      // "aac", "opus", "flac"
    public let audioSampleRate: Int?        // Hz
    public let audioChannels: Int?
    public let audioTracks: [AudioTrackInfo]

    // Feliratok
    public let subtitleTracks: [SubtitleTrackInfo]

    // Computed
    public var transferFunctionName: String    // "BT.709" | "PQ" | "HLG"
    public var colorPrimariesName: String
    public var colorSpaceName: String
    public var contentPeakNits: Float          // MaxCLL → mastering → 1000
    public var displayAspectRatio: Double      // (w/h) * SAR

    public init(width:height:frameRate:duration:containerName:codecName:
                isHardwareAccelerated:isHDR:colorPrimaries:colorTransfer:
                colorSpace:colorRange:bitsPerComponent:isDolbyVision:doviProfile:
                maxContentLightLevel:maxFrameAverageLightLevel:
                masteringDisplayMaxLuminance:masteringDisplayMinLuminance:
                audioCodecName:audioSampleRate:audioChannels:audioTracks:
                subtitleTracks:sampleAspectRatioNum:sampleAspectRatioDen:
                decoderName:decoderDescription:didSynthesizeExtradata:)
}
```

> ⚠️ **A `bitrate` NINCS exponálva.** Minden más (width, height, codec, framerate, duration,
> HDR, audio, subs) megvan.
> **Megoldás:** vagy származtatni (`fileSize * 8 / duration`), vagy — mivel a forrás
> a kezünkben van — hozzáadni az `AVFormatContext->bit_rate`-et
> (és `AVCodecParameters->bit_rate`-et videó/audio streamenként) az FFmpeg bridge-hez
> és a `VideoInfo`-hoz. Utóbbi a helyes megoldás.

### Track info típusok

```swift
public struct AudioTrackInfo: Sendable, Equatable, Identifiable {
    public let id: Int
    public let streamIndex: Int
    public let language: String?
    public let title: String?
    public let codecName: String
    public let sampleRate: Int
    public let channels: Int
    public let isDefault: Bool
    public var displayName: String
    public var shortDisplayName: String
}

public struct SubtitleTrackInfo: Sendable, Equatable, Identifiable {
    public let id: Int
    public let streamIndex: Int
    public let language: String?
    public let title: String?
    public let codecName: String
    public let isDefault: Bool
    public let isBitmap: Bool
    public var displayName: String
    public var shortDisplayName: String
}
```

### Frame típusok

```swift
public struct VideoFrame: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer
    public var pixelBuffer: CVPixelBuffer? { get }
    public let presentationTime: Double
    public let isHDR: Bool
    public let colorTransfer: Int
    public let doviProfile: Int
    public let ambientLightMetadata: Data?
    public var isCompressed: Bool { get }
    public func applyHDRAttachments()
}

public enum DecodedFrame {
    case video(VideoFrame)
    case audio(AVAudioPCMBuffer, Double)
    case subtitle(SubtitleFrame)
}

public enum SubtitleContent: Sendable, Equatable { /* text / bitmap */ }
public struct ImageBox: @unchecked Sendable, Equatable { public let image: CGImage }
public struct SubtitleBitmap: Sendable, Equatable {
    public let data: Data; public let width: Int; public let height: Int; public let rect: CGRect
}
public struct SubtitleFrame: Sendable, Equatable {
    public let content: SubtitleContent
    public let isASS: Bool
    public let startTime: Double
    public let endTime: Double?
    public var duration: Double? { get }
}
```

### State / errors

```swift
public enum PlaybackState: Equatable, Sendable {
    case idle, loading, ready, playing, paused, seeking, scrubbing, finished
    case error(MediaPlayerError)
}

public enum MediaPlayerError: Error, Equatable, LocalizedError, Sendable {
    case fileNotFound
    case decoderInitFailed(String)
    case unsupportedFormat
    case decodingFailed(String)
    case seekFailed
    public var errorDescription: String? { get }
}
```

### SwiftUI `VidPlayer`

```swift
public struct VidPlayer<Overlay: View>: View {
    // 1) Teljes kontroll + saját overlay   ← EZT HASZNÁLJUK a metainfo overlayhez
    public init(player: MediaPlayer,
                showsBuiltInControls: Bool = true,
                allowsDebugMenu: Bool = false,
                @ViewBuilder overlay: () -> Overlay)

    // 2) Saját player, overlay nélkül  (Overlay == EmptyView)
    public init(player: MediaPlayer,
                showsBuiltInControls: Bool = true,
                allowsDebugMenu: Bool = false)

    // 3) Teljesen self-contained — maga hozza létre és birtokolja a MediaPlayert
    public init(url: URL, autoPlay: Bool = true, allowsDebugMenu: Bool = false)

    public var body: some View   // ZStack { Color.black; AVSystemVideoRenderer(player:) ... }
}

public struct SubtitleView: View {
    public init(subtitle: SubtitleFrame?)
}
```

Használat (README-ből):

```swift
import SwiftUI
import VidCore

struct ContentView: View {
    let videoURL: URL
    var body: some View {
        VidPlayer(url: videoURL, autoPlay: true, allowsDebugMenu: true)
            .edgesIgnoringSafeArea(.all)
    }
}
```

### Buffers / plumbing

```swift
public enum Buffers: Sendable {   // .auto / .hardware / .custom(frameBuffer:packetQueue:)
    public var packetQueueSize: Int { get }
    public func resolved(isHardwareAccelerated: Bool) -> Buffers
}

public actor PacketQueue {
    public nonisolated let maxSize: Int
    public init(maxSize: Int = 15)
    public func push(_ packet: FFmpegDemuxerPacket) async
    public func pop() async -> FFmpegDemuxerPacket?
    public func tryPop() -> FFmpegDemuxerPacket?
    public func close();  public func reset()
    public func suspend(); public func resume(); public func waitUntilResumed() async
    public var suspended: Bool, count: Int, isClosedQueue: Bool, isEmpty: Bool, isFull: Bool
}

public protocol DisplayLinkSource: AnyObject { }
public final class DisplayLink {
    public init(onUpdate: @escaping () -> Void)
    public func setSource(_ source: DisplayLinkSource?)
    public func setPreferredFrameRate(_ fps: Double?)
    public func start();  public func stop()
}

public protocol VideoRendererTarget: AnyObject, Sendable { }
public protocol MediaDataReadinessAwaiting: AnyObject, Sendable { }
public protocol SampleBufferRenderer: AnyObject, Sendable { }
public protocol AudioRendering: AnyObject, Sendable { }
```

### Feature checklist

| Kell | Van? | Hol |
|---|---|---|
| Dekóder | ✅ | `MediaDecoder` |
| width / height | ✅ | `VideoInfo.width/.height` |
| kodek | ✅ | `VideoInfo.codecName`, `.containerName`, `.audioCodecName` |
| **bitráta** | ❌ | **NINCS exponálva** → patch kell |
| framerate | ✅ | `VideoInfo.frameRate` |
| duration | ✅ | `VideoInfo.duration`, `MediaPlayer.duration` |
| borítókép | ✅ | `MediaDecoder.extractCoverImage() async -> Data?` |
| felirat trackek | ✅ | `VideoInfo.subtitleTracks`, `MediaPlayer.selectSubtitleTrack(at:)` |
| audio trackek | ✅ | `VideoInfo.audioTracks`, `MediaPlayer.selectAudioTrack(at:)` |
| HDR / Dolby Vision | ✅ | `isHDR`, `isDolbyVision`, `doviProfile`, MaxCLL/MaxFALL |
| SwiftUI `VidPlayer` | ✅ | `VidCore/SwiftUI/VidPlayer.swift` |

## 1.8 🚨 VidCore build blokkolók

1. 🔴 **`Frameworks/FFmpeg/` nem létezik.** Explicit gitignore-olva
   (a `.gitignore` utolsó két sora: `build-ffmpeg/`, `Frameworks/FFmpeg/`).
   Mind a 10 `.a` és minden header **hiányzik.**
   **Javítás:** `brew install nasm meson ninja pkg-config && cd Scripts && ./build-ffmpeg.sh`
   (~5–10 min, universal arm64+x86_64-t buildel).
2. 🔴 **A könyvtár neve `VidCore.framework`** → törött VidPreview referencia (lásd 1.6).
3. 🟠 **`DEVELOPMENT_TEAM = CM6PR6R3U2`** bedrótozva Debug és Release projekt-szintű configban.
4. 🟡 **`MACOSX_DEPLOYMENT_TARGET = 26.2`** vs VidPreview 15.6 — a framework targetje
   nem lehet magasabb a fogyasztójánál.
5. 🟡 **Nincs shared scheme** a `VidCore.xcodeproj`-ban → `xcodebuild -scheme VidCore` elhasal.
6. 🟡 A downstream appoknak is fel kell venniük a `VidCore/Frameworks/FFmpeg/lib`-et a saját
   **Library Search Paths**-ukba (statikus tranzitív dependenciák) — README §3.

## 1.9 VidPreview — mit tud és mit nem (a felhasználó kritikája)

> „videókat is támogassuk erre ott a vidpreview, **de nem mutat meta infot mint a quicklook video**"

### Renderelés
`PreviewViewController: NSViewController, QLPreviewingController`.
`loadView()` egy fekete hátterű `NSView`-t épít; `preparePreviewOfFile(at:) async throws`
létrehoz egy `QuickLookViewModel(url:)`-t, becsomagol egy SwiftUI `QuickLookPlayerView`-t
egy `NSHostingView`-ba Auto Layouttal, majd `await vm.loadVideo()`.
A tényleges dekódolás **teljesen a VidCore-ra van delegálva**.
A SwiftUI view: `VidPlayer(player: viewModel.player, allowsDebugMenu: true)`.
Saját Metal shader `Glass.metal` + `View+GlassEffect.swift` + `GlassSlider.swift`
Liquid-Glass stílusú kontroll-overlayhez.

### ⭐ Átvehető lejátszási viselkedés

- **Sidebar-vs-window heurisztika:** `isViewportLargeEnough()` összeveti a `view.bounds`-ot
  a számított `preferredContentSize`-zal (videó méret 1920×1080-ra clampelve), és csak akkor
  autoplayel, ha mindkét dimenzió ≥ 50% — így nem indul el a Finder column/sidebar previewben.
- **Occlusion kezelés:** figyeli a `NSWindow.didChangeOcclusionStateNotification`-t;
  elrejtésre pause, visszatérésre resume — kivéve ha a user manuálisan pauseolt.
- **`PreviewRegistry` singleton:** minden élő preview instance-t regisztrál és
  `pauseAllExcept(self)`-t hív, hogy több egyidejű preview ne szóljon egyszerre.
- `preferredContentSize` a `videoInfo.width/height`-ből, 1920×1080-ra vágva.

### ❌ Metainfó overlay — RÉSZLEGES, nincs felbontás/bitráta HUD

| Metaadat | Mutatja? | Hol |
|---|---|---|
| Hossz | ✅ | `QLPlayerControls` scrubber, `formatTime()` adaptív `h:mm:ss`/`mm:ss`/`m:ss` |
| Aktuális idő | ✅ | scrubber |
| **Audio kodek** | ✅ | `QLTrackSelector` → `AudioTrackRow`: `"\(LANG) • \(CODEC) • \(sampleRate/1000) kHz • \(channels)ch"` + „Default" badge |
| **Felirat kodek** | ✅ | `SubtitleRow`: `"\(CODEC) • Bitmap\|Text"` + Default badge |
| Track címek / nyelvek | ✅ | track selector |
| **Videó felbontás** | ❌ | csak belsőleg, a `preferredContentSize`-hoz |
| **Videó kodek** | ❌ | nincs megjelenítve |
| **Bitráta** | ❌ | sehol |
| **Framerate** | ❌ | nincs megjelenítve |
| **HDR / Dolby Vision** | ❌ | nincs megjelenítve |

Egyéb overlay: volume slider (`QLVolumeControl`), play/pause, 2 s hover nélkül auto-hide,
hoverre vagy playback végén újra megjelenik.

→ **A ql-all feladata: egy `VideoInfoBar` overlay ami mutatja:**
`1920×1080 · H.264 · 23.976 fps · 8.2 Mbps · AAC 5.1 48 kHz · HDR10 · 1:23:45 · Matroska`

### ✅ Thumbnail (ez már működik, átvehető)

`ThumbnailProvider.swift`:
1. Először `decoder.extractCoverImage()` (beágyazott MKV borító), és a *borító* saját
   aspect ratióját használja;
2. különben seek **a hossz 10%-ánál → 5 s → 0 s** létrán,
   attempt-enként max 200 packetet demuxolva amíg egy videó frame nem dekódol;
3. majd `AVSystemVideoRenderer.createCGImage(from:)` → `QLThumbnailReply(contextSize:)`
   drawing handler.

---

# 2. `torrent-preview`

## 2.1 Identitás

| | |
|---|---|
| origin | `https://github.com/reiy-leo/torrent-preview.git` |
| HEAD | `64e5105` — **2026-04-24 20:11:47 +0800** |
| commitok | 6 (nagyon fiatal, mind 2026-04-24) |
| méret | 4.4 MB |
| **LICENSE fájl** | ❌ **NINCS** — a README prózában „MIT"-et állít |

README: *„macOS QuickLook plugin for previewing `.torrent` files."* Mutat: torrent nevet,
teljes méretet, fájlszámot, info hasht; fájllistát név/méret/piece-count-tal; tracker URL-eket;
dark/light mode; lokalizáció EN / JA / zh-Hans. macOS 13.0+.
`TorrentPreview.zip`-ként terjesztve Releases-en; az appot egyszer el kell indítani
az extension regisztrálásához.

## 2.2 Build

- Swift 5.0, 100% (SwiftUI + AppKit), ~8 Swift fájl.
- Sima **Xcode projekt** (`TorrentPreview.xcodeproj`). Nincs XcodeGen, SPM, Makefile, CocoaPods.
- `MACOSX_DEPLOYMENT_TARGET = 13.0`; `LSMinimumSystemVersion = 13.0`.
- Bundle ID-k: app `app.reigh.torrent-preview`;
  appex `app.reigh.torrent-preview.QuickLookTorrentPreviewExtension`.
- CI: `.github/workflows/build.yml` — „Build Universal Binary", `v*` tagre,
  arm64 + x86_64 külön `CODE_SIGNING_ALLOWED=NO`-val, lipo, GitHub Release.

## 2.3 Extensionök: **csak preview, nincs thumbnail**

```xml
<key>CFBundlePackageType</key><string>XPC!</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSExtension</key>
<dict>
    <key>NSExtensionAttributes</key>
    <dict>
        <key>QLSupportedContentTypes</key>
        <array><string>org.bittorrent.torrent</string></array>
    </dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
    <key>NSExtensionPrincipalClass</key><string>$(PRODUCT_MODULE_NAME).PreviewViewController</string>
</dict>
```

Host app `UTImportedTypeDeclarations`:

```xml
UTTypeIdentifier: org.bittorrent.torrent
UTTypeConformsTo: [public.data]
UTTypeDescription: BitTorrent file
UTTypeTagSpecification:
    public.filename-extension: [torrent]
    public.mime-type: application/x-bittorrent
```

Nincs `UTExportedTypeDeclarations`, nincs `CFBundleDocumentTypes`.

## 2.4 ⭐ Bencode parse — saját implementáció, nulla dependency

`BencodeDecoder.swift` — kézzel írt, **byte-range-követő** bencode dekóder (~130 sor):

```swift
enum BencodeValue {
    case integer(Int64)
    case string(Data)
    case list([BencodeNode])
    case dictionary([(key: Data, value: BencodeNode)])
}
struct BencodeNode { let value: BencodeValue; let byteRange: Range<Int> }

enum BencodeError: Error, LocalizedError {
    case unexpectedEOF, invalidToken(UInt8), invalidInteger,
         invalidStringLength, trailingData
}
```

⭐ **A `byteRange` minden node-on a trükk:** ezzel az `info` dictionary **pontos nyers
byte-jait** lehet SHA-1-elni az info hashhez, újra-encodolás helyett.

`TorrentParser.swift` (`import CryptoKit`):

```swift
let infoHash = sha1Hex(of: data.subdata(in: infoNode.byteRange))
private func sha1Hex(of data: Data) -> String {
    Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
```

Olvassa: `piece length`, `announce`, `announce-list`, single-file (`length`) és
multi-file (`files[].path`, `files[].length`) layoutot; per-fájl piece span:

```swift
private func piecesCount(offset: Int64, length: Int64, pieceLength: Int64?) -> Int {
    guard let pieceLength, pieceLength > 0, length > 0 else { return 0 }
    let startPiece = offset / pieceLength
    let endPiece = (offset + length - 1) / pieceLength
    ...
}
```

Modell:

```swift
struct TorrentFileEntry: Equatable { let name: String; let size: Int64; let pieces: Int }
struct TorrentMetadata: Equatable {
    let name: String; let totalSize: Int64; let fileCount: Int
    let infoHash: String; let trackers: [String]; let files: [TorrentFileEntry]
}
enum TorrentParseError: Error, LocalizedError {
    case invalidRoot, missingInfoDictionary, missingName, invalidLength
}
```

## 2.5 Renderelés — SwiftUI `NSHostingController`-ben

```swift
func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
    do {
        let data = try Data(contentsOf: url)
        let metadata = try parser.parse(data: data)
        show(state: .success(metadata))
        handler(nil)
    } catch {
        show(state: .failure(error.localizedDescription))
        handler(nil)      // sosem propagálja a hibát → saját error UI-t mutat
    }
}
```

`NSHostingController<TorrentPreviewView>`-t épít, Auto Layouttal edge-to-edge pinneli, és
dinamikusan számol `preferredContentSize`-t — a leghosszabb fájlnevet
`NSFont.monospacedSystemFont(ofSize: .smallSystemFontSize)`-zal méri a szélességhez,
és összegzi a sor-magasságokat (24 pt/sor, trackerek max 10 látható) a magassághoz.
Hibára 460×200, min magasság 180, min szélesség 480.

`TorrentPreviewView.swift`: tiszta SwiftUI, `multiFileTable(_:)` és `trackerList(_:)` builderek.
**Nincs `NSOutlineView`, nincs WebKit.**

### Mit mutat

| Info | Mutatja? |
|---|---|
| név | ✅ (title) |
| teljes méret | ✅ (human + nyers byte) |
| fájlszám | ✅ |
| info hash | ✅ (SHA-1 hex) |
| fájllista | ✅ lapos tábla: Name / Size / Pieces (csak multi-file) |
| trackerek | ✅ (`announce` + `announce-list`) |
| **magnet link** | ❌ nincs generálva (pedig triviális az infoHashból) |
| **piece size** | ❌ belsőleg parseolja, de nem mutatja — csak a per-fájl piece *count*-ot |
| **creation date** | ❌ nincs parseolva |
| **created by / comment / private flag** | ❌ nincs parseolva |
| **fájl-FA** | ❌ csak lapos lista; multi-file path-ok egy stringbe fűzve |

Lokalizáció: `en`, `ja`, `zh-Hans` egy kis `Localization.swift`-tel (`L10n.tr(...)`).

## 2.6 Dependenciák, sandbox, blokkolók

- **Nulla dependency.** Csak system: Foundation, AppKit, SwiftUI, QuickLookUI, CryptoKit.
- Entitlements ✅:
  ```xml
  <!-- appex -->
  com.apple.security.app-sandbox                    true
  com.apple.security.files.user-selected.read-only  true
  <!-- app -->
  com.apple.security.app-sandbox                    true
  ```
- Build blokkoló: **nincs.** `DEVELOPMENT_TEAM = ""`, `CODE_SIGN_STYLE = Automatic`.
- ℹ️ 2 minta torrent (`Samples/*.torrent`) és 2 screenshot van a repóban — teszteléshez jó.

### ql-all hozzáadott érték torrentre
magnet link generálás, piece size, creation date, created by, comment, private flag,
**igazi fa** (nem lapos lista), **thumbnail extension**.

---

# 3. `QLArchives` — az archívum motor ⭐

## 3.1 Identitás

| | |
|---|---|
| origin | `https://github.com/relikd/QLArchives.git` |
| HEAD | `f78ce8c` — **2026-07-23 10:56:48 +0200** (*„feat: support for .whl"*) |
| verzió | `MARKETING_VERSION = 1.5.0`, `CURRENT_PROJECT_VERSION = 3244` |
| méret | 6.7 MB |
| licenc | ✅ `LICENSE` — `Copyright 2026 relikd`, rövid permisszív/MIT-szerű |

A három közül a legaktívabban maintainelt. `CHANGELOG.md` Keep-a-Changelog + SemVer.

README: *„QuickLook plugin for archive formats."* macOS Catalina 10.15+.
`brew install --cask relikd/tap/qlarchives`.
Feature-ök: villámgyors natív UI archívum-listák; **nulla külső dependency**; kicsi app (2.5 MB);
állítható sorrend; filetype filter; symlink feloldás; extract all; companion app fájlkereséssel
és drag-&-drop egyedi extrakcióval.

⭐ *„QLArchives uses libarchive to process most common archive formats.
**Notably, the app uses the libarchive library already bundled with macOS.**"*

**libarchive verziók OS-enként (a README táblájából):**

| macOS | libarchive |
|---|---|
| 10.15.7 | 3.3.2 (nincs pkg/xar/xip) |
| 12.6.1 | 3.5.1 |
| 13.6.1 / 14.6.1 | 3.5.3 |
| 15.6.1 & **26.3.1** | **3.7.4** |

**Ismert törött formátumok** (README „Limitations"): `.lrz`, `.lz4`, `.zst` — a libarchive
támogatja, de a macOS buildje külső `lrzip`/`lz4`/`zstd` binárisokat hív, amik nincsenek macOS-en.

## 3.2 Build

- Swift 5.0 + AppKit/Cocoa; vendorolt C headerek a bridging headerhez. Tab-indentálás.
- Sima **Xcode projekt** **`.xcconfig`**-okkal vezérelve. Nincs XcodeGen/SPM/Makefile.
- Shared scheme-ek ✅: `QLArchives.xcscheme`, `Preview.xcscheme`.

`Config.xcconfig`:

```
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = Apple Development
ENABLE_APP_SANDBOX = YES
ENABLE_HARDENED_RUNTIME = YES

SWIFT_VERSION = 5.0

MACOSX_DEPLOYMENT_TARGET = 10.15
MARKETING_VERSION = 1.5.0
PRODUCT_NAME = QLArchives
PRODUCT_BUNDLE_IDENTIFIER = de.relikd.QLArchives
CURRENT_PROJECT_VERSION = 3244
```

`SWIFT_OBJC_BRIDGING_HEADER = Common/libarchive/shim.h` mind a 6 build configban.

## 3.3 Extensionök: **csak preview, nincs thumbnail**

```xml
<key>NSExtension</key>
<dict>
  <key>NSExtensionAttributes</key>
  <dict>
    <key>QLIsDataBasedPreview</key><false/>
    <key>QLSupportedContentTypes</key><array> …43 UTI… </array>
    <key>QLSupportsSearchableItems</key><false/>
  </dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
  <key>NSExtensionPrincipalClass</key><string>$(PRODUCT_MODULE_NAME).PreviewViewController</string>
</dict>
```

## 3.4 ⚠️ `UTImportedTypeDeclarations` / `UTExportedTypeDeclarations`: **NINCS EGY SEM**

QLArchives **nulla** saját UTI-t deklarál. Helyette (a) a macOS által már ismert UTI-kra és
(b) **`dyn.*` pseudo-UTI-kra** támaszkodik. Szándékos, dependency-mentes design
(illik a „No (external) dependencies"-hez), de **törékeny**: a `dyn.*` értékek stabil de
nem-dokumentált encodingok, és ha bármely másik telepített app *regisztrál* egy igazi UTI-t
pl. a `.rar`-ra, akkor az adott `dyn.` érték már nem keletkezik, és a formátum csendben
leáll previewelni.

### Teljes `QLSupportedContentTypes` (43 bejegyzés) kiterjesztés-leképezéssel

| UTI | Kiterjesztés(ek) |
|---|---|
| `org.7-zip.7-zip-archive` | `.7z` |
| `dyn.ah62d4rv4ge8xs8u` | `.7z` (dyn fallback) |
| `public.archive.apk` | `.apk` |
| `dyn.ah62d4rv4ge80c6dp` | `.apk` (dyn) |
| `com.microsoft.cab` | `.cab` |
| `dyn.ah62d4rv4ge80g2pc` | `.cab` (dyn) |
| `com.apple.disk-image-cdr` | `.cdr` |
| `public.cpio-archive` | `.cpio` |
| `org.debian.deb-archive` | `.deb` |
| `dyn.ah62d4rv4ge80k3pc` | `.deb` (dyn) |
| `org.idpf.epub-container` | `.epub` |
| `com.apple.itunes.ipsw` | `.ipsw` |
| `public.iso-image` | `.iso` |
| `com.sun.java-archive` | `.jar` |
| `public.archive.lha` | `.lha` |
| `dyn.ah62d4rv4ge8024db` | `.lha` (dyn) |
| `com.apple.installer-package-archive` | `.pkg` |
| `com.rarlab.rar-archive` | `.rar` |
| `dyn.ah62d4rv4ge81e2pw` | `.rar` (dyn) |
| `com.redhat.rpm-archive` | `.rpm` |
| `dyn.ah62d4rv4ge81e6dr` | `.rpm` (dyn) |
| `public.tar-archive` | `.tar` |
| `public.bzip2-archive` | `.bz2` |
| `org.gnu.gnu-zip-archive` | `.gz` |
| `public.lzip-archive` | `.lz` |
| `dyn.ah62d4rv4ge8028u` | `.lz` (dyn) |
| `org.tukaani.xz-archive` | `.xz` |
| `dyn.ah62d4rv4ge81u8u` | `.xz` (dyn) |
| `public.tar-bzip2-archive` | `.tar.bz2`, `.tbz`, `.tbz2` |
| `org.gnu.gnu-zip-tar-archive` | `.tar.gz`, `.tgz` |
| `public.lzip-tar-archive` | `.tar.lz`, `.tlz` |
| `dyn.ah62d4rv4ge81k5d4` | `.tlz` (dyn) |
| `org.tukaani.tar-xz-archive` | `.tar.xz`, `.txz` |
| `dyn.ah62d4rv4ge81k8d4` | `.txz` (dyn) |
| `com.sun.web-application-archive` | `.war` |
| `org.python.wheel` | `.whl` |
| `dyn.ah62d4rv4ge81s4dq` | `.whl` (dyn) |
| `com.apple.xar-archive` | `.xar` |
| `com.apple.xip-archive` | `.xip` |
| `public.zip-archive` | `.zip` |
| `com.winzip.zipx-archive` | `.zipx` |
| `dyn.ah62d4rv4ge81y4puta` | `.zipx` (dyn) |

A `QLArchives/Info.plist` **ugyanezt a 42 UTI-t** tükrözi egy `CFBundleDocumentTypes`
bejegyzésben, `public.data`-val előre fűzve, `CFBundleTypeRole = Viewer`,
`NSDocumentClass = $(PRODUCT_MODULE_NAME).Document` — így nyitja a companion app az archívumokat.

### Formátum-lefedettség vs a kívánt lista

| Formátum | Van? | Megjegyzés |
|---|---|---|
| zip | ✅ | |
| 7z | ✅ | + dyn fallback |
| rar | ✅ | + dyn fallback (libarchive read-only RAR/RAR5) |
| tar | ✅ | |
| tar.gz / tgz | ✅ | |
| tar.bz2 / tbz / tbz2 | ✅ | |
| tar.xz / txz | ✅ | + dyn fallback |
| gz | ✅ | |
| bz2 | ✅ | |
| xz | ✅ | + dyn fallback |
| **cbz** | ❌ | **nincs deklarálva** (libarchive-on átmenne, csak egy zip — de nincs UTI bejegyzés) |
| **cbr** | ❌ | **nincs deklarálva** (ugyanaz, egy rar) |
| epub | ✅ | |
| **dmg** | ❌ | csak `.cdr`. HFS+/APFS DMG-t a libarchive nem is tud olvasni |
| iso | ✅ | |
| pkg | ✅ | ⚠️ libarchive ≥3.5.1 kell (macOS 12+); 10.15/11-en törött |

**Bónusz** formátumok a listán túl: `.apk`, `.cab`, `.cdr`, `.cpio`, `.deb`, `.ipsw`, `.jar`,
`.lha`, `.lz`, `.rpm`, `.tar.lz`/`.tlz`, `.war`, `.whl`, `.xar`, `.xip`, `.zipx`.

## 3.5 ⭐ Hogyan olvas: a RENDSZER libarchive-ot linkeli `libarchive.tbd`-vel

Nem `dlopen`. Nem AppleArchive. Nem shelloutol `unzip`/`tar`-ra. Nem vendorol Swift package-et.
**Link-time linkeli az OS libarchive-ját** az SDK stubbal:

```
QLArchives.xcodeproj/project.pbxproj:100
  547BC84B2F7FC81B00A47955 /* libarchive.tbd */ = {
      isa = PBXFileReference;
      lastKnownFileType = "sourcecode.text-based-dylib-definition";
      name = libarchive.tbd;
      path = usr/lib/libarchive.tbd;      ← SDKROOT-hoz relatív
      sourceTree = SDKROOT;
  };
```

Mindkét target `Frameworks` build phase-ébe felvéve (100, 117, 126 sorok).
Futásidőben ez `/usr/lib/libarchive.2.dylib`-ra oldódik.

`grep -rn "dlopen|dlsym" Common QLPreview QLArchives` → **nincs dlopen.**

A headerek **vendorolt másolatok** a libarchive publikus headereiből (kell, mert a macOS SDK
szállítja a dylib stubot, de **nem** az `archive.h`-t):

- `Common/libarchive/archive.h`
- `Common/libarchive/archive_entry.h`
- `Common/libarchive/shim.h` (bridging header):
  ```c
  #ifndef libarchive_Bridging_Header_h
  #define libarchive_Bridging_Header_h
  #import "archive.h"
  #import "archive_entry.h"
  #endif
  ```

### Swift wrapper: `Common/libarchive/LibArchive.swift`

```swift
class LibArchive: IteratorProtocol, Sequence {
    typealias Element = ArchiveEntry
    private var ptr_archive: OpaquePointer?
    private var ptr_entry: OpaquePointer?
    var count: UInt { currentIndex }
    let compressedSize: Int64          // lemezen lévő fájlméret
    var uncompressedSize: Int64 = 0    // iteráció közben akkumulálva

    init(_ url: URL) throws {
        let path = url.path
        compressedSize = (try? FileManager.default
            .attributesOfItem(atPath: path))?[.size] as? Int64 ?? -1
        let archive = archive_read_new()
        archive_read_support_filter_all(archive)      // ← MINDEN filter
        archive_read_support_format_all(archive)      // ← MINDEN formátum
        let r = archive_read_open_filename(archive, path, 102400)   // 100 KB blokkok
        if (r != ARCHIVE_OK) { throw descriptiveError(archive, fallback: "could not load archive") }
        self.ptr_archive = archive
    }
    deinit { close() }
    static func version() -> String { String(cString: archive_version_string()) }
    func close()
    func next() -> ArchiveEntry?
    func skip(_ count: UInt) -> Bool
    func extract(_ index: UInt, to url: URL) throws -> Bool
    func extractAll(progress callback: ProgressCallback? = nil) throws
    func symlinks() -> [UInt: String]
}

struct ArchiveEntry {
    let index: UInt          // index az archívumban
    let path: String
    let size: Int64          // kitömörített adathossz
    let perm: Perm           // POSIX permissions
    let filetype: Filetype   // file / directory / symlink / …
    let modified: time_t
}
struct Perm: CustomDebugStringConvertible {
    let raw: mode_t
    var setuid, setgid, sticky: Bool
    var owner, group, other: UInt8
    var str: String { String(raw, radix: 8) }
}
enum Filetype: mode_t { /* RegularFile, Directory, SymbolicLink, … */ }
```

⭐ Mivel `archive_read_support_format_all` + `archive_read_support_filter_all`-t hív,
a **motor** mindent kezel amit a host libarchive tud — **az Info.plist UTI-listája
az egyetlen igazi kapu.** → cbz/cbr hozzáadása csak UTI-bejegyzés kérdése.

`Common/Extract.swift` — extract-all progresszel;
`Common/Collapsible.swift`, `DataSource+Tree.swift` — a fa építése.

## 3.6 Renderelés: natív `NSOutlineView`

`Common/ArchiveController.swift`:

```swift
import Foundation
import Cocoa
class ArchiveController: NSViewController, NSOutlineViewDelegate {
    @IBOutlet var outline: NSOutlineView!
    ...
}
```

Közös XIB `Common/ArchiveController.xib` **mind az app, mind az appex** használja.
Két view mód: **fa** (`DataSource+Tree.swift`, `TreeNode`, „fake" szintetikus szülő-könyvtárak,
expand-all, collapsible állapot-visszaállítás) és **lapos lista**
(`DataSource+List.swift`, filetype filterrel). `SortColumn.swift` — kattintható rendezés.

```swift
class PreviewViewController: ArchiveController, QLPreviewingController {
    override var nibName: NSNib.Name? { NSNib.Name("ArchiveController") }
    override func loadView() {
        super.loadView()
        searchField.isHidden = true   // dokumentálva: túl bonyolult QL-en belül
    }
    func preparePreviewOfFile(at url: URL) async throws {
        if !load(url) { throw QLPluginError.unsupported }
    }
}
```

### Kolumnák (`Common/CellFormatter.swift`, XIB id-k: `icon`, `path`, `size`, `flag`, `date`, `macosx`)

```swift
case "icon": file / link / folder NSImage az entry.filetype szerint
case "path": node.name ?? entry.path  + "  →  " + symlink target  (ha resolveSymlinks on)
case "size": Formatter.bytes(entry.size)
case "flag": entry.perm.str          // oktális POSIX permissions
case "date": Formatter.date(entry.modified)
```

XIB header címek: `Name`, `Size`, `Flags`, `Date`.

### Meta info bar (`ArchiveController.prepareMetaInfo`)

```swift
metaInfoLeft.stringValue  = "\(rawData.count) items (dirs: \(fc.1), files: \(fc.0), links: \(fc.2))"
let csz = archive.compressedSize
let usz = archive.uncompressedSize
metaInfoRight.stringValue = "\(Formatter.bytes(csz)) on disk | \(Formatter.bytes(usz)) in archive"
if usz > 0 { metaInfoRight.stringValue += " | \(csz * 100 / usz)%" }
```

| Info | Mutatja? |
|---|---|
| fájl-fa | ✅ `NSOutlineView`, fa + lapos mód |
| per-entry kitömörített méret | ✅ |
| **per-entry tömörített méret** | ❌ csak archívum-szintű on-disk vs in-archive összeg |
| tömörítési arány | ✅ archívum-szinten, `csz*100/usz` % |
| dátumok | ✅ per entry (`modified`) |
| POSIX permissions | ✅ (oktális, „Flags" kolumna) |
| symlink target | ✅ (`resolveSymlinks` opció, `→` suffix) |
| item-számok típus szerint | ✅ (dirs / files / links) |
| **encrypted flag** | ❌ |
| **archívum comment** | ❌ |
| keresés | ✅ companion appban; **a QL previewben szándékosan elrejtve** |
| extract all | ✅ progress barral |
| extract egyedi (drag&drop) | ✅ csak companion app |

## 3.7 Sandbox, dependenciák, blokkolók

- **Nulla dependency.** Csak `libarchive.tbd`, Cocoa, Quartz. A két vendorolt `.h` a libarchive
  saját publikus headere, nem fork.
- **Nincs `.entitlements` fájl a repóban** — helyette a modern build-setting forma
  a `Config.xcconfig`-ban: `ENABLE_APP_SANDBOX = YES`, `ENABLE_HARDENED_RUNTIME = YES`.
  Az Xcode autogenerálja az entitlementeket. ✅ **Sandboxolva működik** — ez a shipped config,
  és így készül a notarizált Homebrew cask build.
  A `/usr/lib/libarchive.2.dylib` olvasása rendben van sandboxban (system dylib), és a QL
  preview a sandbox extension granton keresztül kapja a fájl URL-t.
- Build blokkolók:
  1. ⚠️ **`DEVELOPMENT_TEAM = UY657LKNHJ`** bedrótozva (`project.pbxproj:505`).
  2. ⚠️ **`CODE_SIGN_STYLE = Manual` + `CODE_SIGN_IDENTITY = Apple Development`**
     a `Config.xcconfig`-ban. Manuális aláírás idegen team ID-vel **el fog hasalni.**
     Javítás: `CODE_SIGN_STYLE = Automatic` + saját `DEVELOPMENT_TEAM`,
     vagy ad-hoc (`CODE_SIGN_IDENTITY = "-"`), vagy `xcodebuild` CLI override.
  3. ℹ️ 10.15 target modern Xcode-dal deprecation warningokat ad, de buildel.
- ℹ️ **31 teszt-archívum a `test/`-ben** (`_.7z`, `_.rar`, `_.iso`, `_.pkg`, `_.xip`,
  `absolute_paths.tar`, `append_dir_twice.tar`, …) — nagyon hasznos.

### ql-all hozzáadott érték archívumra
`.cbz`/`.cbr` UTI hozzáadása, encrypted flag, archívum comment,
per-entry tömörített méret, **thumbnail extension** (borító a cbz/cbr/epub-ból,
fa-snippet a többinél).

---

# Cross-cutting összegzés

| | VidCore.framework | torrent-preview | QLArchives |
|---|---|---|---|
| Fajta | **forrás repo** (félrenevezett `.framework`) | QL preview app+appex | QL preview app+appex |
| Origin | ptaru/VidCore.framework | reiy-leo/torrent-preview | relikd/QLArchives |
| Utolsó commit | 2026-02-12 | 2026-04-24 | 2026-07-23 |
| Licenc | LGPL-2.1 ✅ | ❌ **nincs fájl** (README MIT) | ✅ relikd 2026 |
| Nyelv | Swift + ObjC++ | Swift (SwiftUI) | Swift (AppKit) |
| Build | Xcode proj | Xcode proj | Xcode proj + xcconfig |
| Deploy target | **26.2** | 13.0 | 10.15 |
| Preview appex | (VidPreview fogyasztja) | ✅ | ✅ |
| Thumbnail appex | (VidPreview-nak van) | ❌ | ❌ |
| SPM dep | nincs | nincs | nincs |
| Sandboxolt | n/a | ✅ entitlements fájlok | ✅ `ENABLE_APP_SANDBOX` |
| Bedrótozott team | **`CM6PR6R3U2`** | nincs (`""`) ✅ | **`UY657LKNHJ`** + Manual signing |

## Build blokkolók rangsorolva

1. 🔴 **VidCore: `Frameworks/FFmpeg/{include,lib}` hiányzik** (gitignore-olva).
   Mind a 10 statikus lib + minden header. **Kemény blokkoló.**
   → `brew install nasm meson ninja pkg-config && cd VidCore*/Scripts && ./build-ffmpeg.sh`
2. 🔴 **VidCore könyvtárnév** `VidCore.framework` ≠ VidPreview `../VidCore/…` útja.
   **Kemény blokkoló VidPreview-ra.** → átnevezés `VidCore`-ra.
3. 🟠 **QLArchives: `CODE_SIGN_STYLE = Manual` + idegen `DEVELOPMENT_TEAM = UY657LKNHJ`**
4. 🟠 **VidCore: `DEVELOPMENT_TEAM = CM6PR6R3U2`** bedrótozva
5. 🟡 **VidCore deployment target 26.2** vs VidPreview 15.6
6. 🟡 **VidCore-nak nincs shared scheme-je** a saját projektjében
7. 🟡 **torrent-preview-nak nincs LICENSE fájlja** (jogi, nem build probléma)
8. 🟢 Nincs submodule, nincs `node_modules`, nincs hiányzó prebuilt framework,
   nincs package resolution semelyiknél. A `torrent-preview` **as-is buildel.**
