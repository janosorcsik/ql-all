# 06 — Architektúra és megvalósítási terv

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

## 0. A felhasználó által megadott korlátok (ezek nem tárgyalhatók)

1. **Első és legfontosabb: a thumbnail és a preview.** Minden más másodlagos.
2. **Metaadatok nem fontosak annyira. Spotlight importer egyáltalán nem kell** — csak QuickLook.
   ⚠️ **REVÍZIÓ (2026-07-27):** a felhasználó ezt később felülírta. A Finder „Show View
   Options → Show item info” sora (`.mp4`-nél a macOS alapból kiírja a hosszt) csak Spotlight
   metadatából jön, ezért a Video csoport kapott egy legacy `.mdimporter`-t is → **P8**, lásd §5.8.
3. **Nem kell minden fájlt lefedni**, csak: videók, markdown, nfo, zip, feliratok,
   kódfájlok, epub. → **7 csoport.**
   ⚠️ **REVÍZIÓ (2026-07-27):** a felhasználó letörli a többi QuickLook appot, hogy csak
   a QLAll maradjon, és kérte a **Torrent** csoportot is („torrenthez is legyen plugin és
   jelenítsük meg a fájlokat benne mint az archive-nál"). Ezzel + a CSV/TSV táblázattal,
   a MOBI/AZW csoporttal és a Mermaid renderrel a végállapot **9 csoport / 13 appex**.
   → **Teljes terv: `08-CONTINUATION-PLAN.md`.**
4. **Ne távolíts el telepített alkalmazást** — a plugin ki-be kapcsolható helyette.
5. **Csoportokra osztva**, hogy egyesével lehessen fejleszteni, tesztelni és ki-bekapcsolni.
6. **Nem akarunk Chrome-ot / webviewert az appba. Swiftet használjuk mindenhol, ahol lehet.**
7. **Ahol lehet, a macOS-be beépített dolgot vagy kész Swift library-t használjuk** —
   ne írjunk újra semmit, ami már létezik.
8. **VidPreview jó kiindulási alap.**
9. Nem megy App Store-ba → ad-hoc signing, a user engedélyezi a Privacy panelen.

## 0.1 Véglegesített döntések (interjú után — ezek is véglegesek)

| Kérdés | Döntés |
|---|---|
| Bundle ID prefix | **`dev.local.qlall`** |
| Deployment target | **macOS 26.0** (csak saját gép, nincs visszamenőségi teher) |
| Swift verzió | **6.0** strict concurrency a `QLAllKit`-ben és az appexekben; az átvett kód (`LibArchive.swift` stb.) per-target Swift 5-re override-olható |
| Csoportok | **7 csoport / 10 appex** (+ 1 `.mdimporter`): Video, Subtitle, EPUB, Markdown, NFO, Code, Archive — lásd §0.2. **2026-07-27-i bővítés: → 9 csoport / 13 appex** (+ Torrent, + MOBI; a Tabular a Code-on belül), lásd `08-CONTINUATION-PLAN.md` |
| Torrent | ⤴️ **Visszakerült a scope-ba (2026-07-27)** — a felhasználó letörli a többi QL appot, a Transmission extensionjét pedig `pluginkit -e ignore`-ral tiltjuk. `org.bittorrent.torrent` szabad UTI |
| AsciiDoc | **Kihagyva** — nem használ AsciiDocot |
| NFO külön csoport? | **Igen, marad külön** — a torrent scene-ben az NFO fájlok fontosak |
| NFO thumbnail | **Maga az ASCII art képként** (CP437 → CoreText → CGImage), lásd §5.4 |
| ANSI escape kódok | **Nem támogatott** — `.ans`/`.diz` a Code csoportba esik |
| Syntax highlight hatóköre | **Kizárólag a Code csoport.** A többinél *rendering* kell, nem highlight |
| Syntax highlight motor | **Saját szabály-alapú tokenizer** (A opció), lásd §4 |
| Videó dekóder | **Kétsávos** (2026-07-27-i revízió): natív `AVPlayer`+`AVPlayerView` ha az `AVURLAsset` játszható (`.mp4`/`.mov`/`.m4v`/`.3gp`), különben **VidCore** (`.mkv`/`.webm`/`.avi`/`.wmv`/`.flv`…) — lásd §5.1 |
| Metadata overlay a preview-ban | **Nincs** (2026-07-27-i revízió). A felbontás/kodek/bitráta/hossz a Spotlight importeren keresztül jut a userhez (Get Info + Finder item info), mint `.mp4`-nél |
| Spotlight importer | **Van** a Video csoportra: legacy `.mdimporter` CFPlugIn (P8, §5.8) |
| Fejlesztési sorrend | P1 skeleton+NFO → **P2 Video** → **P8 Spotlight** (soron kívül, felhasználói kérésre) → P3 Subtitle → P4 EPUB → P5 Markdown → P6 Code → P7 Archive |

---

## 0.2 ⭐ A thumbnail-politika (2026-07-27, végleges)

**Csak két csoport kap thumbnail extensiont.** A többinél vagy nincs értelme, vagy a rendszer már megcsinálja.

| Csoport | Preview | Thumbnail | Miért |
|---|:---:|:---:|---|
| **Video** | ✅ | ✅ | képkocka / cover art — ez a projekt legnagyobb nyeresége (`.mkv`-n eddig soha nem volt) |
| **NFO** | ✅ | ✅ | maga az ASCII art képként |
| Subtitle | ✅ | ❌ | felhasználói döntés: *„szerintem a feliratnál nincs értelme a thumbnailnek”* — egy feliratfájl közel azonos időbélyeges sorok listája, ikonméretben olvashatatlan szürke maszat |
| EPUB | ✅ | ❌ | **mérve**: az Apple `com.apple.iBooksX.BooksThumbnail` ugyanazon a publikus ponton **24×** indult el, mi **0×** — és pontosan a könyvborítót rajzolja, amit mi is rajzoltunk volna (lásd docs/99 ISSUE-8) |
| Markdown | ✅ | ❌ | felhasználói döntés — próza-oldal ikonméretben szürke maszat |
| Code | ✅ | ❌ | ugyanaz |
| Archive | ✅ | ❌ | ugyanaz; a `.cbz`/`.cbr` borító-terv is elesett |

> A felhasználó megfogalmazása: *„videónál ugye mutatsz egy képet belőle, nfonál a grafikát, epubnál a könyv borítóját, de a többinél semmi értelme”* — az EPUB azóta kiesett, mert a Books már megoldja.

**A leszállított bundle tartalma (10 appex + 1 CFPlugIn):**

```
QLAll.app/Contents/
├── Frameworks/   QLAllKit.framework  QLAllVideoKit.framework  VidCore.framework
├── PlugIns/      QLAllNFOPreview.appex        QLAllNFOThumbnail.appex
│                 QLAllVideoPreview.appex      QLAllVideoThumbnail.appex
│                 QLAllVideoSpotlight.appex    (CSImportExtension, tartalék)
│                 QLAllSubtitlePreview.appex   QLAllEPUBPreview.appex
│                 QLAllMarkdownPreview.appex   QLAllCodePreview.appex
│                 QLAllArchivePreview.appex
└── Library/Spotlight/  QLAllVideoMetadata.mdimporter   ← §5.8
```

---

## 1. A kulcsfelismerés

> **Az Unfold pontosan azért nem tud thumbnailt, mert `WKWebView`-vel renderel.**

A thumbnail extension egy szűk időbudget-tel futó, sandboxolt XPC szolgáltatás.
Egy webview betöltése + offscreen snapshotolása ott vagy lassú, vagy egyszerűen nem működik.
Az Unfold 12 extension-jéből **nulla** thumbnail.

Ha **natívan** renderelünk (TextKit 2 / CoreText / CoreGraphics / AppKit), akkor:

```
                    ┌─────────────────┐
                    │  <X>Renderer    │   natív, szinkron, gyors
                    │  (QLAllKit-ben) │
                    └────────┬────────┘
                   ┌─────────┴─────────┐
                   ▼                   ▼
      NSAttributedString /       CGContext-be rajzol
      NSView hierarchia          (CoreText / CoreGraphics)
             │                          │
             ▼                          ▼
      Preview extension          Thumbnail extension
```

**Ugyanaz a renderer szolgálja ki mindkettőt.** Ez az egész terv gerince, és pontosan
egybeesik a 6-os korláttal (nincs webview). A „nincs webview" nem kompromisszum,
hanem az, ami a fő feature-t (thumbnail) egyáltalán lehetővé teszi.

---

## 2. Projektstruktúra

```
ql-all/
├── Makefile                       # make build | install | reload | status | logs
├── project.yml                    # XcodeGen — a .xcodeproj generált, nem verziózott
├── Config.xcconfig                # CODE_SIGN_IDENTITY = "-", sandbox, deployment target
├── docs/                          # 00..06 — a kutatás, referenciaként
├── Vendor/
│   ├── VidCore/                   # git submodule v. symlink → ../VidCore
│   └── libarchive/                # archive.h, archive_entry.h, shim.h  (QLArchives-ból)
│
├── QLAllKit/                      # ⭐ a KÖVÉR shared framework — itt van minden logika
│   ├── Core/
│   │   ├── PreviewHostController.swift    # QLPreviewingController bázis
│   │   ├── ThumbnailHostProvider.swift    # QLThumbnailProvider bázis
│   │   ├── PreviewGroup.swift             # enum: a 7 csoport
│   │   ├── PreviewRoute.swift             # UTI/ext/basename → Renderer
│   │   ├── FileTypeDetector.swift         # UTI + basename tábla + szöveg-szimat
│   │   └── Theme.swift                    # színek, fontok, light/dark
│   ├── Rendering/
│   │   ├── Renderer.swift                 # protocol: makeView() + drawThumbnail()
│   │   ├── TextKitView.swift              # NSTextView + NSRulerView (sorszámok)
│   │   └── ThumbnailCanvas.swift          # CGContext helper, CoreText sor-rajzolás
│   └── Groups/
│       ├── Video/      VideoPreviewRenderer, VideoTransportBar, VideoThumbnailRenderer
│       ├── Markdown/   MarkdownRenderer, MarkdownAttributedBuilder
│       ├── Code/       CodeRenderer, SyntaxHighlighter, LanguageSpec+Table
│       ├── NFO/        NFORenderer            (CP437)
│       ├── Subtitle/   SubtitleRenderer       (SwiftSubtitles)
│       ├── Archive/    ArchiveRenderer, LibArchive.swift, ComicThumbnailer
│       └── EPUB/       EPUBRenderer, XHTMLAttributedBuilder
│
├── App/                           # host app — csak a UTI-deklarációk + „telepítő" UI
│   ├── Info.plist                 # UTImportedTypeDeclarations (a 05-ös doksi alapján)
│   └── AppMain.swift              # 1 ablak: melyik extension aktív + „Open Settings"
│
└── Extensions/                    # 14 db VÉKONY shim, mindegyik ~10 sor
    ├── Preview/
    │   ├── VideoPreview/      Info.plist + PreviewViewController.swift
    │   ├── MarkdownPreview/   …
    │   ├── CodePreview/       …
    │   ├── NFOPreview/        …
    │   ├── SubtitlePreview/   …
    │   ├── ArchivePreview/    …
    │   └── EPUBPreview/       …
    └── Thumbnail/
        ├── VideoThumbnail/    Info.plist + ThumbnailProvider.swift
        ├── MarkdownThumbnail/ …
        ├── CodeThumbnail/     …
        ├── NFOThumbnail/      …
        ├── SubtitleThumbnail/ …
        ├── ArchiveThumbnail/  …
        └── EPUBThumbnail/     …
```

### Miért 10 appex és nem 1?

- **A user kérése**: „csoportokra osztani, hogy egyesével le lehessen fejleszteni,
  tesztelni és ki-bekapcsolni."
- **UTI-specificitás**: a macOS a *legspecifikusabb* UTI-t claimelő extensiont választja.
  Egy monolit `public.data`-t claimelő extension elvesztené a specificitási versenyt
  minden konkrét típusnál. (Ez az Unfold legfontosabb architekturális döntése is.)
  ⚠️ **De csak az azonos extension ponton belül** — a *pont-prioritás* (Apple `.secure`
  ExtensionKit pont, legacy `.qlgenerator`) minden UTI-specificitást felülír, lásd
  docs/05 §0 és docs/99 ISSUE-1/3/5.
- **Ki-be kapcsolhatóság**: a `pluginkit` **appex-granularitású**.
  `System Settings → General → Login Items & Extensions → Quick Look` alatt egyesével látszanak.
- **Crash-izolálás**: egy renderer összeomlása csak a saját XPC-jét viszi.
- **Preview és thumbnail külön** kell, mert az extension point más
  (`com.apple.quicklook.preview` vs `com.apple.quicklook.thumbnail`) — egy appex csak egyet deklarálhat.

### A shim tartalma (szó szerint ennyi)

```swift
// Extensions/Preview/CodePreview/PreviewViewController.swift
import QLAllKit
final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .code }
}
```
```swift
// Extensions/Thumbnail/CodeThumbnail/ThumbnailProvider.swift
import QLAllKit
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .code }
}
```

Minden más — a UTI-lista — az `Info.plist`-ben. Egy új csoport hozzáadása:
1 `Info.plist` + 2× 4 sor Swift.

---

## 3. Technológiai döntések — „beépített → kész lib → saját kód" sorrendben

### 3.1 Infrastruktúra (100% beépített)

| Feladat | Beépített macOS API |
|---|---|
| Típus-routing | **UniformTypeIdentifiers** — `UTType`, `conforms(to:)` |
| Szövegrender | **TextKit 2** — `NSTextView`, `NSTextLayoutManager` |
| Sorszámok | **`NSRulerView`** |
| Rich text modell | **`NSAttributedString`** / `AttributedString` |
| Thumbnail rajzolás | **CoreGraphics + CoreText** (`CTLineDraw`, `CTFramesetter`) |
| Nagy fájl olvasás | **`Data(contentsOf:options:.mappedIfSafe)`**, `FileHandle` |
| Fájl-ikonok listákban | **`NSWorkspace.shared.icon(forFile:)`** |
| Fa-nézet | **`NSOutlineView`** |
| Táblázat | **`NSTableView`** |
| CP437 dekódolás | **`CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))`** |
| Képdekódolás | **ImageIO / `NSImage`** |
| XML | **`XMLParser` / `XMLDocument`** |
| Zip (ha kell külön) | **`libarchive.tbd` az SDK-ból** → `/usr/lib/libarchive.2.dylib` |
| Videó megjelenítés/dekód | **VidCore** (lásd §3.2) — *nem* AVFoundation, lásd §5.1 |
| Videó frame → kép | **CoreMedia / CoreVideo** — `CMSampleBuffer` → `CVPixelBuffer` → `CGImage` |
| Állapot | **`Observation`** (`@Observable`) |

### 3.2 Kész Swift libraryk (SPM)

| Csoport | Library | Licenc | Miért |
|---|---|---|---|
| Markdown | **[apple/swift-markdown](https://github.com/swiftlang/swift-markdown)** | Apache-2.0 | Apple saját cmark-gfm wrapper. GFM: táblák, task list, strikethrough, footnote. Az Unfold, QLMarkdown, PeekMark **mind ezt** használja. |
| Subtitle | **[dagronf/SwiftSubtitles](https://github.com/dagronf/SwiftSubtitles)** | MIT | **SRT, VTT, SBV, SUB, CSV, JSON, LRC, TTML, SSA, ASS** — pontosan a mi listánk, teljes lefedés. |
| EPUB | **[EPUBKit](https://github.com/witekbobrowski/EPUBKit)** | MIT | container.xml + OPF + spine + manifest + metadata + borító. Az Unfold is ezt használja. |
| Videó — **MINDEN** formátum | **VidCore** | LGPL-2.1 | FFmpeg 8.0.1 + dav1d + libass. Teljes demux + decode (mp4/mov/mkv/webm/avi/wmv/flv/rmvb/ts…), HDR10/HLG, Dolby Vision 5/7/8, libass ASS/SSA, PGS/VobSub, cover art, track-váltás. Már letöltve. |

> **Miért NEM a Foundation `AttributedString(markdown:)`?**
> Nincs benne táblázat, nincs GFM, a fenced code block info stringje elveszik, és a
> stílusozás `PresentationIntent`-ből manuális. A swift-markdown teljes AST-t ad,
> és szintén beépített-közeli (Apple, swiftlang org).

### 3.3 Átvett kód a letöltött projektekből (nem újraírás)

| Mit | Honnan | Licenc |
|---|---|---|
| `LibArchive.swift` + `ArchiveEntry`/`Perm`/`Filetype` + vendorolt `archive.h`, `archive_entry.h`, `shim.h` | `QLArchives/Common/libarchive/` | permisszív |
| Archívum `NSOutlineView` fa/lista DataSource, `SortColumn`, `CellFormatter` | `QLArchives/Common/` | permisszív |
| `ThumbnailProvider.swift` minta: cover-art → 10% → 5s → 0s seek-létra, aspect matek | `VidPreview/VidPreviewThumbnail/` | MIT |
| Videó preview: sidebar-vs-window autoplay heurisztika, occlusion pause, `PreviewRegistry` (ne szóljon 2 preview egyszerre) | `VidPreview/` | MIT |
| ~150 UTI videó-lista | `VidPreview/VidPreviewQuickLook/Info.plist` | MIT |
| CP437 + box-drawing render trükk | `QuickNFO/NFORenderer.swift` | MIT (README) |
| Ad-hoc signing + XcodeGen + Makefile setup | `QuickNFO/` (`CODE_SIGN_IDENTITY = "-"`) | MIT (README) |

### 3.4 Amit tényleg mi írunk

| Mi | Miért nincs kész | Becsült méret |
|---|---|---|
| `PreviewHostController` / `ThumbnailHostProvider` bázis + `PreviewRoute` | projekt-specifikus | ~300 LOC |
| `MarkdownAttributedBuilder` (swift-markdown AST → `NSAttributedString`) | a swift-markdown csak parse-ol | ~500 LOC |
| `SyntaxHighlighter` + `LanguageSpec` tábla (✅ A opció, lásd §4) | nincs publikus macOS API | ~400 LOC + nyelvenként ~20 |
| `LogHighlighter` (sor-orientált, lásd §5.3b) | — | ~250 LOC |
| `XHTMLAttributedBuilder` (EPUB fejezet → attributed) | az EPUBKit nem renderel | ~300 LOC |
| `ThumbnailCanvas` (CoreText sor-rajzoló) | — | ~200 LOC |
| `FileTypeDetector` (basename tábla + szöveg-szimat) | `file(1)` nem hívható sandboxban | ~200 LOC |
| ~~`VideoInfoBar`~~ | **Elvetve** (2026-07-27) — a metainfó a Spotlight importeren megy | — |
| `VideoTransportBar` | a VidCore `VidPlayer`-nek NINCS transport kontrollja (csak loading/error/replay), a scrubber sajátunk | ~215 LOC |

---

## 4. ✅ ELDÖNTVE: syntax highlighting = saját szabály-alapú (A opció)

**Döntés:** deklaratív `LanguageSpec` + generikus tokenizer, saját kód. **Nincs** tree-sitter,
**nincs** highlight.js/JavaScriptCore.

**Hatókör:** a syntax highlight **kizárólag a Code csoportban** jelenik meg. A többi
csoportnál *rendering* kell, nem highlight (Markdown → formázott szöveg, EPUB → olvasható
fejezet, Subtitle → táblázat, Archive → fa). Kivétel: a Markdown kódblokkjai
később (P6 után) újrahasználják a `SyntaxHighlighter`-t.

A macOS-nek **nincs publikus syntax highlighting API-ja**, ezért itt nem volt
„beépített vagy kész lib" válasz. A megvizsgált opciók:

| Opció | Mi ez | ➕ | ➖ |
|---|---|---|---|
| ✅ **A) Saját szabály-alapú** | Deklaratív `LanguageSpec` (kulcsszavak, komment-jelek, string-határolók, szám-regex) + egy generikus tokenizer | Kicsi (~400 LOC), villámgyors, **thumbnailben is fut**, nincs dependency, minden nyelvre „elég jó" | nem szemantikus; nested/embedded nyelv (HTML-ben JS) korlátos |
| **B) SwiftTreeSitter + Neon** ([ChimeHQ](https://github.com/ChimeHQ/SwiftTreeSitter), MIT) | Igazi tree-sitter parserek, nyelvenként egy SPM package | Legjobb kvalitás, inkrementális, ez a „kész Swift lib" válasz | **nyelvenként 1 dependency** (~30 package), nagy bundle, C build, minden nyelvhez `highlights.scm` kell |
| **C) Highlightr** (highlight.js JavaScriptCore-ban) | 192 nyelv azonnal | Leggyorsabb fejlesztés, teljes lefedés | **JS motor** — a user szelleme ellen; thumbnail time budget rizikó |
| **D) Splash** (JohnSundell, MIT) | Swift-only highlighter | Szép, natív | **csak Swift nyelv** |

**Indoklás:** a thumbnail a fő feature, ott a sebesség és a determinisztikusság dönt; a
tree-sitter grammar-bundling 30 nyelvre önmagában nagyobb munka, mint a maradék 7 csoport együtt.
A `SyntaxHighlighter` protocol mögé rejtve később bármikor becsúsztatható a B) a top ~8 nyelvre.

---

## 5. Csoportonkénti render-terv

### 1. Video ⭐

**Döntés (2026-07-27-i revízió): KÉTSÁVOS player.**

Eredetileg „egységesen VidCore" volt a terv (*„mindig vidcore legyen, mert többet tud"*),
de a felhasználó a `.mp4`-nél megszokott Apple-kontrollt kérte. A végleges felállás:

