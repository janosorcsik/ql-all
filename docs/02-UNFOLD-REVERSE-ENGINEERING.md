# Unfold.app 2.7.3 — teljes visszafejtés

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

`/Applications/Unfold.app` — a felhasználó szerint *„ez amúgy tetszik, ahogy működik,
de pár dolog nincsen benne, mint a többiben"*. Ez a **referencia-architektúra**.

> **TL;DR:** Swift/SwiftUI + WKWebView. **12 szinte üres `.appex` shim** (mind 140 KB, egyetlen
> sor kód), amik egy közös, kövér **`UnfoldPreviewKit.framework` (8.2 MB)** osztályát öröklik.
> **362 UTI**-t claimel, köztük a catch-all **`public.data`**-t. Zárt forrású, fizetős,
> notarizált Developer ID app Sparkle updaterrel és Ed25519 licencszerverrel.
> **Nulla thumbnail extension.**

---

## 1. Bundle szerkezet

```
/Applications/Unfold.app                          24M
└── Contents
    ├── Info.plist                                8.0K
    ├── embedded.provisionprofile                 16K
    ├── MacOS/Unfold                              2.8M
    ├── Resources/                                2.1M
    │   ├── Assets.car                            2.0M
    │   ├── UnfoldIcon.icns                       33.9K
    │   ├── Acknowledgments.txt
    │   ├── license_public.pem                    113B   (Ed25519 pubkey)
    │   └── Defaults_Defaults.bundle/             (sindresorhus/Defaults)
    ├── Frameworks/                               17M
    │   ├── Sparkle.framework                     (+Autoupdate, Updater.app, 2 XPC, 38 .lproj)
    │   └── UnfoldPreviewKit.framework            8.2M binary + 4.5M JS/CSS + KaTeX fontok
    └── PlugIns/                                  2.1M  (12 × .appex, mind 140 KB)
```

**Nincs**: harmadik féltől való dylib, `.so`, bundle-özött CLI bináris, helper executable,
`.nib`/`.xib`/`.storyboard`, `.lproj` (angol-only), WASM.

## 2. A 12 preview extension

| .appex | Bundle ID | `QLSupportedContentTypes` db | imported UTI db |
|---|---|---:|---:|
| SourceCodeQuickLookPreview | `gg.flew.unfolded.qlcode` | **240** | 7 |
| PlainTextQuickLookPreview | `gg.flew.unfolded.qltext` | 27 | 10 |
| LaTeXQuickLookPreview | `gg.flew.unfolded.qllatex` | 23 | 2 |
| MarkdownQuickLookPreview | `gg.flew.unfolded.qlmarkdown` | 22 | 1 |
| SubtitleQuickLookPreview | `gg.flew.unfolded.qlsubtitle` | 17 | 10 |
| ArchiveQuickLookPreview | `gg.flew.unfolded.qlarchive` | 15 | 6 |
| ComicBookQuickLookPreview | `gg.flew.unfolded.qlbook` | 8 | 6 |
| TabularQuickLookPreview | `gg.flew.unfolded.qltabular` | 3 | 1 |
| TorrentQuickLookPreview | `gg.flew.unfolded.qltorrent` | 3 | 1 |
| WebArchiveQuickLookPreview | `gg.flew.unfolded.qlwebarchive` | 2 | 1 |
| ApplicationQuickLookPreview | `gg.flew.unfolded.qlapp` | 1 (`com.apple.application-bundle`) | 0 |
| FolderQuickLookPreview | `gg.flew.unfolded.qlfolder` | 1 (`public.folder`) | 0 |

Mindegyikre igaz:

```
NSExtensionPointIdentifier = com.apple.quicklook.preview     ← mind a 12
NSExtensionPrincipalClass  = <ModuleName>.PreviewViewController
QLIsDataBasedPreview       = false
QLSupportsSearchableItems  = false
QLNeedsToBeRunInMainThread = (nincs)
QLThumbnailMinimumDimension= (nincs)
EXAppExtensionAttributes   = (nincs)
LSMinimumSystemVersion     = 15.6      DTSDKName = macosx27.0
CFBundlePackageType        = XPC!
UNFOLDAppGroupIdentifier   = group.gg.flew.unfolded
```

### A teljes UTI-listák kinyerése (ne másold kézzel!)

```bash
U=/Applications/Unfold.app
plutil -p "$U/Contents/Info.plist"
for a in "$U"/Contents/PlugIns/*.appex; do
  echo "===== $(basename "$a")"
  plutil -p "$a/Contents/Info.plist"
done
# csak a QLSupportedContentTypes:
for a in "$U"/Contents/PlugIns/*.appex; do
  echo "===== $(basename "$a")"
  plutil -extract NSExtension.NSExtensionAttributes.QLSupportedContentTypes json -o - \
    "$a/Contents/Info.plist" | jq -r '.[]'
done
```

## 3. Main app Info.plist

```
CFBundleIdentifier         gg.flew.unfolded
CFBundleShortVersionString 2.7.3      CFBundleVersion 19
LSMinimumSystemVersion     15.6
LSApplicationCategoryType  public.app-category.utilities
DTSDKName                  macosx27.0     (Xcode 27 / macOS 26 SDK)
CFBundleURLSchemes         ["unfold"]     (OAuth callback)
SUFeedURL                  https://flew.gg/unfold/appcast.xml
SUPublicEDKey              sQtyLh8ArJ0nj7IAsnRgeomTL0zJTq9oRKd6FnkTUOo=
UNFOLDLicenseServerBaseURL https://flew.gg
```

> ⚠️ **A main app NEM deklarál `CFBundleDocumentTypes`-t és NEM deklarál
> `UTExportedTypeDeclarations`-t.** Szándékos: az Unfold soha nem állítja, hogy *megnyitni*
> tud fájlt, így nem szennyezi az „Open With" menüt. Minden típus-claim **per-appex**
> történik `UTImportedTypeDeclarations` + `QLSupportedContentTypes` párral.

A main app csak 4 `UTImportedTypeDeclarations`-t hoz: `org.json.jsonc` (jsonc),
`org.json5.json5` (json5), `org.jsonlines.jsonl` (jsonl), `org.jsoncanvas.canvas` (canvas).

## 4. Aláírás és entitlements

```
Identifier      = gg.flew.unfolded
Format          = app bundle with Mach-O universal (x86_64 arm64)
CodeDirectory   flags=0x10000(runtime)              ← hardened runtime
Authority       = Developer ID Application: Jacob Rizzo (UXDS8WGFWL)
TeamIdentifier  = UXDS8WGFWL
Notarization    = stapled
spctl           = accepted / Notarized Developer ID
lipo -archs     = x86_64 arm64   (minden binárison, kivétel nélkül)
```

Entitlements → lásd `01-PLATFORM-CONSTRAINTS.md` §4.

## 5. Implementációs technológia

**100% Swift + SwiftUI.** Nincs Electron, nincs JS runtime; a JS az *tartalom* a WKWebView-ban.

| Bináris | `otool -L` lényeg |
|---|---|
| `MacOS/Unfold` | AuthenticationServices, Security, CryptoKit, Combine, SwiftUI, AppKit, Sparkle. **NEM linkel WebKit-et és QuickLookUI-t** — ez csak a settings/licenc shell. |
| `UnfoldPreviewKit.framework` | `libz.1.dylib`, **WebKit**, Quartz, ImageIO, QuartzCore, AppKit, SwiftUI, Combine, CryptoKit, Security, `libswiftQuickLookUI.dylib` |
| minden `.appex` | `libz`, `@rpath/UnfoldPreviewKit.framework`, Foundation, `libswiftQuickLookUI.dylib` |

**Amit NEM linkel:** AVFoundation (0 találat), AVKit, ffmpeg, PDFKit, tree-sitter,
sourcekit, Splash, Chroma, pygments, libarchive (link-time).

### libarchive: `dlopen`-nel, nem linkelve