| Sáv | Motor | Mikor |
|---|---|---|
| **natív** | `AVPlayer` + `AVPlayerView` (`controlsStyle = .floating`) — az Apple igazi transport bar-ja | ha `AVURLAsset.isPlayable` **és** van videó track: `.mp4`, `.mov`, `.m4v`, `.3gp` |
| **VidCore** | `MediaPlayer` + `VidPlayer` + a saját `VideoTransportBar`-unk | minden más: `.mkv`, `.webm`, `.avi`, `.wmv`, `.flv`, `.rmvb`… |

A kapcsoló: `VideoPreviewRenderer.usesNativePlayerWhenPossible` (`true`). `false`-ra
állítva minden a VidCore ágra megy. A döntést a `NativePlaybackProbe.canPlay(url)` hozza
meg (`asset.load(.isPlayable)` **és** `loadTracks(withMediaType: .video)` nemüres — az
`isPlayable` audio-only assetre is `true`-t ad).

**Miért nem lehet AVKit-kontroll a `.mkv`-n:** az `AVPlayerView` `AVPlayer`-t igényel, az
`AVAsset`-et, és az AVFoundation nem demuxol Matroskát. A VidCore FFmpeg-gel demuxol és
`AVSampleBufferDisplayLayer`-re renderel → nincs `AVPlayer`, amit átadhatnánk. Az Apple nem
ad publikus API-t a transport bar önálló használatához. Ezért a `VideoTransportBar` egy
hűséges utánzat (`NSVisualEffectView` `.hudWindow` + `.withinWindow`, lebegő kapszula,
hátralévő-idő kijelző kattintásra váltható). Ami hiányzik belőle: AirPlay, PiP, fullscreen.