Privát osztály **`PreviewLibArchiveRuntime`** futásidőben `dlopen`-eli a **rendszer** libarchive-ot:

```
/usr/lib/libarchive.2.dylib
/usr/lib/libarchive.dylib
```

Dinamikusan feloldott szimbólumok: `archive_read_new`, `archive_read_support_filter_all`,
`archive_read_support_format_all`, `archive_read_open_filename`, `archive_read_next_header`,
`archive_read_data`, `archive_read_data_skip`, `archive_read_free`, `archive_read_set_options`,
`archive_entry_pathname`, `archive_entry_size`, `archive_entry_filetype`,
`archive_entry_mtime`, `archive_error_string`.

Miért: nem kell bundle-özni (méret) és nem kell library-validation kivétel.
Emellett van egy saját ZIP central-directory olvasó is (`centralDirectorySignature`,
`eocdSignature`, `zip64EOCDSignature`, `zip64EOCDLocatorSignature`) + a **Zip/MiniZip**
Swift package a gyors ZIP útra.

> Megjegyzés: a `QLArchives` projekt ugyanezt eleganciábban teszi —
> SDK-beli `usr/lib/libarchive.tbd` link-time linkelés + vendorolt `archive.h`.
> Lásd `04-DEPENDENCIES.md`.

### Bundle-özött Swift package-ek (`Acknowledgments.txt`-ből)

| Package | Licenc |
|---|---|
| swift-markdown (swiftlang) | Apache-2.0 w/ RLE |
| swift-cmark (swiftlang) | BSD-2-Clause |
| swift-syntax (swiftlang) | Apache-2.0 w/ RLE |
| Defaults (sindresorhus) | MIT |
| AEXML (tadija) | MIT |
| Zip (marmelroy) | MIT |
| MiniZip (nmoinvaz, via Zip) | zlib |
| EPUBKit (Witek Bobrowski) | MIT |
| Sparkle | MIT |

`cmark_` 56× a stringekben → cmark-gfm statikusan bent van.

### Bundle-özött JS/CSS/font (`UnfoldPreviewKit.framework/Resources`, 4.5 MB)

| Fájl | Méret |
|---|---:|
| `mermaid.min.js` | **2.8 M** |
| `highlight.min.js` | **1.0 M** (Highlight.js **v11.11.1, mind a 192 nyelv**) |
| `katex.min.js` | 263.6 K |
| `markdown-it.min.js` | 120.7 K (**14.1.0**) |
| `latex-preview.js` | 30.9 K |
| `markdown-preview.js` | 26.2 K |
| `katex.min.css` | 22.9 K |
| `nbconvert.js` | 20.8 K (Jupyter → HTML) |
| `markdown-it-katex.js` | 17.3 K (@vscode/markdown-it-katex) |
| `epub-preview.js` | 12.9 K |
| `code-preview.js` | 10.8 K |
| `mermaid-standalone.js` | 5.9 K |
| `markdown-source-preview.js` | 5.8 K |
| `code-preview.css` / `notebook-preview.css` / `markdown-preview.css` / `epub-preview.css` | 5.9 / 5.5 / 5.0 / 4.9 K |
| `latex-preview.css`, `markdown-it-task-lists.min.js`, `fb2-preview.css`, `mermaid-standalone.css` | 3.0 / 2.6 / 2.2 / 1.6 K |
| `highlight-dark.css` / `highlight-light.css` | 1.3 K each (saját téma) |
| `mermaid-preview.css`, `shared-main.css`, 2 SVG ikon | <1 K |
| **KaTeX fontok** | 60 fájl (20 face × ttf/woff/woff2) |

`code-preview.js` felfedi a kód-pipeline-t: viewport-vezérelt inkrementális kiemelés,
`HIGHLIGHT_PASSES = [0, 1, -1, 2, -2]`, `HIGHLIGHT_BATCH_SIZE = 48`
→ a látható blokkot festi először, majd kifelé terjed. Óriási fájlok is azonnal megjelennek.

---

## 6. ⭐ Az architektúra — ezt vesszük át

### Vékony shim + egy kövér framework

Minden `.appex` bináris **pontosan egy osztályt** tartalmaz, semmi mást:

```objc
_TtC26SourceCodeQuickLookPreview21PreviewViewController
  ↳ superclass: _OBJC_METACLASS_$_UnfoldPreviewKit.PreviewHostController
  methods: initWithNibName:bundle:, initWithCoder:     (csak ez a kettő)
```

Azaz szó szerint:

```swift
class PreviewViewController: PreviewHostController {}
```

### `UnfoldPreviewKit.PreviewHostController` (az egyetlen exportált osztály)

`QLPreviewingController` conformance. Demangolt szimbólumok:

```
PreviewHostController.preparePreviewOfFile(at: URL) async throws -> ()
static PreviewHostController.previewScope.getter
PreviewHostController.copy(Any?) -> ()
```

Privát helperek:

```
acquireAccess(for: URL) -> URL
applyWindowSizeSettings()
clearCurrentPreview()
configureWindowObservationIfNeeded()
copyPreviewSelection(sender:source:) -> Bool
currentChildController
currentPreviewURL
firstSelectedTextView(in: NSView) -> NSTextView?
firstWebView(in: NSView) -> WKWebView?
hasSelectedText(NSTextView) -> Bool
```

### `PreviewScope` — `OptionSet`, 13 érték

```
all, application, archive, comicBook, folder, latex, markdown,
plainText, sourceCode, subtitle, tabular, torrent, webArchive
+ .allowed, .fallback
```

A statikus `previewScope` getter **futásidőben a host extension identitásából** dolgozik
(a base class beolvassa a saját bundle-jét) → minden appex ingyen megkapja a scope-ját,
nulla kódírás nélkül.

### `PreviewRoute` — `CaseIterable` enum, kiválasztja a konkrét renderert

A 17 konkrét view controller a frameworkben:

| Renderer osztály | Technológia |
|---|---|
| `ApplicationPreviewViewController` | natív AppKit |
| `ArchivePreviewViewController` | natív `NSOutlineView` + libarchive/Zip |
| `CodePreviewViewController` | **WKWebView** + highlight.js |
| `ComicPreviewViewController` | natív (ImageIO, page + thumbnail view) |
| `EPUBPreviewViewController` | **WKWebView** + EPUBKit |
| `FolderPreviewViewController` | natív `NSOutlineView`/`NSTableView` |
| `JSONPreviewViewController` | **natív** (saját `JSONCParser`, lazy line materializer) |
| `LatexPreviewViewController` | **WKWebView** + KaTeX |
| `LicenseBlockedPreviewViewController` | SwiftUI paywall |
| `MarkdownPreviewViewController` | **WKWebView** + markdown-it / swift-markdown |
| `MermaidPreviewViewController` | **WKWebView** + Mermaid |
| `NotebookPreviewViewController` | **WKWebView** + nbconvert.js |
| `SRTPreviewViewController` | natív + `SRTSyntaxHighlighter` |
| `TabularTextPreviewViewController` | natív `NSTableView` + `TabularFileChunkProvider` |
| `TextPreviewViewController` | natív `NSTextView` (`ContentTextView`) |
| `TorrentPreviewViewController` | natív `NSOutlineView` + bencode parser |
| `WebArchivePreviewViewController` | **WKWebView** |

### További belső osztályok (érdemes ismerni)

```
PreviewArchiveScanner, PreviewLibArchiveRuntime, PreviewHierarchyNode,
FolderHierarchyProgressiveScanner, FolderIconCache,
JSONCollapsedRangeIndex, JSONNativePreviewModel, JSONCParser,
JSONLazyLineMaterializer, JSONRowRenderCache, JSONScrollTelemetryProbeView,
MarkdownFileWatcher, MarkdownPreviewStore, MarkdownTOCParser,
SwiftMarkdownTOCParser, PreviewTOCNode,
PreviewWebInteractionEventMonitor, PreviewSelectionManagingWKWebView, QLWebView,
SharedStore, TabularFileChunkProvider,
ClickThroughOutlineView, ClickThroughTableView,
ProgressiveFinderOutlineContainerView, GutterHoverTrackingView,
InvisibleDividerSplitView, NativeTOCSplitContainerView
```