```
   fájl ──▶ NativePlaybackProbe.canPlay?
              │ igen ──▶ AVPlayer + AVPlayerView (floating controls)
              │ nem  ──▶ VidCore MediaPlayer ──▶ VidPlayer + VideoTransportBar
              └──────────▶ thumbnail: extractCoverImage() → seek-létra
```

- **Preview**: a `PlayerContainerView` bázisosztály mindkét sávnak ugyanazt a viselkedést adja
  (a VidPreview-ból átvéve): sidebar-vs-window **autoplay gating** (csak ha a bounds ≥ a
  preferált méret 50%-a — a Finder column view ~560pt, ott egy 1080p klip elhasal és nem
  szólal meg), **occlusion pause** (`NSWindow.didChangeOcclusionStateNotification`),
  `PreviewRegistry` (ne szóljon két preview egyszerre), `preferredContentSize` 1920×1080-ra
  klippelve, `teardown()` amikor a `window` `nil` lesz (a QuickLook kéri, hogy ne tartsuk
  nyitva a fájlt).
- **Thumbnail**: `MediaDecoder.extractCoverImage()` → ha nincs, seek-létra
  **10% → 5s → 0s**, attemptenként max 200 packet demux, majd
  `AVSystemVideoRenderer.createCGImage(from:)` (`nonisolated static`, háttérszálról hívható).