### Építészeti kiemelések

- **`MarkdownFileWatcher`** — `OS_dispatch_source_vnode` → **live reload**.
  Logstringek: `"Markdown file watcher started for %s"`,
  `"Markdown preview published revision %ld"`,
  `"Markdown preview refresh skipped unchanged content"`.
- **Progresszív/lazy betöltés mindenhol**: `FolderHierarchyProgressiveScanner`,
  `JSONLazyLineMaterializer`, `TabularFileChunkProvider`, `initialChunkSize`,
  `overscanStartVisibleIndex`, `hasMoreRows`.
- **Telemetria**: `maxDrawNanos`, `totalLayoutNanos`, `viewWillDrawCallCount`,
  `maxIconLookupNanos` — scroll performance mérés beépítve.
- **Kijelölés/copy** mind `NSTextView`-ban, mind `WKWebView`-ban, hogy ⌘C mindig működjön.
- **Encoding detektálás**: `cp437`, `big5`, `gb18030`, `shiftJIS`, `korean`,
  `windows1252`, `utf8`, `lossyUTF8Decoding`, `_archiveFilenameEncoding`.

---

## 7. Hogyan dönti el, mit kezel

### a) Catch-all: `public.data`

**`PlainTextQuickLookPreview` claimeli a `public.data`-t** — plusz `public.plain-text`,
`public.source-code`, `public.script`. Ez az egész app legfontosabb sora.

### b) Nyers `dyn.*` UTI-k listázása

A `SourceCode` **60** nyers `dyn.*` azonosítót sorol fel a `QLSupportedContentTypes`-ban,
a `PlainText` 18-at. Mivel macOS minden ismeretlen kiterjesztéshez `dyn.…` UTI-t gyárt,
ezek explicit listázása elkapja azokat a fájlokat, amikre a rendszernek nincs igazi típusa.

### c) `UTImportedTypeDeclarations` ami a `dyn.*`-ra conformál

```xml
UTTypeIdentifier: gg.flew.unfold.fountain
UTTypeConformsTo: [dyn.ah62d4rv4ge80q55zr34gc4ps, public.plain-text]
UTTypeTagSpecification: public.filename-extension = [fountain]
```

A dinamikus UTI-ra való conformance deklarálása az, ami miatt az igazi típus
**„felszívja"** a dinamikusat.

### d) `dyn.*` teljes leltár Unfold-ban: **99 db**

| Hol | db | Kiterjesztések |
|---|---:|---|
| main app | 3 | `json5`, `jsonl`, `jsonc` |
| SourceCode | 60 | `kt`, `kts`, `nix`, `astro`, `awk`, `cfg`, `cjs`, `conf`, `cls`, `cs`, `csproj`, `ctx`, `cts`, `cu`, `dockerfile`, `ex`, `exs`, `go`, `gradle`, `graphql`, `heex`, `ini`, `jsx`, `json5`, `jsonl`, `jsonc`, `ps1`, `psm1`, `properties`, `py`, `pyi`, `py3`, `resolved`, `rkt`, `rs`, `sc`, `scala`, `scss`, `sass`, `sol`, `ss`, `sql`, `sty`, `svelte`, `texi`, `tf`, `tfvars`, `toml`, `wat`, `wgsl`, `webmanifest`, `zig` (+ mime/tag-8 duplikátumok: `cls`, `ctx`, `sty`, `texi`) |
| PlainText | 18 | `mdp`, `ndx`, `nfo`, `out`, `ala`, `asm`, `code-workspace`, `err`, `fountain`, `gemspec`, `graphqls`, `gro`, `hcl`, `itp`, `sif`, `tfstat`, `top`, `xvg` |
| Markdown | 10 | `markdown`, `md`, `mdx`, `mdc`, `mermaid`, `mmd`, `apib`, `ipynb`, `qmd`, `rmd` |
| LaTeX | 12 | `tex`, `latex`, `ltx`, `bib` × 3 tag-osztály |
| ComicBook | 3 | `cbz`, `cbr` (tag class 13), `opml` |
| Subtitle | 4 | `ass`, `sbv`, `srt`, `vtt` |
| Tabular | 1 | `tab` |
| Torrent | 1 | `torrent` |