- **`.ts` guard**: a `.ts` a macOS-en `public.mpeg-2-transport-stream`, de a gyakorlatban
  TypeScript. A `TransportStreamGuard` 377 bájtot olvas: ha `bytes[0] == 0x47 && bytes[188] == 0x47`
  valódi MPEG-TS, egyébként `throw` → a rendszer továbbmegy.

**Metadata overlay: NINCS.** A korábban tervezett `VideoInfoBar` (felbontás · kodek · fps ·
bitráta · HDR · hossz) **elvetve** — a felhasználó kérésére *(„Az egész VideoInfoBar overlayt"
vegyük le)*. Ezek az adatok a **Spotlight importeren** (§5.8) keresztül jutnak a userhez, a
Get Info panelben és a Finder ikon alatt — ugyanott, ahol az OS is mutatja őket `.mp4`-nél.
A bitráta továbbra is származtatott: `fileSize * 8 / duration` (a VidCore `VideoInfo`-ban
**nincs** `bitrate` mező).

> 📌 **Elvetett alternatíva:** a `QuickLookVideo` (QLVideo) v3 nem QuickLook extension, hanem
> **MediaExtension format reader** — beépül az AVFoundation-be, és onnantól minden AVKit-alapú
> felület (a rendszer QuickLook is) tud MKV-t. Felajánlva, **a felhasználó elvetette**:
> *„hagyjuk, mert nem működött a quicklook videonál a thumbnail, ha azt használtam"*.
> A mostani felállás jobb: nálunk a `.mkv` thumbnail bizonyítottan működik, amit a QLVideo v3
> épp feladott.

### 2. Markdown
swift-markdown `Document(parsing:)` → `MarkupWalker` → `NSAttributedString` → TextKit 2 `NSTextView`.
- Headingek: `.systemFont(ofSize:weight:)` létra + térköz.
- Kódblokk: `SyntaxHighlighter` + háttérszín (`NSTextBlock`/paragraph background).
- Táblázat: TextKit nem tud táblát → **monospace-igazított blokk** (pragmatikus, jól olvasható).
- Képek: `NSTextAttachment`, a fájl mellől relatív úton (`ImageIO`).
- Link: `.link` attribútum, de a navigáció **letiltva** (sandbox + biztonság).
- Matek/Mermaid: **nincs a scope-ban** → forráskódként jelenik meg. (Webview nélkül nincs KaTeX/Mermaid.)
- **Thumbnail: NINCS** (§0.2).

**Megvalósult (P5):** `MarkdownDocument` (front matter leválasztás, cím-kitalálás) →
`MarkdownAttributedBuilder` (saját rekurzív bejárás, nem `MarkupWalker`) → `MarkdownReaderView`.
Extra amit a terv nem említett: GitHub alert (`> [!NOTE]`) felismerés, task list `☑︎`/`☐`,
front matter külön dim monospace blokkban a szöveg fölött.
A kódblokk-highlight **be van kötve**: `Languages.spec(forLanguageName:)` az info stringből
(`\`\`\`swift`, `\`\`\`bash`, `\`\`\`postgres`…) → `SyntaxHighlighter.tokenize` → `CodePalette.dark`.
Ismeretlen vagy hiányzó info string esetén sima blokk marad — a nyelv kitalálása a testből
prózát színezne kódként.

### 3. Code
`SyntaxHighlighter` → `NSAttributedString` → `NSTextView` + `NSRulerView` sorszámokkal.
- Nyelvfelismerés: UTI → ext → **basename tábla** (`Makefile`, `Dockerfile`, `.env`, `.gitignore`, `Gemfile`, `Rakefile`, `Podfile`, `CMakeLists.txt`, `.bashrc`, `.zshrc`…).
- **Ez a catch-all csoport**: claimeli a `public.plain-text` + `public.text` + `public.data`-t.
  Runtime kapu: méret-limit + szöveg-szimat (lásd `05-UTI-CATALOG.md §4`).
- JSON/YAML/TOML: külön kezelés — összecsukható fa? **v1-ben nem**, csak highlight.
- Nagy fájl: cap 64 MB, 512 KB ablak + „truncated" jelzés.
- **Thumbnail: NINCS** (§0.2).

**Megvalósult (P6) — négy fájl a `QLAllKit/Groups/Code/`-ban:**

| Fájl | Mit ad |
|---|---|
| `LanguageSpec.swift` | deklaratív nyelvleírás: `keywords`/`types`/`literals` halmazok, `lineComments`, `blockComments` (`nests` flaggel), `strings` (`StringRule`: nyitó/záró, backslash escape, sorokon átívelés, `''` doubled-close), `caseInsensitiveKeywords`, `preprocessorPrefixes`, `identifierExtras`, `specialPrefixes` |
| `SyntaxHighlighter.swift` | generikus egy-passzos tokenizer **UTF-16 offszeteken** (mert az `NSAttributedString` is UTF-16 címzésű). Sorrend: whitespace fast path → preprocessor → line comment → block comment → string (leghosszabb nyitó nyer) → sigil special → szám (radix prefix, `_` group separator, exponens, suffix) → identifier/keyword. A `.plain` tokent nem emittálja |
| `Languages.swift` | 19 spec (`c`, `swift`, `java`, `csharp`, `go`, `rust`, `python`, `ruby`, `php`, `shell`, `lua`, `perl`, `javascript`, `css`, `markup`, `json`, `yaml`, `toml`, `sql`) + `byExtension` (~200 kiterjesztés) + `byBasename` + `byLanguageName` (a Markdown fenced-block info stringjéhez) |
| `LogHighlighter.swift` | sor-orientált **regex**-alapú, nem tokenizer — lásd §3b |

`CodeDocument` a kapu: `.DS_Store` kizárás, méret-check, nyelvfelismerés,
**`looksTextual(_:)` bináris-szimat** (NUL bájt → nem szöveg, kivéve BOM;
kontroll-karakter arány `< 1/20`), `TextFileReader.decode` CP1252-fallbackkel.
Minden elutasítás `throw` → a QuickLook továbblép a következő generátorra.

`CodeReaderView`: **nincs sortördés** (`widthTracksTextView = false`, vízszintes scroller) —
a tördelés elrontaná a sorszám-megfeleltetést és a szóközzel igazított kódot.
`LineNumberGutter: NSRulerView` (48pt) csak a látható glyph-tartományt rajzolja.
Paletta: Xcode dark (`CodePalette.dark`).

**Mérve:** `sample.swift` 12 ms, `sample.sql` 12 ms, `sample.log` 15 ms, `sample.py` 11 ms,
**`Dockerfile` 10 ms** (kiterjesztés nélküli, a basename táblán keresztül).

#### 3a. SQL — külön `LanguageSpec` ⭐

Felhasználói kérés. A generikus tokenizer SQL-specifikus specifikációval:
- **Kulcsszavak** (case-insensitive!): `SELECT INSERT UPDATE DELETE FROM WHERE JOIN LEFT RIGHT
  INNER OUTER FULL CROSS ON GROUP BY HAVING ORDER LIMIT OFFSET UNION ALL DISTINCT AS
  CREATE ALTER DROP TRUNCATE TABLE VIEW INDEX SEQUENCE TRIGGER FUNCTION PROCEDURE SCHEMA
  DATABASE CONSTRAINT PRIMARY FOREIGN KEY REFERENCES UNIQUE CHECK DEFAULT NOT NULL
  BEGIN COMMIT ROLLBACK TRANSACTION SAVEPOINT WITH RECURSIVE CASE WHEN THEN ELSE END
  IN EXISTS BETWEEN LIKE ILIKE IS AND OR ANY SOME CAST COALESCE NULLIF
  RETURNING UPSERT CONFLICT DO SET VALUES INTO GRANT REVOKE EXPLAIN ANALYZE VACUUM`
- **Típusok**: `INT INTEGER BIGINT SMALLINT SERIAL DECIMAL NUMERIC REAL DOUBLE FLOAT
  CHAR VARCHAR TEXT BLOB BOOLEAN BOOL DATE TIME TIMESTAMP TIMESTAMPTZ INTERVAL
  JSON JSONB UUID ARRAY ENUM`
- **Aggregátumok/függvények**: `COUNT SUM AVG MIN MAX ROW_NUMBER RANK DENSE_RANK
  OVER PARTITION LAG LEAD NOW CURRENT_DATE CURRENT_TIMESTAMP EXTRACT DATE_TRUNC`
- **Komment**: `--` sorvégi, `/* */` blokk
- **String**: `'...'` (`''` escape-pel), **idézett azonosító**: `"..."` és MySQL `` `...` ``
- **Szám**: decimális, `0x`, tudományos jelölés
- **Paraméter/placeholder**: `?`, `$1`, `:name`, `@var`, `#temp` — külön szín
- **Operátorok**: `= <> != < > <= >= || :: -> ->> @> <@ ?| ?&`

#### 3b. LOG — külön highlighter *mód* (nem nyelv) ⭐

Felhasználói kérés. A log fájl nem programnyelv → **sor-orientált**, mintázat-alapú
kiemelés, nem tokenizer. Külön `LogHighlighter` a `SyntaxHighlighter` protocol mögött.

Amit kiemel, sorrendben (első találat nyer az adott range-en):

| Elem | Minta | Stílus |
|---|---|---|
| **Log szint** | `FATAL` `CRITICAL` `CRIT` `ERROR` `ERR` `SEVERE` | **piros, bold** |
| | `WARN` `WARNING` | **sárga/narancs, bold** |
| | `INFO` `NOTICE` | **kék** |
| | `DEBUG` `TRACE` `VERBOSE` | **halvány szürke** |
| **Időbélyeg** | ISO-8601 (`2026-07-26T14:03:11.482Z`), `2026-07-26 14:03:11,482`, syslog (`Jul 26 14:03:11`), unix epoch, `[14:03:11]` | **teal, halványabb** |
| **Szint-jelölő zárójelben** | `[ERROR]`, `<warn>`, `(INFO)` | szint szerinti szín |
| **Logger/thread név** | `com.foo.Bar:123`, `[main]`, `[pool-2-thread-1]` | **lila** |
| **Stack trace sor** | `\tat com.foo.Bar.baz(Bar.java:42)`, `  File "x.py", line 10` | **piros háttér-tint, mono** |
| **Exception osztály** | `java.lang.NullPointerException`, `...Error:` | **piros, bold** |
| **HTTP metódus + státusz** | `GET` `POST` `PUT` `DELETE` `PATCH` · `2xx` zöld, `3xx` kék, `4xx` sárga, `5xx` piros | szín szerint |
| **URL / útvonal** | `https?://…`, `/usr/local/…` | **aláhúzott kék** |
| **IP / port** | IPv4, IPv6, `:8080` | **teal** |
| **UUID / hash** | `8-4-4-4-12`, `[0-9a-f]{32,64}` | **halvány szürke, mono** |
| **Idézett string** | `"…"` `'…'` | **zöld** |
| **Szám / mértékegység** | `142ms`, `3.4 MB`, `12%` | **borostyán** |
| **Beágyazott JSON** | `{…}` érvényes JSON | **a JSON `LanguageSpec`-kel highlightolva** (nested) |
| **Kulcs=érték** | `key=value`, `key: value` (logfmt) | kulcs lila, érték default |

Extra a log módban:
- **Nem monospace-ra kényszerítjük** a szöveget? → **Igen, monospace**, mert az igazítás számít.
- **Nincs sortördelés** (`isHorizontallyResizable`), vízszintes scroll — a log sorok hosszúak.
- **Nagy log**: a **fájl VÉGÉT** olvassuk, nem az elejét (a friss sorok érdekesek) →
  `FileHandle.seekToEnd` − 512 KB, majd az első részleges sor eldobása.
  Fejléc-jelzés: `… (utolsó 512 KB, N sor)`.
- **Thumbnail: NINCS** (§0.2) — az eredeti terv (utolsó 30 sor a Finder ikonon,
  hogy látszódjon a záró `ERROR`) elesett a thumbnail-politikával.

### 4. NFO
CP437 dekód (beépített `dosLatinUS`) → monospace `NSTextView`, fekete háttér, `lineHeight = 1.0`,
**font smoothing kikapcsolva** (különben a box-drawing karakterek közt rés van).
Ez a legegyszerűbb csoport → **ez lesz a smoke test** (§7 P1).