### e) Konkurens appok UTI-jainak agresszív claimelése

Az Unfold szándékosan felsorolja a **Typora, iA Writer, RStudio, Quarto, TextBundle,
Nutstore, BBEdit, Sequel Ace, Sequel Pro, CotEditor, TextMate, Vim, n8gray, sbarex,
Microsoft** vendor-UTI-jait, hogy attól függetlenül nyerjen, mi más van telepítve.

### f) ⭐ Kiterjesztés nélküli fájlok és dotfile-ok — basename tábla

Bedrótozott **filename → highlight.js language** tábla a `UnfoldPreviewKit`-ben
(bináris sorrendben kinyerve):

```
Makefile        → makefile          .bashrc         → bash
makefile        → makefile          .bash_profile   → bash
GNUmakefile     → makefile          .bash_login     → bash
Dockerfile      → dockerfile        .bash_logout    → bash
CMakeLists.txt  → cmake             .zshrc          → bash
Gemfile         → ruby              .zprofile       → bash
Rakefile        → ruby              .zshenv         → bash
Podfile         → ruby              .zlogin         → bash
Fastfile        → ruby              .profile        → bash
Vagrantfile     → ruby              .env            → bash
PKGBUILD        → bash              .env.local      → bash
README.md       → markdown          .vimrc
.gitignore      .gitattributes      .gitconfig
.dockerignore   .npmignore          .editorconfig
```

**Kétlépcsős mechanizmus:**
1. **Hogy egyáltalán odaérjen a fájl**: a `PlainText` appex `public.data` claimje
   (egy kiterjesztés nélküli `Makefile`-nak nincs UTI-ja a `public.data`-n túl;
   egy `.env` dotfile ugyanígy).
2. **Hogy melyik szintaxis**: ez a basename-lookup, ami a *fájlnevet* (nem a kiterjesztést)
   képezi le highlight.js nyelvre.

### g) Kiterjesztés → nyelv tábla (részlegesen visszaállítva)

```
objectivec swift storyboard xcscheme entitlements stringsdict mobileconfig plist
java kotlin scala groovy gradle clojure cljs cljc csharp fsharp
javascript typescript astro scss sass less svelte twig haml rhtml
python ruby perl phtml luau bash fish powershell psm1 psd1 tcsh applescript
rust json verilog vhdl wasm wgsl glsl frag vert haskell ocaml elixir heex
html erlang lisp scheme julia jsonc json5 jsonl ipynb webmanifest resolved
xhtml wsdl csproj props targets yaml toml conf properties markdown latex texi
tfvars tfstate cmake proto protobuf graphql diff patch dockerfile podspec
arduino mhtml canvas mdown mkdn mkdown mdwn
```

### h) Application-bundle kiterjesztések (az Application previewerhez)

```
action appex band bundle component framework kext mdimporter pages
playground plugin prefpane rtfd saver scptd swiftpm xcodeproj xcworkspace
```

### i) Bencode kulcsok (torrent previewer)

```
name, name.utf-8, comment, comment.utf-8, created by,
path, path.utf-8, announce, encoding
```

---

## 8. Beállítások

`defaults read gg.flew.unfolded` → csak UI-chrome (`NSWindow Frame settings`, `SUHasLaunchedBefore`).

**Az igazi beállítások az App Group containerben vannak**, hogy mind a 12 sandboxolt
extension olvashassa:

`~/Library/Group Containers/group.gg.flew.unfolded/Library/Preferences/group.gg.flew.unfolded.plist`