**Thumbnail — felhasználói döntés: „maga az ASCII art képként".**
Nem generikus dokumentum-ikon, nem szöveg-kivonat: a CP437 tartalom **CoreText-tel
kirajzolva** egy `CGContext`-be (fekete háttér, monospace, `lineHeight = 1.0`,
smoothing off), majd az így kapott `CGImage` a thumbnail. Így az ikon **maga az ASCII art**.
- Sorok: annyi, amennyi a thumbnail méretbe belefér (≈ első 25–40 sor, méret szerint).
- Fontméret: a **leghosszabb sor szélességéhez** skálázva, hogy a box-drawing ne csonkuljon.
- Nincs sortördelés — a NFO fix szélességű (jellemzően 80 kolumna).

**Megjegyzés:** ANSI escape kódok (`.ans` színek) **nincsenek támogatva** (felhasználói
döntés — ritka edge case). Az `.ans`/`.diz` fájlok a Code csoportba esnek.

### 5. Subtitle
SwiftSubtitles (dagronf, MIT) → `[Cue]` → `NSTableView`: `#` | `kezdet → vég` | `szöveg`.
ASS/SSA esetén a styling tagek megjelenítése (nem interpretálása).
**Thumbnail: NINCS** (§0.2 — felhasználói döntés).

**Megvalósult (P3):** `SubtitleDocument` (`TextFileReader.decode` CP1252-fallbackkel, majd
`Subtitles(content:expectedExtension:)`) → `SubtitlePreviewRenderer` / `SubtitleTableView`.
Fejléc: `"SRT · 842 cues · 1:47:22"`. A többsoros cue ` · `-tel egy sorba fűzve.
⚠️ A SwiftSubtitles-nek **nincs `.smi`/`.sami`/`.idx` codere** → azok kimaradtak.
Támogatott: SRT, VTT, SBV, SUB (MicroDVD, r/o), LRC, TTML, SSA (r/o), ASS (r/o), CSV, PodcastsIndex JSON.
A `.vtt` (`org.w3.webvtt`) **nem vehető át** (Apple core UTI), de közvetlenül claimelve **nyer** —
mert csak `public.text`-re conformál, nem a szűkebb `public.plain-text`-re (mért, lásd docs/05 §0).

### 6. Archive
`libarchive` a rendszerből (`/usr/lib/libarchive.2.dylib`) → `LibArchive.swift` → `NSOutlineView` fa.
Kolumnák: **Name | Size | Mode | Modified**. Fejléc-sáv:
`"ZIP · 214 files, 18 folders · 4.2 MB on disk, 11.8 MB unpacked · 36% smaller"`.
- **Thumbnail: NINCS** (§0.2). A `.cbz`/`.cbr` borító-terv ezzel elesett — a fájlok
  továbbra is a fa-nézetben nyílnak.

**Megvalósult (P7):** `ArchiveDocument` — `LibArchive.list(at:)` → fa-építés, ami
**szintetizálja a hiányzó köztes könyvtárakat** (sok archívum `src/main.c`-t listáz `src/` nélkül),
görgeti a `totalSize`-t mélység-előbb, és Finder-sorrendben rendez
(könyvtárak előre, `localizedStandardCompare`). `entryLimit = 20 000`.
`expandTopLevel()` addig nyit lefelé, amíg egy könyvtár az egyetlen gyerek
(minden release tarball egy `foo-1.2.3/` mappa mélyen van).
**Mérve:** `_.7z` 24 ms, `_.rar` 24 ms, `_.tar.gz` 24 ms, `_.iso` 69 ms, `_.deb` 24 ms, `_.jar` 24 ms.

⚠️ **Nem EPUBKit, hanem ugyanaz a `LibArchive`** — a `CLibArchive` clang module
(`QLAllKit/Vendor/libarchive/module.modulemap`, benne `link "archive"`) az SDK
`usr/lib/libarchive.tbd` stubján keresztül. **Bridging header nem használható**,
mert a `QLAllKit` framework target `DEFINES_MODULE`-lal; a `SWIFT_INCLUDE_PATHS`
ezért **projekt-szinten** van a `Config.xcconfig`-ban (minden target, ami linkeli a
`QLAllKit`-et, fel kell tudja oldani a `CLibArchive` függőséget).

### 7. EPUB
- Preview: bal oldalon **TOC** (`NSOutlineView`), jobb oldalon a fejezet
  (`XHTMLAttributedBuilder`: `XMLParser` → részhalmaz `p, h1-h6, em, strong, ul/ol/li, img, blockquote, a, br, hr, code, pre` → `NSAttributedString`).
- **Thumbnail: NINCS** (§0.2 — az Apple Books már a borítót rajzolja, 24:0 mérés).

**Megvalósult (P4) — EPUBKit HELYETT saját parser + `LibArchive`:**
`META-INF/container.xml` → OPF út → `PackageParser` (`XMLParser`, namespace-aware:
`dc:title/creator/publisher/language/date/identifier`, manifest, spine, nav/NCX kiválasztás,
cover azonosítás `properties="cover-image"` → `<meta name="cover">` → első `image/*` „cover” névvel)
→ `NavigationParser` (EPUB3 `<nav epub:type="toc">` `<ol>`/`<li>` mélység-követéssel,
EPUB2 NCX `<navPoint>`) → minden spine dokumentum egy `LibArchive.extract` passzban.
Az EPUBKit SPM dep így megspórolva (a `LibArchive`-ra a P7 miatt úgyis szükség volt).

**Három bug javítva a felhasználói visszajelzés után** *(„miért nem ugrik oda tartalomhoz,
ha a tocban kiválasztom a fejezetet, miért nem lehet görgetni benne?”)*:
1. **Görgetés** — hiányzott a text container geometria: `isVerticallyResizable = true`,
   `isHorizontallyResizable = false`, `autoresizingMask = [.width]`,
   `textContainer.widthTracksTextView = true`, `containerSize.height = .greatestFiniteMagnitude`.
   Nélkülük a text view a clip view méretén marad és a panel egyszerűen nem gördül.
2. **TOC-horgony** — a `XHTMLAttributedBuilder.build` most `Rendered { text, anchors: [String: Int] }`-t
   ad vissza; a delegate a `didStartElement` **switch UTÁN** rögzíti az `id`/`name` attribútumot
   (hogy az offszet az elem saját szövegére essen, ne a blokk-törés újsorára).
   A `show(path:fragment:)` a rendert csak fájlváltáskor építi újra, de a fragment-görgetést
   mindig elvégzi (`ensureLayout` → `glyphRange` → `boundingRect` → `contentView.scroll(to:)`).
3. **TOC kinyitás** — az `expandItem(nil, expandChildren: true)` no-op volt nulla soros
   outline-on; most `reloadData()` **először**, majd rekurzív `expandAll()`.

`fb2`: **nincs implementálva** (a `se.parotid.bookpreview.fb2` harmadik feles UTI-ja alatt van).

### 9. Torrent — ⤴️ visszakerült a scope-ba (2026-07-27), tervezve
Felhasználói kérés: „torrenthez is legyen plugin és jelenítsük meg a fájlokat benne
mint az archive-nál".

`org.bittorrent.torrent` **szabad UTI** (`[public.item, public.data]`) — sem legacy
`.qlgenerator`, sem Apple `.secure` thumbnail extension nem claimeli, tehát
közvetlenül claimelhető, nem kell saját exported UTI.
Az egyetlen konkurens a `org.m0k.transmission.QuickLookExtension` (4.1.3) →
`pluginkit -e ignore`-ral tiltjuk, az appot **nem** töröljük.