```
bibReferenceStyle                    "apa"
epubReadingFontSize                  15
epubThemeMode                        "automatic"
folderLayout                         "List"
largeJSONFoldingEnabled              true
latexDefaultViewMode                 "rendered"
latexReadingFontSize                 15
latexShowLineNumbers                 true
markdownDefaultViewMode              "rendered"
markdownReadingFontSize              15
markdownShowLineNumbers              true
preserveScrollPosition               false
richContentBackgroundEnabled         true
sourceCodeFont                       "__system_monospaced__"
tableOfContentsMode                  "epubOnly"
textPreviewBackgroundFollowsMermaid  true
tocInitialExpansionMode              "automatic"
windowSizeBehaviour                  "rememberLast"
license.deviceFingerprintSha256      "b1e6c8bd…79f0"
license.sharedState.v1               {...trial...}
```

További kulcsok a binárisban (még nincs kiírva):
`archiveFilenameEncoding`, `archiveSizeLimitMB`, `colorScheme`, `defaultWindowWidth`,
`defaultWindowHeight`, `windowHeight`, `folderListExpansionMode`, `scanDepth`,
`showHiddenFiles`, `showLineNumbers`, `showSourceLineNumbers`, `sidebarWidth`, `fontSize`,
`markdownRealtimeUpdatesEnabled`, `scrollAnimationsEnabled`, `defaultCodeBlockLanguage`,
`collapsedRegionIDs`, `zoomLevel`, `mermaidUsesOpaqueBackground`.

Enumerált értékkészletek:

```
windowSizeBehaviour ∈ {rememberLast, useDefault}
themeMode           ∈ {light, dark, sepia, automatic}
tableOfContentsMode ∈ {epubOnly, markdownOnly, all, off}
bibReferenceStyle   ∈ {apa, mla, chicago, ieee}
viewMode            ∈ {rendered, source}
folderLayout        ∈ {List, grid}
```

Settings UI: **tiszta SwiftUI, nulla nib.**

```
SettingsView
  ├─ GeneralSettingsView
  ├─ SourceCodeSettingsView
  ├─ MarkdownAndEPUBSettingsView
  ├─ FoldersAndArchiveSettingsView
  ├─ LicenseSettingsView
  └─ AppInfoSettingsView
```

+ `LicenseManager`, `AccountLicenseManager`, `LicenseTabViewModel`, `AppUpdaterController`,
`UnfoldAppDependencies`, `SharedStore`, `AppDelegate`.

---

## 9. ✅ Amit jól csinál (átvenni)

1. **Radikálisan vékony extension + egy közös kövér framework.** 12 × 140 KB shim,
   mindegyik szó szerint `class PreviewViewController: PreviewHostController {}`, egy
   8.2 MB-os `UnfoldPreviewKit` felett. Minden logika, asset, beállítás egy helyen.
   Új kategória = egy Info.plist + egy egysoros subclass.
   **Ez az app legjobb ötlete, ezt kell másolni.**
2. **12 külön extension, nem egy monolit.** Nem kozmetika — ez a kulcs ahhoz, hogy a
   catch-all biztonságosan működjön (specifikussági verseny + kategóriánkénti ki/be kapcsolás).
3. **`public.data` catch-all + `dyn.*` conformance trükk.**
4. **Basename tábla** a kiterjesztés nélküli fájlokhoz.
5. **Konkurens UTI-k agresszív claimelése.**
6. **Rendszer libarchive `dlopen`-elése** vendorolás helyett.
7. **Korrekt sandboxolás** app + minden extension, hardened runtime, nulla
   temporary-exception, nincs JIT, nincs library-validation kikapcsolás.
8. **Komoly performance-mérnökség**: viewport-vezérelt inkrementális kiemelés,
   progresszív folder scan, lazy JSON, tabular chunk provider, nanoszekundum-telemetria.
9. **Hibrid natív/web renderelés.** WKWebView csak ahol a HTML valóban segít
   (Markdown, LaTeX, Mermaid, EPUB, notebook, kód); natív AppKit ahol gyorsabb
   (plain text, JSON, folder, archívum, torrent, TSV). A JSON kifejezetten
   **teljesen natív** implementációt kapott.