Parser: `torrent-preview/QuickLookTorrentPreviewExtension/BencodeDecoder.swift`
(**byte-range-tracking** bencode — a nyers `info` dict bájtjait SHA-1-ezzük, nem
újrakódolva) + `TorrentParser.swift` + CryptoKit `Insecure.SHA1`.
Megjelenítés: ugyanaz az `NSOutlineView` mint az Archive-nál, valódi könyvtárfa a
lapos `path` komponens-listákból szintetizálva (`ArchiveDocument.buildTree` mintája).
Fejléc-sáv: név, fájlszám, össz méret, info hash, **magnet link**, trackerek,
piece size, creation date, created by, comment, private flag.

Preview only, nincs thumbnail. Részletes terv: `08-CONTINUATION-PLAN.md §5.1`.

---

### 8. Spotlight metadata (P8) — a Finder „Show item info" sora

**Nem QuickLook feature**, de a felhasználó kifejezetten kérte: a Finder
**View Options → Show item info** sora (az ikon ALATT: `00:03:24`) és a Get Info panel
kizárólag Spotlight-attribútumokból (`kMDItemDurationSeconds` stb.) táplálkozik.
`.mp4`-nél az Apple `/System/Library/Spotlight/CoreMedia.mdimporter`-e tölti ki; `.mkv`-nél
senki. Ezért a Video csoport kapott egy **legacy `.mdimporter` CFPlugIn**-t.

Termék: `QLAll.app/Contents/Library/Spotlight/QLAllVideoMetadata.mdimporter`
(XcodeGen: `type: bundle` + `WRAPPER_EXTENSION: mdimporter`, a host app copy-files phase-e
`destination: wrapper, subpath: Contents/Library/Spotlight`).

Felépítés:
- **`main.c`** — generikus CFPlugIn COM glue (saját kézzel írva, nem a GPL-2+ QLVideo másolata):
  `MDImporterInterfaceStruct` vtable, `QueryInterface`/`AddRef`/`Release`, és az exportált
  `MetadataImporterPluginFactory`.
- **`GetMetadataForFile.swift`** — `@_cdecl("GetMetadataForFile")` → `DarwinBoolean`,
  a `CFMutableDictionary`-t `NSMutableDictionary`-ként tölti.
- **`VideoSpotlightImporter.attributes(forFileAt:)`** (a `QLAllVideoKit`-ben, közös a modern
  `CSImportExtension` úttal) — VidCore header-demux, majd:
  `kMDItemDurationSeconds`, `kMDItemPixelWidth/Height/PixelCount`, `kMDItemBitsPerSample`,
  `kMDItemTotalBitRate` (**kbps**), `kMDItemCodecs`, `kMDItemMediaTypes`,
  `kMDItemAudioSampleRate`, `kMDItemAudioChannelCount`, `kMDItemLanguages`.

**Két buktató, ami órákat vitt el (részletesen: `99-KNOWN-ISSUES.md` ISSUE-6):**
1. `CFPlugInDynamicRegistration` értéke **string `"NO"`**, NEM `<false/>` boolean — a CFPlugIn
   loader stringként olvassa. (Az Apple saját importerei is így írják.) Kell mellé
   `CFPlugInUnloadFunction` = `""` is.
2. `LD_RUNPATH_SEARCH_PATHS` = **`@loader_path/../../../../../Frameworks`**, NEM
   `@executable_path/...`. Egy `.mdimporter` plug-in bundle, amit más processz
   (`mdworker`, `mdimport`, Finder) tölt be — az `@executable_path` *annak* a binárisára
   oldódna. **Általános szabály minden `CFPlugIn`/`dlopen`-elt bundle-re.**

UUID-k: `CFPlugInTypes` kulcsa a fix `kMDImporterTypeID` = `8B08C4BF-415B-11D8-B3F9-0003936726FC`,
a saját factory UUID `531EB10C-C991-4B32-BA4B-23E530164484`.
`LSItemContentTypes` / `CFBundleDocumentTypes`: kizárólag a 14 saját `dev.local.qlall.video.*`
típus (a rendszer-típusokat az Apple importere kezeli).

**Tesztelés:** `mdimport -t -d2 <file>` — kiírja hogy `with plugIn <path>` vagy `with no plugIn`,
és felsorolja a visszaadott attribútumokat. (`-d3` a maximum debug szint.) Ellenőrzés:
`mdls -name kMDItemDurationSeconds <file>`.

A modern **`CSImportExtension`** appex (`dev.local.qlall.video.spotlight`) is a bundle-ben van,
és a rendszer felismeri (`mdimport -e`), de az a **CoreSpotlight *search* indexbe** dolgozik,
nem a fájl-metadata indexbe — `mdls`-ben és a Finder item info-ban soha nem látszik.
Ártalmatlan, bent marad.

## 6. Build, aláírás, telepítés

### `Config.xcconfig`
```
CODE_SIGN_IDENTITY = -            // ad-hoc: nincs 7 napos lejárat, nincs team kell
CODE_SIGN_STYLE = Manual
DEVELOPMENT_TEAM =                // ÜRES
ENABLE_APP_SANDBOX = YES          // ⚠️ KÖTELEZŐ — kikapcsolva a preview csendben elhal
ENABLE_HARDENED_RUNTIME = YES
MACOSX_DEPLOYMENT_TARGET = 26.0
SWIFT_VERSION = 6.0
PRODUCT_BUNDLE_IDENTIFIER = dev.local.qlall
```

### Entitlements (minden appex)
```xml
com.apple.security.app-sandbox                    true
com.apple.security.files.user-selected.read-only  true
com.apple.security.assets.movies.read-only        true
com.apple.security.files.downloads.read-only      true
```
**Nincs** `network.client` (nem telefonálunk haza — az Unfold ezt teszi).
**Nincs** App Group → lásd §6.1.

### 6.1 Settings: v1-ben NINCS

Az App Group (`com.apple.security.application-groups`) **fizetős dev accountot igényel** —
ezt a `MermaidViewer/LESSONS_LEARNED.md` dokumentálja. Enélkül nincs megosztott
`UserDefaults` az app és a 16 appex között (mindegyiknek külön sandbox containere van).

→ **v1: nincs settings UI, a defaultok a `QLAllKit`-be vannak égetve** (`Theme.swift`).
Ez összhangban van a „metaadatok nem fontosak" minimalizmussal.
Később kipróbálható, hogy ad-hoc signinggel egy team-prefix nélküli app group működik-e.

### `Makefile`
```make
build:    xcodegen generate && xcodebuild -scheme QLAll -configuration Release build
install:  cp -R build/QLAll.app /Applications/
reload:   qlmanage -r && qlmanage -r cache && killall -q QuickLookUIService thumbnaild || true
status:   pluginkit -mAvvv -p com.apple.quicklook.preview | grep qlall; \
          pluginkit -mAvvv -p com.apple.quicklook.thumbnail | grep qlall
logs:     log stream --predicate 'subsystem CONTAINS "qlall"' --level debug
enable:   for id in $(EXT_IDS); do pluginkit -a /Applications/QLAll.app/Contents/PlugIns/$$id.appex; done
```

### Fejlesztői ciklus
```bash
make build install reload
# preview teszt (a Finder cache-t kerülve):
qlmanage -p ~/Desktop/test.md
# thumbnail teszt:
qlmanage -t -s 512 -o /tmp ~/Desktop/test.md
# mi fut valójában:
log stream --predicate 'process == "QuickLookUIService" OR process == "thumbnaild"'
```

⚠️ **Konkurencia-teszt**: mielőtt a mi Markdown extensionünket teszteljük, ki kell kapcsolni
az Unfoldét, különben nemdeterminisztikus, melyik nyer:
```bash
pluginkit -e ignore -i gg.flew.unfolded.qlmarkdown
```

---

## 7. Fejlesztési fázisok

Sorrend elve: **először a teljes pipeline bizonyítása a legkisebb csoporttal**, aztán érték szerint.

| Fázis | Mit | Miért itt | Kimenet |
|---|---|---|---|
| **P0** | VidPreview + VidCore build zöldre: `mv VidCore.framework VidCore`, `brew install nasm meson ninja pkg-config`, `Scripts/build-ffmpeg.sh`, team ID kivétele | A toolchain validálása + egy **működő thumbnail extension** tanulmányozása | `VidPreview.app` fordul és megy |
| **P1** | `ql-all` skeleton: XcodeGen + Makefile + ad-hoc signing + `QLAllKit` + host app + **NFO preview & thumbnail** | A legegyszerűbb renderer (CP437 → monospace). Ez bizonyítja: build, aláírás, regisztráció, engedélyezés, **preview ÉS thumbnail** | 2 appex fut, `.nfo` ikon renderel |
| **P2** | **Video** | ⭐ Felhasználói prioritás. A P0 már megépítette a VidCore-t, a VidPreview 80%-ot ad | kétsávos player + transport bar + seek-létra thumbnail |
| **P8** | **Spotlight** | Soron kívül, felhasználói kérésre: a Finder „Show item info" sora | `QLAllVideoMetadata.mdimporter` |
| **P3** | **Subtitle** | Kicsi, SwiftSubtitles mindent visz. Logikailag a videó párja | 8 formátum, preview only |
| **P4** | **EPUB** | TOC + fejezet-olvasó | libarchive + saját OPF/NCX parser |
| **P5** | **Markdown** | Nagy érték; a `MarkdownAttributedBuilder` a fő munka | GFM táblákkal, alertekkel |
| **P6** | **Code** | A legnagyobb felület (SQL + Log mód + catch-all + basename tábla) | ~200 kiterjesztés + `Makefile`/`.env` |
| **P7** | **Archive** | Közepes, a `LibArchive.swift` a P4-ből már megvolt | 43 UTI, fa-nézet |

### ✅ Állapot: MIND A NYOLC FÁZIS KÉSZ (2026-07-27)

10 appex + 1 `.mdimporter` telepítve és `pluginkit`-ben engedélyezve:

```
+ dev.local.qlall.archive.preview     + dev.local.qlall.code.preview
+ dev.local.qlall.epub.preview        + dev.local.qlall.markdown.preview
+ dev.local.qlall.nfo.preview         + dev.local.qlall.nfo.thumbnail
+ dev.local.qlall.subtitle.preview    + dev.local.qlall.video.preview
+ dev.local.qlall.video.spotlight     + dev.local.qlall.video.thumbnail
```

Mért render-idők (`qlmanage -p`, illetve `make finder-test`):
`.nfo` 7 ms · `.mkv` preview 29–119 ms / thumbnail 46 ms @100×56 ·
`.srt` 8 ms · `.epub` 13 ms · `.md` 11 ms · `.swift` 12 ms · `.log` 15 ms ·
`Dockerfile` 10 ms · `_.7z` 24 ms · `_.iso` 69 ms.

> **Sorrend indoklása** (felhasználói döntés): P1 a pipeline bizonyítása a legkisebb
> csoporttal; onnantól a napi használat szerinti érték. A P5 Markdown a P6 Code
> `SyntaxHighlighter`-ét használná kódblokkokhoz → P5-ben a kódblokk **egyszerű monospace
> háttérszínes blokk**, majd P6 után visszamenőleg bekapcsoljuk a highlightot.
> A P1 után minden fázis **független**, átrendezhető.
> *Utólag:* a P5 Markdown kódblokk-highlightja a P6 után **be lett kötve** (§5.2),
> és a P8 Spotlight a P2 után jött be soron kívül.

---

## 8. Tesztelés

- **Minta-fájlok**: `QLArchives/test/` 31 archívum,
  `QLCodec/sample.mkv`, `MermaidViewer` mmd-k. Ezekhez kell még: `.nfo`, `.epub`, feliratok, kódfájlok.
- **Unit tesztek** a `QLAllKit`-re: parser/highlighter/detector — appex nélkül futnak, gyorsak.
- ⚠️ **`qlmanage -t` NEM használható** thumbnail-teszteléshez: a legacy generator útvonalon
  megy, a `.appex` thumbnail extensionöket meg sem hívja, és mindig a rendszer renderét adja.
  Ugyanígy haszontalan a `QLThumbnailGenerator.generateBestRepresentation` saját CLI-ből.
  **Az egyetlen érvényes thumbnail-tesztelő a Finder ikon-nézet** → `make finder-test F=<fájl>`.
  A cache **tartalom-hash** alapú, ezért a target minden futáskor módosítja a másolatot.
- **Kézi preview**: `qlmanage -p <fájl>` (ez bizonyítottan a modern preview appexet hívja),
  vagy Finderben Space.
- **`make logs`** a `log stream`-hez; a `com.apple.quicklook.ThumbnailsAgent` naplója
  megmutatja melyik extension bundleID indult el és miért hasalt el.
- **Snapshot tesztek a thumbnailekre**: `ThumbnailPlan.draw` → PNG → referenciakép diff. *(Még nincs megírva.)*

---

## 9. Ismert korlátok, amiket tudatosan elfogadunk

| Korlát | Ok |
|---|---|
| Nincs KaTeX / Mermaid / Vega render | Webview nélkül nincs → forráskódként jelenik meg. Nincs a scope-ban. |
| Markdown táblázat monospace-igazított, nem igazi HTML tábla | TextKit nem tud táblát. Olvashatóság megvan. |
| Nincs settings UI | App Group fizetős accountot igényel. |
| A QuickLook ablakcíme nem állítható | Platform-korlát → a metainfó a saját view-ba renderel. |
| `.ts` ütközés (TypeScript vs MPEG-2 TS) | Tartalom-szimattal kezelve, nem UTI-val. |
| Ha két extension ugyanazt a UTI-t claimeli **ugyanazon a ponton**, a győztes nemdeterminisztikus | Platform-korlát. Ezért kellett a konkurens Unfold/QuickNFO appexeket kikapcsolni. |
| **Nincs thumbnail** a Subtitle / Markdown / Code / Archive / EPUB csoportnál | §0.2 — vagy nincs értelme, vagy (EPUB) az Apple Books már megcsinálja. |
| **A `.mp4`/`.mov`/`.avi`/`.webm`/`.wmv`… nem kap tőlünk sem previewt, sem thumbnailt** | ISSUE-4/5: ezekre a macOS-nek beépített UTI-ja van, amit a legacy `Movie.qlgenerator` és az Apple `AudiovisualThumbnailExtension` birtokol. Csak a 14 saját-UTI-s konténer a miénk (`.mkv`, `.mk3d`, `.divx`, `.vob`…). |
| Egy saját exported UTI **elveszíti a szemantikus umbrellát** (`public.movie`, `public.plain-text`) | Ez az ár a thumbnailért. Következmény: Spotlight `kMDItemContentTypeTree`, Finder „Kind", esetleg default-app reset. |
| Nincs `.smi` / `.sami` / `.idx` felirat, nincs `.fb2` | A SwiftSubtitles-nek nincs codere rájuk; az fb2 harmadik feles UTI alatt van. |
| ~~Nincs Spotlight / metadata importer~~ | **Revideálva 2026-07-27**: a Video csoport kapott egyet (§5.8), mert a Finder „Show item info" sora csak onnan táplálkozik. A többi csoportnál továbbra sincs. |