10. **Universal binary**, macOS 26 SDK-val, 15.6 targettel.
11. **Live reload** Markdownra `DISPATCH_SOURCE_TYPE_VNODE` watcherrel,
    revízió-számozással és „unchanged content" skippel.

## 10. ❌ Amit NEM csinál (itt jön a ql-all hozzáadott értéke)

1. 🔴 **Nulla thumbnail extension.** Mind a 12 `com.apple.quicklook.preview`.
   A Finder ikonok `.md`, `.json`, `.epub`, `.cbz` stb. esetén generikusak maradnak.
   **Ez a legnagyobb hiányosság.**
2. 🔴 **Semmilyen videó/audio támogatás.** AVFoundation = 0 hivatkozás, nincs ffmpeg.
   A subtitle extension `.srt`/`.ass`/`.vtt`-t **csak stílusozott szövegként** mutatja —
   nem tudja lejátszani, sőt scrubbolni sem a párosított médiát.
3. **Nincs `EXAppExtensionAttributes`** — nem MediaExtension format reader/decoder.
4. `QLSupportsSearchableItems = false` mindenhol → a preview nem járul hozzá a Spotlighthoz.
5. `QLIsDataBasedPreview = false` mindenhol → mindig file-URL alapú.
6. **Nincs metadata/EXIF panel.** Sem kép, sem audio, sem dokumentum metaadat.
7. **Nincs CSV.** A `Tabular` csak tab-separated típusokat claimel;
   a `public.comma-separated-values-text` feltűnően kimaradt.
8. **Nincs Safari `.webarchive`.** A „WebArchive" extension csak MHTML-t
   (`.mht`/`.mhtml`) kezel; a `com.apple.webarchive` nincs claimelve.
9. **Nincs PDF, Office, kép** — az Apple beépített generátoraira hagyja (helyesen).
10. **Angol-only**, nulla `.lproj`.
11. **A szintaxis-kiemelés csak böngésző-alapú.** Nincs tree-sitter, Splash, Chroma,
    TextMate grammar, szemantikus kiemelés — csak a highlight.js 11.11.1 heurisztikája.
    A `swift-syntax` be van linkelve, de úgy tűnik struktúrához/TOC-hoz, nem highlighterként.
12. **Nehéz JS payload.** 4.5 MB JS/CSS, ebből a `mermaid.min.js` egyedül 2.8 MB,
    a `highlight.min.js` 1.0 MB (mind a 192 nyelv, nem trimmelt build) — előnézetenként
    betöltve egy WKWebView-ba.
13. **Zárt forrású, licenc-kapuzott**, device fingerprinttel és hálózati revocation
    ellenőrzéssel. Minden extension `com.apple.security.network.client`-et hordoz
    kizárólag a licencérvényesítéshez → **a QuickLook extensionjei hazatelefonálnak.**
14. **Nincs user-szerkeszthető mapping.** A kiterjesztés→nyelv és filename→nyelv táblák
    a binárisba fordítva; nincs JSON/plist manifest, amit a user kiegészíthetne.

---

## 11. Az Unfold blueprintje egy mondatban

> Egy közös framework ami minden renderert tartalmaz + egy `PreviewHostController` base class
> ami a `preparePreviewOfFile(at:)`-t exponálja; N triviális `.appex` shim ami ezt subclassolja
> és **csak** az Info.plistjében különbözik; egy `PreviewScope`/`PreviewRoute` pár ami
> először host-bundle identitás, majd kiterjesztés/basename szerint routol; egy
> **külön** tartott `public.data`-claimelő catch-all extension hogy a specifikusság
> megmaradjon és a user ki tudja kapcsolni; `UTImportedTypeDeclarations` ami a `dyn.*`-ra
> conformál az ismeretlen kiterjesztésekhez; bedrótozott basename tábla a
> `Makefile`/`Dockerfile`/dotfile-okhoz; App Group a közös beállításokhoz;
> és — az Unfolddal ellentétben — **szállíts `com.apple.quicklook.thumbnail`
> extensionöket is.**
