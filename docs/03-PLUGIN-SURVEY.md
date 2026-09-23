# A letöltött QuickLook plugin projektek felmérése

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

`/Users/janosorcsik/Developer/quicklook/` alkönyvtárai. Minden repo tiszta working tree-vel.
Felmérés dátuma: 2026-07-26.

> A `QuickLook.Plugin.TorrentViewer` (Windows-os QL-Win C#/WPF plugin) **eltávolítva** —
> nem macOS-re volt. Helyette `torrent-preview` lett letöltve, lásd `04-DEPENDENCIES.md`.

---

## Összefoglaló tábla

| Projekt | API generáció | Nyelv / build | Deploy target | Utolsó commit | Állapot |
|---|---|---|---|---|---|
| **AsciiDocQuickLook** | 🔴 LEGACY `.qlgenerator` | ObjC + Swift, Xcode | 10.11 | 2026-02-15 | Szerző által archivált/deprecated |
| **ePub-quicklook** | 🔴 LEGACY `.qlgenerator` + `.mdimporter` | ObjC/ObjC++/C, Xcode | 10.7 | **2016-03-03** | 10 éve elhagyva |
| **flux-markdown** | 🟢 MODERN preview appex | Swift + TS/npm, XcodeGen+Makefile | 11.0 | 2026-07-20 | Nagyon aktív (467 commit) |
| **markdown-prism** | 🟢 MODERN preview appex | Swift + JS, XcodeGen / SPM | 14.0 | 2026-07-04 | Aktív |
| **MermaidViewer** | 🟢 MODERN preview + **thumbnail** | Swift + JS, XcodeGen+Makefile | 13.0 | 2026-02-09 | Aktív |
| **PeekMark** | 🟢 MODERN preview appex | Swift + JS, XcodeGen + SPM | 14.0 | 2026-07-22 | Nagyon aktív |
| **QLAddict** | 🔴 LEGACY `.qlgenerator` | ObjC, Xcode | 10.12 | 2020-08-05 | Halott |
| **QLAnsilove** | 🔴 LEGACY `.qlgenerator` | ObjC, Xcode+Makefile | 10.11/10.12 | 2023-02-23 | Archivált read-only |
| **QLCodec** | 🟡 MODERN, de **forrás hiányzik** | Swift/SwiftUI, Xcode | 13.5 / 15.1 | 2026-02-13 | **Nem buildel** |
| **QLMarkdown** (relikd) | 🟢 MODERN preview appex | Swift, Xcode + SPM | **10.15** | 2026-04-27 | Aktív, kicsi és tiszta |
| **qlstephen** | 🔴 LEGACY `.qlgenerator` | ObjC/C, Xcode+Makefile | **10.6** | 2022-01-07 | Halott |
| **QLSubtitles** | ❓ **NINCS FORRÁS** | — | — | 2023-08-14 | Csak docs/release repo |
| **QuickLookVideo** (QLVideo) | ⚫ v3 **elhagyta a QuickLookot** → MediaExtension + mdimporter | Swift + ObjC + C, Xcode | **15.0** | 2026-07-12 | Nagyon aktív (385 commit) |
| **QuickNFO** | 🟢 MODERN preview + **thumbnail** | Swift 6, XcodeGen+Makefile | **15.0** | 2026-02-14 | Aktív |
| **VidPreview** | 🟢 MODERN preview + **thumbnail** | Swift, Xcode | **15.6** | 2026-02-22 | Aktív — hiányzó dependency |

**Előre buildelt bináris a mappákban:** szinte nincs. Az egyetlen
`QLAnsilove/QLAnsilove/Frameworks/AnsiLove.framework` (checked-in prebuilt, **csak x86_64!**).
Nincs `.app`, `.appex`, `.qlgenerator`, `build/`, `.build/`, `DerivedData/`.

---

## 🔴 LEGACY `.qlgenerator` projektek (macOS 15+ alatt halottak)

Mind az ötben: `CFPlugInFactories` → `QuickLookGeneratorPluginFactory`,
`CFPlugInTypes` kulcs `5E2D9680-5022-40FA-B806-43349622E5B9`, `GeneratePreviewForURL.m`,
boilerplate `main.c`, `WRAPPER_EXTENSION = qlgenerator`.
**Csak referenciaként használhatók.**

### AsciiDocQuickLook — MIT (© 2017 Clyde Clements)

- Típusok: `org.asciidoc` conformál `public.plain-text`-re, kiterjesztések **`ad`, `adoc`, `asciidoc`**.
  `QLPreviewWidth 800 / QLPreviewHeight 600`, `QLNeedsToBeRunInMainThread = true`.
- Renderelés: **külső binárist hív.** `NSTask` →
  `/usr/local/bin/asciidoctor -b html5 -a nofooter -o - <file>`, majd
  `QLPreviewRequestSetDataRepresentation(..., kUTTypeHTML, ...)`.
  Felülírható: `defaults write ca.bluemist2.AsciiDocQuickLook AsciiDocConverter /path/to/script`.
- ⚠️ Ruby asciidoctort igényel, és a `/usr/local/bin` rossz út Apple Siliconon (`/opt/homebrew/bin`).
- ⚠️ **Sandboxolt appexben az `NSTask` nem működik** → ez az út nem átvehető.
  **Alternatíva: `asciidoctor.js` bundle-özve WKWebView-ba.**

### ePub-quicklook — BSD 3-Clause (© 2016 Jake TM Pearce)

- Két bundle: `epub.qlgenerator` + `epub.mdimporter`.
- Típus: `org.idpf.epub-container` conformál `public.data` + `public.composite-content`;
  kiterjesztés **`epub`**; mime `application/epub+zip`; OSType `EPUB`.
- Renderelés: template-alapú HTML. Bundle-özött `index.html`
  `%styledata% / %image% / %title% / %author% / %metadata% / %synopsis%` placeholderekkel,
  három stíluslap (`leopard.css`, `lion.css`, `yosemite.css`).
- EPUB parse: **vendorolt `JTPepub` library** — `GDataXMLNode` (libxml2 wrapper),
  `ZipArchive` + **minizip**, `entities.plist` (12 KB HTML-entity tábla),
  `NSString+HTML`/`NSArray+HTML`. Borítókép → TIFF → preview + thumbnail.
- **Újrahasznosítható rész:** az EPUB OPF/metadata parser (`JTPepub.m`, 22 KB) és az entity tábla.
- ⚠️ 10.7 target, modern Xcode-dal nem fordul tisztán.

### QLAddict — GPL-3.0

- Típus: **csak dinamikus UTI** — `LSItemContentTypes = (dyn.ah62d4rv4ge81g6xy)` (= `.srt`).
  Nincs `UTImportedTypeDeclarations` egyáltalán. Törékeny hack.
- Renderelés: `/usr/bin/file --mime-encoding -b` `NSTask`-kal encoding sniffing,
  CR/CRLF→LF normalizálás, majd egy nagy `NSRegularExpression`:
  `(\d+)\n([\d:,]+)\s+-->\s+([\d:,]+)\n(...)` ami az SRT cue-kat HTML `<table>`-be írja
  (`<td class="id|time|sub">`).
- CSS témák `Resources/themes/`: `addic7ed.css` (default), `addic7ed-grey.css`, `calvert.css`,
  `dark-light.css`, `farran`, `base.css`. Váltás: `defaults write com.sub.QLAddict theme <name>`.

### QLAnsilove — BSD 3-Clause

A leggazdagabb legacy UTI-deklaráció-készlet:

- `UTExportedTypeDeclarations`: `org.ansilove.idf` (**idf**), `.pcb` (**pcb**), `.tnd` (**tnd**),
  `.xb` (**xb**), `.nfo` (**nfo**), `.mem` (**mem**), `.diz` (**diz**),
  `.asc` (**asc** — ⚠️ **elgépelés a plistben: `public.firename-extension`**, ez törött),
  `.ans` (**ice, cia, ans, diz, nfo**, OSType `TEXT`)
- `UTImportedTypeDeclarations`: `org.blocktronics.quicklook` (**ans, diz, asc, xb, nfo**)
- `CFBundleDocumentTypes` három vendor-namespace-t cross-regisztrál formátumonként:
  `org.ansilove.*`, `org.blocktronics.*`, `com.byteproject.ascension.*`, plus catch-all
  dinamikus UTI-k `dyn.ah62d4rv4ge80k4p4`, `dyn.ah62d4rv4ge80c5xx`, `dyn.ah62d4rv4ge81u2u`
- Renderelés: `ALAnsiGenerator renderAnsiFile:outputFile:font:@"80x25" bits:@"8"
  iceColors:YES columns:@"160" retina:YES` → PNG + `@2x` PNG-t ír
  `~/Library/Application Support/QLAnsilove/`-ba, majd visszaolvassa.
  ⚠️ Ez a lemezre-cache-elés sandboxolt appexben blokkolt.
- ⚠️ **A bundle-özött `AnsiLove.framework` (v6) csak x86_64!** (`AnsiLove` dylib +
  `libgd.3.dylib` + `libpng16.16.dylib`, mind `x86_64`). **arm64-en nem linkelhető/futtatható.**

### qlstephen — MIT ⭐ catch-all referencia

**Hogyan deklarálja a „mindent kezelek"-et — két rétegben:**

**(a) Info.plist — a rendszer három legszélesebb UTI-jára regisztrál:**

```xml
<key>CFBundleDocumentTypes</key>
<array><dict>
  <key>CFBundleTypeName</key><string>Content</string>
  <key>CFBundleTypeRole</key><string>QLGenerator</string>
  <key>LSItemContentTypes</key>
  <array>
    <string>public.data</string>
    <string>public.content</string>
    <string>public.unix-executable</string>
  </array>
  <key>LSTypeIsPackage</key><false/>
  <key>NSPersistentStoreTypeKey</key><string>XML</string>
</dict></array>
```

`public.data` minden byte-stream típus gyökere → **szó szerint minden fájlra illeszkedik.**
Nincs `UTImportedTypeDeclarations`/`UTExportedTypeDeclarations`.
`QLSupportsConcurrentRequests = true`, `QLNeedsToBeRunInMainThread = true`, 800×600.

**(b) Runtime szűrés — nem-szöveg esetén kilép:**
`QLSFileAttributes` `NSTask`-kal indít `/usr/bin/file --mime --brief <path>`
(először `LC_ALL=en_US.UTF-8`-cal, majd `LC_ALL=C`-vel újra), regexszel parseolja
`(\S+/\S+); charset=(\S+)`, és szövegnek tekinti ha a MIME tartalmaz `text`-et **vagy**
`UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, …)` conformál `kUTTypeText`-re.
A charsetet `CFStringConvertIANACharSetNameToEncoding` konvertálja és
`kQLPreviewPropertyStringEncodingKey`-ként adja át.
`.DS_Store` hardkódolt kizárás. Ha nem szöveg → `return noErr` preview nélkül,
így macOS a következő generátorra esik vissza.

**Méretkorlát:** default 100 KB (`DEFAULT_MAX_FILE_SIZE 1024*100`), felülírható:
`defaults write com.whomwah.quicklookstephen maxFileSize 102400`.
A korlát alatt `QLPreviewRequestSetURLRepresentation(url, kUTTypePlainText, …)`,
felette az első N byte-ot olvassa és `QLPreviewRequestSetDataRepresentation`-t használ.

⚠️ **Átvételi megjegyzés:** az `NSTask`-`/usr/bin/file` trükk **NEM működik sandboxolt
appexben.** A szöveg-sniffinget in-process újra kell implementálni.

---

## 🟢 MODERN app extensionök

### QLMarkdown (relikd) — MIT ⭐ a legtisztább minimál referencia

- `com.apple.quicklook.preview`, `NSExtensionPrincipalClass = $(PRODUCT_MODULE_NAME).PreviewViewController`,
  **`QLIsDataBasedPreview = false`**, `QLSupportsSearchableItems = false`. Nincs thumbnail extension.
- Típusok: extension `QLSupportedContentTypes`: `net.daringfireball.markdown`.
  Host app `UTImportedTypeDeclarations`: `net.daringfireball.markdown` conformál `public.text`-re,
  kiterjesztések **`md`, `markdown`**, mime `text/markdown`.
  Host app `CFBundleDocumentTypes`: viewer, `NSDocumentClass = .Document`.
- Build: Xcode + SPM. `XCRemoteSwiftPackageReference "https://github.com/swiftlang/swift-markdown"`
  → **swift-markdown 0.7.3** → tranzitívan **swift-cmark 0.7.1**.
  `Config.xcconfig`: `MACOSX_DEPLOYMENT_TARGET = 10.15`, `SWIFT_VERSION = 5.0`, hardened runtime on.
- **Renderelés (nagyon jól újrahasznosítható):** `PreviewViewController: WebViewer, QLPreviewingController`
  — 8 sor. A `WebViewer` birtokol egy `WKWebView`-t; parse `Markdown.Document(parsing: url)`
  (Apple swift-markdown / cmark-gfm), konverzió egy kézzel írt `HTML: MarkupWalker`-rel
  (`Common/HTML.swift`, 7 KB — GitHub alert szintaxis `[!note]` stb. + `GithubSlugger`
  heading anchorokhoz), majd `loadHTMLString(html, baseURL: url)`.
- ⭐ **Trükk:** először betölt egy dummy `empty.txt`-t
  `loadFileURL(scapegoat, allowingReadAccessTo: URL(string:"file:///")!)`-lel, hogy a webview
  olvasási jogot kapjon az egész fájlrendszerre, **utána** injektálja a HTML-t —
  így a relatív képhivatkozások feloldódnak.
- Scroll pozíció megőrzése reload-on át: `evaluateJavaScript("window.pageYOffset")`.
- User-felülírható CSS: először a container `Documents/` könyvtárában keres, majd a bundle-ben
  (`markdown.css` = github-markdown-css 33 KB, `style.css`).
- arm64: rendben, nincs natív dependency, minden befordítva (~6 MB app).

### MermaidViewer — README szerint MIT, de **nincs LICENSE fájl** ⚠️

- **Mindkét** extension:
  - Preview: `com.apple.quicklook.preview`, principal `PreviewProvider`,
    **`QLIsDataBasedPreview = true`**, `QLNeedsToBeRunInMainThread = true`, `CFBundlePackageType = XPC!`
  - Thumbnail: `com.apple.quicklook.thumbnail`, principal `ThumbnailProvider`
- Típusok: Preview `QLSupportedContentTypes`: `com.mermaid.diagram`, **`dyn.ah62d4rv4ge8045pe`**.
  Thumbnail: `com.mermaid.diagram`.
  App `UTExportedTypeDeclarations`: `com.mermaid.diagram` conformál `public.data`-ra,
  kiterjesztések **`mmd`, `mermaid`**, mime `text/x-mermaid`.
  A runtime whitelist a `PreviewProvider.swift`-ben szélesebb: `["mmd","mermaid","md","markdown"]`
  (Markdownból regexszel kiszedi a ` ```mermaid ` fence-eket).
- Build: Swift 5.9 + SwiftUI; **XcodeGen (`project.yml`) + Makefile** (`make dev`, `make refresh`,
  `make status`); macOS 13.0+. Team ID `KJ8QMLWB97`, App Group `group.com.roundrect.mermaidviewer`.
- Renderelés: `class PreviewProvider: QLPreviewProvider, QLPreviewingController` →
  `providePreview(for: QLFilePreviewRequest) async throws -> QLPreviewReply`,
  visszaad `QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(1200,900))`.
  A HTML-t a közös `Shared/MermaidRenderer.swift` (~860 sor) generálja, ami inline-olja a
  bundle-özött `mermaid.min.js`-t (**2.6 MB, targetenként duplikálva**) + egy saját JS toolbart
  (pan/select/zoom/reset/background/color-picker).
  Beállítások app↔extension: `UserDefaults(suiteName: "group.com.roundrect.mermaidviewer")`
  `ql.` prefixelt kulcsokkal.
- ⚠️ **A thumbnail csak stub** — `ThumbnailProvider.drawThumbnail()` egy generikus
  dokumentum-formát rajzol behajtott sarokkal CoreGraphics-szal; a kódkomment beismeri:
  *„For a real implementation, we'd need to render mermaid and capture it."*
- ⭐ **A dokumentációja aranyat ér:** `CLAUDE.md` + `LESSONS_LEARNED.md` dokumentálja a
  kemény megkötéseket:
  - a QuickLook extensionöknek **KÖTELEZŐ** bekapcsolt sandbox (a kikapcsolás csendben megtöri);
  - a sandboxolt extension csak az előnézetre kapott fájlt és a saját bundle-jét olvashatja;
  - az **App Group fizetős dev accountot igényel**;
  - `xattr -cr` kell az ikon PNG-ken, különben elhasal az aláírás;
  - hasznos parancsok: `pluginkit -m -v`, `qlmanage -r`, `killall QuickLookUIService`.

### PeekMark — ⚠️ **AGPL-3.0** (a legerősebb copyleft a gyűjteményben)

- Preview appex only. `com.apple.quicklook.preview`, principal `PreviewViewController`,
  nincs `QLIsDataBasedPreview` kulcs, `QLSupportsSearchableItems = false`,
  `CFBundlePackageType = XPC!`, `LSMinimumSystemVersion 14.0`.
- Típusok: extension `QLSupportedContentTypes`: **`net.daringfireball.markdown`, `public.text`**
  (figyelem: a széles `public.text`).
  App `CFBundleDocumentTypes`: `CFBundleTypeExtensions` =
  **`md`, `markdown`, `mdown`, `mkd`, `mkdn`, `mdwn`**.
- Build: Swift 5.9; XcodeGen + lokális SPM package `QuickMarkCore` + remote SPM **Sparkle 2.6.0**.
- **Renderelés (a legjobb all-round WebKit referencia):** `PreviewViewController: NSViewController,
  QLPreviewingController` egy `WKWebView`-val. Parse **apple/swift-markdown** `Document(parsing:)`
  + `HTMLFormatter.format()`, majd `PreviewIntelligence` post-processeli a body HTML-t
  (frontmatter, TOC, heading anchorok, wikilinkek), majd `HTMLTemplate.build()`
  **mindent inline-ol** egy self-contained dokumentumba `{{HIGHLIGHT_JS}}`, `{{MERMAID_JS}}`,
  `{{MATHJAX_JS}}`, `{{HIGHLIGHT_LIGHT_CSS}}`, `{{HIGHLIGHT_DARK_CSS}}` placeholderekkel,
  **script nonce / CSP**-vel. `loadHTMLString(html, baseURL: fileDirectory)`.
- ⭐ **Átvehető biztonsági modell:** a `WKNavigationDelegate` **minden** távoli navigációt blokkol —
  csak `file://`, `about:` és lokális `#anchor` engedélyezett; a wikilinkeket elkapja és
  helyben újrarendereli; minden más → `.cancel` + `NSSound.beep()`.
- Bundle-özött (`QuickMarkCore/Sources/QuickMarkCore/Resources/`): `highlight.min.js` 119 KB,
  `highlight-light.min.css`/`highlight-dark.min.css`, **`mathjax-tex-svg.js` 2.0 MB**,
  **`mermaid.min.js` 3.2 MB**, `template.html` 12 KB.
- ⚠️ AGPL-3.0 + `LICENSE-PRO` (proprietary Pro modulok) + `CLA.md`. **Kódot innen ne másolj**
  permisszív projektbe.

### markdown-prism — README szerint MIT, **nincs LICENSE fájl** ⚠️

- Preview appex only. `com.apple.quicklook.preview`, principal `PreviewViewController`.
- Típusok: extension `QLSupportedContentTypes`:
  **`net.daringfireball.markdown`, `public.plain-text`** (széles).
  App `UTImportedTypeDeclarations` + `CFBundleDocumentTypes`:
  **`md`, `markdown`, `mdown`, `mkd`**.
- Build: Swift 5.9 + SwiftUI; **XcodeGen (`project.yml`) az igazi build**;
  van egy `Package.swift` is egy QuickLook-nélküli SPM buildhez (`swift run`). macOS 14+.
- Renderelés: JS-first. `preparePreviewOfFile(at:completionHandler:)` beolvassa a fájlt,
  JSON-encodeolja a markdownt, string-substitute-tálja a bundle-özött `preview.html` template-be
  (`renderMarkdown('');` → `renderMarkdown(<json>);`), injektál egy **CSP** metát
  (`default-src 'none'; script-src 'self' 'unsafe-inline'; …`),
  **átkopírozza a bundle resource-okat egy friss `FileManager.temporaryDirectory/ql-<uuid>`
  könyvtárba**, majd `webView.loadFileURL(htmlURL, allowingReadAccessTo: dir)`.
- Bundle-özött (`Sources/MarkdownPrism/Resources/vendor/`): `markdown-it.min.js` (121 KB) +
  `markdown-it-emoji`, `markdown-it-task-lists`; `highlight.min.js` (119 KB) +
  `github.min.css`/`github-dark.min.css`; `katex.min.js` (269 KB) + `katex.min.css` +
  **KaTeX woff2 font set**; `auto-render.min.js`; **`mermaid.min.js` (2.6 MB)**;
  `purify.min.js` (DOMPurify).
- Van még `MarkdownHighlighter.swift` (NSTextView szintaxis-kiemelés az editorhoz) és egy `FileWatcher`.

### flux-markdown — ⚠️ **GPL-3.0** (+ `LICENSE.COMMERCIAL` dual) — a legfeature-gazdagabb

- Preview appex. `com.apple.quicklook.preview`, principal `PreviewViewController`,
  linkel `QuickLookUI.framework`-öt.
- Típusok — a legnagyobb markdown UTI-készlet. Extension `QLSupportedContentTypes` **és**
  app `CFBundleDocumentTypes.LSItemContentTypes` (azonos 16 elemű lista):
  ```
  net.daringfireball.markdown, public.markdown, net.ia.markdown,
  com.fluxmarkdown.mdx, .rmd, .qmd, .mdoc, .mdc, .mmd, .livemd,
  .markdown, .mdown, .mkd, .mkdn, .mkdown, .mdwn
  ```
  `UTExportedTypeDeclarations` (mind conformál `net.daringfireball.markdown`-ra):
  **`markdown`, `mdown`, `mkd`, `mkdn`, `mkdown`, `mdwn`**.
  `UTImportedTypeDeclarations` (mind `public.plain-text`): `net.daringfireball.markdown`
  (**md, markdown**), `.mdx` (**mdx**), `.rmd` (**rmd**), `.qmd` (**qmd**), `.mdoc` (**mdoc**),
  `.mdc` (**mdc**), `.mmd` (**mmd**), `.livemd` (**livemd**).
  Plusz `CFBundleURLSchemes = ["markdownpreview"]`, Sparkle `SUFeedURL` +
  `SUPublicEDKey`/`SUPublicEDKeyChain`.
- Build: Swift + **TypeScript/Vite/npm**; `Makefile` → `npm run build` a `web-renderer/`-ben →
  `xcodegen generate` → `xcodebuild ... -destination 'platform=macOS,arch=arm64'`.
  Van `Package.swift` is (macOS 11, Sparkle 2.8.1), de az igazi build az XcodeGen. Target **11.0**.
- Renderelés: a `PreviewViewController.swift` **78 KB** — subclassolt `InteractiveWebView: WKWebView`
  (mouse eventeket elkap), **közös `WKProcessPool`** az instance-ok között a memória csökkentésére,
  és **két saját `WKURLSchemeHandler`**:
  - `RendererBundleSchemeHandler` (`flux-renderer://`) — a Vite `dist/` bundle-t szolgálja ki
    az appex bundle-jéből path-containment ellenőrzéssel;
  - `LocalSchemeHandler` (`local-md://`) — **csak** explicit allowlistázott lokális képfájlokat
    szolgál ki, amiket a `MarkdownImageDataCollector` gyűjt össze.
  Explicit WKWebView teardown/cleanup logolással.
- Bundle-özött (npm, `web-renderer/dist`-be buildelve): `markdown-it` 13 +
  anchor/emoji/footnote/github-alerts/mark/sub/sup/task-lists, **`katex`** +
  `@iktakahiro/markdown-it-katex`, **`mermaid` 11**, **`vega` 6 + `vega-lite` 6**,
  **`@hpcc-js/wasm-graphviz`**, **`@myriaddreamin/typst.ts` (Typst WASM renderer/compiler)**,
  `tex2typst`, `github-markdown-css`, `highlight.js`, `js-yaml`, `diff`. Vite build, Jest tesztek.
- ⚠️ **`web-renderer/node_modules` és `dist/` nincs meg** — `npm install && npm run build`
  (vagy `make`) kell Xcode build előtt.

### QuickNFO — README szerint MIT, **nincs LICENSE fájl** ⚠️ — ⭐ a legtisztább data-based referencia

- **Mindkét** extension, mindkettő `QLSupportedContentTypes`-vezérelt:
  - Preview: `com.apple.quicklook.preview`, principal `PreviewProvider`,
    **`QLIsDataBasedPreview = true`**
  - Thumbnail: `com.apple.quicklook.thumbnail`, principal `ThumbnailProvider`
- Típusok: mindkét extension **`org.planbnet.nfo`, `org.nfo`**.
  App `UTExportedTypeDeclarations`: `org.planbnet.nfo` conformál `public.text` + `public.plain-text`-re,
  kiterjesztés **`nfo`**.
- Build: **Swift 6.0**, XcodeGen + Makefile, **macOS 15.0+**,
  **`CODE_SIGN_IDENTITY = "-"` (ad-hoc, aláíratlan)** ⭐ ← ez a mi terjesztési modellünk,
  sandbox on, linkel `QuickLookUI.framework` / `QuickLookThumbnailing.framework`.
- Renderelés (szép, minimál, WKWebView view controller nélkül):
  ```swift
  nonisolated func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
      let reply = QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(800,600)) { r in
          r.stringEncoding = .utf8; return htmlData }
      reply.title = fileURL.lastPathComponent; return reply }
  ```
  A `NFORenderer` **CP437**-ként dekódolja a fájlt
  (`CFStringConvertEncodingToNSStringEncoding(CFStringEncodings.dosLatinUS)`),
  majd `<pre>` blokkot generál, ahol a box/block drawing karakterek futamait
  (`U+2500…U+25A9`) `<span class='block'>`-ba csomagolja `-webkit-font-smoothing: none`-nal,
  hogy a blokkok hézagmentesen összeérjenek. Menlo/SF Mono, `line-height: 1.0`, fekete háttér.
- A README explicit dokumentálja a migrációt: *„The old `.qlgenerator` plugin (v1.x) is no longer
  supported on modern macOS. QuickNFO v2.0 uses the App Extension architecture introduced in macOS 15."*

### QLCodec — ⚠️ **hiányos klón, nem buildel**, bespoke nem-OSI licenc

- Szándék szerint MODERN. Xcode targetek: `Quicklook Codec.app` (host),
  **`QL Codec.appex`**, **`QL Codec Icons.appex`**.
- **Blokkolók:**
  1. Mindkét appex target `fileSystemSynchronizedGroups`-ot használ, ami a
     **`QL nairep/`** és **`QLnairepIcons/`** könyvtárakra mutat — **ezek nincsenek a repóban.**
     Csak a host app `QLnairep/` van meg.
  2. **`VLCKit.framework` hivatkozva (link + Embed), de nincs a repóban.**
  3. **Nincs egyetlen `Info.plist` sem** → a `QLSupportedContentTypes` nem kinyerhető a forrásból.
- Ami megvan: `QLnairepApp.swift`, `ContentView 2.swift`, `QuickLookPanel.swift`
  (`NSViewRepresentable` ami a `QLPreviewPanel.shared()`-et vezérli),
  `isOffToggleExtension.swift`, `sample.mkv`, entitlements, és egy
  **24.2 MB `FFmpeg sources + replacement instructions.zip`**.
- Formátumok csak prózában, `QLCodecSupportedFormats.md` ~150 kiterjesztést sorol:
  `.amv .anim .asf .avs .axv .bdav .bfi .bik .bk2 .braw .cel .cin .cine .cpk .crm .dat .dav
  .dcr .dir .divx .dl .dpx .drc .dvdmedia .dvr-ms .dxa .dxr .evo .exr .eyv .f4p .f4v .film
  .flc .fli .flv .gl .gxf .hiff .ifo .imf .ivf .jss .k3g .m2ts .mj2 .mjp2 .mjpeg .mjpg .mkv
  .mmm .mng .mod .mts .mtv .mve .mvi .mxf .nraw .nsv .nut .nuv .ogm .ogv .pss .pva .pvr .pxv
  .r3d .ratdvd .rec .rl2 .rm .rmvb …`
- Renderelés: **VLCKit** (LGPLv2.1) FFmpeg körül.
- ⚠️ A `licence.md` egy bespoke, nem-OSI *„Instrument of Software Declaration" v2.9*.
  **Ne tekintsd újrahasznosíthatónak.**

### QLSubtitles — MIT (© 2023 yuzy), de **nincs forráskód**

A teljes trackelt repo: `.github/ISSUE_TEMPLATE/bug_report.md`, `.gitignore`, `CHANGELOG.md`,
`LICENSE`, `README.md`, `Screenshots/*.png`. **Release/issue-tracker-only repo**
(binárisok GitHub Releases-en).

A README/CHANGELOG szerint modern app-extension alapú, támogat **`.srt`, `.vtt`, `.ass`**-t,
definiál *„egy dedikált UTI-t `SubRip` néven a `.srt`-hez"*, és kezeli a
**`com.goodsnooze.srt`**-t is (amit a MacWhisper deklarál).
Dependency: **`dagronf/SwiftSubtitles`** a `.vtt` parse-hoz. A QLAddict inspirálta.
A screenshotok szerint működik Finder QuickLookban, Gallery view-ban és Spotlightban.

### VidPreview — MIT (© 2025 Tarun) — lásd `04-DEPENDENCIES.md` a részletekhez

- **Mindkét** extension:
  - Preview: `com.apple.quicklook.preview`, principal `PreviewViewController`,
    **`QLIsDataBasedPreview = false`**
  - Thumbnail: `com.apple.quicklook.thumbnail`, principal `ThumbnailProvider`,
    **`QLThumbnailMinimumDimension = 0`**
- ⭐ **Óriási, kommentelt `QLSupportedContentTypes` lista** (azonos mindkét extensionben,
  láthatóan a QLVideo plistjéből forkolva) — ez a **legjobb videó-UTI lista amit
  MIT licenc alatt átvehetsz.** Szerkezete:
  - Catch-all: **`public.movie`**
  - *Core movie típusok amiket a CoreMedia importer nem kezel*: `com.adobe.flash.video`,
    `com.microsoft.advanced-systems-format`, `com.microsoft.windows-media-wm`, `-wmp`, `-wmv`,
    `com.real.realmedia`, `com.real.realmedia-vbr`, `org.smpte.mxf`, `public.avi`,
    `public.dv-movie`, `public.flc-animation`, `public.mpeg-2-transport-stream`, `public.mpeg-2-video`
  - *CoreMedia kezeli, de mégis claimeli*: `com.apple.m4v-video`,
    `com.apple.protected-mpeg-4-video`, `com.apple.quicktime-movie`, `public.3gpp`,
    `public.3gpp2`, `public.mpeg`, `public.mpeg-4`
  - *QLVideo.app / Perian ≥1.3*: `com.blu-raydisc.bdav`, `com.divx.divx`, `com.google.webm`,
    `com.microsoft.wtv`, `com.microsoft.xesc`, `com.real.realvideo`, `jp.co.dvdfllc.vob`,
    `org.matroska.mkv`, `org.smpte.gxf`, `org.smpte.mxf`, `org.mythtv.nuppelvideo`,
    `org.webmproject.webm`, `org.xiph.ogv`
  - *Perian <1.3*: `org.perian.{matroska,flash-video,nuppelvideo,ogv,divx}`
  - *VLC ≥2.2* (26 UTI): `org.videolan.{flash,xesc,realmedia,ogg-video,axv,gxf,mxf,avi,
    quicktime,divx,dv,asf,wmv,wtv,mpeg-video,mpeg-stream,3gp,mkv,webm,rec,vro,tod,nsv,nuv}`
  - *MPlayerX*: `org.niltsh.mplayerx-{divx,dv,flash-video,mts,matroska-video,mxf,ogg-video,rmvb,xvid}`
  - *NicePlayer*: `indy.jt.niceplayer.{divx,mkv}`
  - *Blu-ray Player*: `com.macblurayplayer.{matroska,nuppelvideo,ogv,divx}`
  - *mpv*: `io.mpv.{wma,avi,divx,dv,flv,mkv,ogv,rmvb,wmv,xvid,webm}`
  - *Media Inspector*: `com.massanti.mediainfomac.{ogv,nuppelvideo,matroska,flash-video,mpeg2TS,mpeg2}`
  - *Aurora Blu-ray*: `com.blurayplayersoftware.{matroska,nuppelvideo,divx,ogv}`
  - *IINA* (18 UTI): `io.iina.{flash,realmedia,vob,ogg-video,avi,quicktime,divx,dv,asf,wmv,
    wtv,mpeg-video,mpeg4-video,mpeg-stream,3gpp,3gpp2,mkv,webm}`
  - *Canon RAW*: `com.canon.raw.movie`
  - *Infuse* (23 UTI): `com.firecore.fileformat.{dvr-ms,flv,mpg,wmv,mkv,ts,m2ts,mts,avi,m4v,
    mov,mp4,mpeg,mod,wtv,ogm,ogv,webm,asf,rmvb,vob,mxf,dvdmedia}`
  - ⚠️ A **host app `Info.plist`-je egy üres `<dict/>`** — semmilyen UTI-t nem deklarál,
    teljesen más appok UTI-regisztrációira támaszkodik.
- Build: Swift (`SWIFT_VERSION = 5.0`), SwiftUI + AppKit; sima Xcode projekt.
  `MACOSX_DEPLOYMENT_TARGET = 15.6` az app/extensionökre, **`26.2` két configban**
  (Liquid Glass éra). README: macOS 15.6+, Swift 6.0.

**Kinyerés:**
```bash
V=/Users/janosorcsik/Developer/quicklook/VidPreview
plutil -extract NSExtension.NSExtensionAttributes.QLSupportedContentTypes json -o - \
  "$V/VidPreviewQuickLook/Info.plist" | jq -r '.[]'
```

### QuickLookVideo (QLVideo, Marginal) — ⚠️ **GPL-2.0-or-later** — a legfontosabb tanulság

**A HEAD-en (v3.10, macOS 15.0+) a QuickLook preview és thumbnail extensionöket TÖRÖLTÉK.**

- Commit **`27b2ce0` „Delete previewer and thumbnailer targets and source"** eltávolította a
  `previewer/`-t (403 soros `PreviewViewController.swift`, 204 soros UTI-lista az Info.plistben,
  XIB-ek, 18 lokalizáció) és a `thumbnailer/`-t (168 soros `ThumbnailProvider.swift`).
  A `BUILDING.md` most azt írja: *„previewer — … Not included in v3 of the app"*.
- A történet íve: `d7f68f1` „Allow building on macOS >= 15 which drops QuickLook qlgenerators" →
  `21d0c58` „Add previewer app extension, delete qlgenerator. Requires macOS 12." →
  `ac61dfb` „WIP adding a MEFormatReader" → a QL targetek törlése.

**Jelenlegi architektúra (v3) — `EXAppExtensionAttributes`, nem `NSExtension`:**

| Target | Extension point | Szerep |
|---|---|---|
| `QuickLook Video.app` | — | Host app, UTI-regisztráció, Help book, 18 lokalizáció, `CoverArtView.swift` |
| `formatreader` | `com.apple.mediaextension.formatreader` (`EXPrincipalClass = FormatReaderFactory`) | Megtanítja az **AVFoundation**-t nem-natív containerek demuxolására |
| `videodecoder` | MediaExtension video decoder, `CodecInfo` FourCC tömbbel (`rle `, `rpza`, `icod`, `cvid`, `Hap1`, `Hap5`, `HapY`, …) | Nem-natív videó kodekek |
| `mdimporter` | `MDImporter` (`CFPlugInFactories → MetadataImporterPluginFactory`) | **Spotlight + Get Info metadata** |
| `simpleplayer` | — | debug harness |

⭐ **Mivel a format reader magába az AVFoundation-be épül be, a rendszer beépített QuickLook
videó previewere ingyen kezeli az MKV/WebM/AVI-t stb.** — nem kell QL extension.
Ez egy valóban más (és vitathatóan jobb) stratégia, mint a VidPreview/QLCodec.

**Deklarált típusok (`formatreader/Info.plist`):**

- `MTFileNameExtensionArray`: **`mka mkv webm avi vfw dv vob asf wma wmv wtv gxf mxf nuv
  ra rax ram rm rv rmvb flc flv f4v ogm ogv ivf xesc ape mlp`**
- `MTUTTypeArray`: ~60 UTI, köztük `org.matroska.mka`, `org.matroska.mkv`,
  `org.webmproject.webm`, `public.avi`, `public.dv-movie`, `jp.co.dvdfllc.vob`,
  `com.microsoft.advanced-systems-format`, `com.microsoft.windows-media-wma/-wmv`,
  `com.microsoft.wtv`, `org.smpte.gxf`, `org.smpte.mxf`, `org.mythtv.nuppelvideo`,
  `com.real.realaudio`, `com.real.realmedia(-vbr)`, `public.flc-animation`,
  `com.adobe.flash.video`, `org.xiph.ogv`, `public.ivf`, `com.microsoft.xesc`,
  `com.monkeysaudio.ape`, `com.meridian-audio.mlp` + `io.iina.*`, `io.mpv.*`,
  `org.videolan.*`, `com.firecore.fileformat.*` aliasok
- `UTExportedTypeDeclarations` definiálja `org.matroska.mka` (audio/x-matroska),
  `org.matroska.mkv` (video/x-matroska), `org.webmproject.webm`, `jp.co.dvdfllc.vob` stb. —
  egy tanulságos kommenttel, hogy **szándékosan NEM** conformálnak
  `com.apple.mediaextension-content`-re, mert az az Apple CoreMedia importerének adná őket
  a saját mdimporterük helyett.
- `mdimporter/Info.plist` `LSItemContentTypes`-a a catch-all
  **`public.audiovisual-content`**-tel kezdődik, egy `<!-- schema:start -->` markerrel
  ami a `schema.xml` autogenerálásához kell.

⭐ **Metaadat — EZ az a projekt, ami rendesen csinálja.**
`mdimporter/GetMetadataForFile.swift` (17.5 KB) az FFmpeg `AVFormatContext`/`AVCodecParameters`-ből
feltölti:

```
kMDItemTotalBitRate, kMDItemDurationSeconds, kMDItemPixelWidth, kMDItemPixelHeight,
kMDItemVideoBitRate, kMDItemAudioBitRate, kMDItemAudioSampleRate,
kMDItemAudioChannelCount (6→5.1, 7→6.1, 8→7.1 leképezéssel),
kMDItemCodecs ("<codecName> [<profile>]" formában),
kMDItemMediaTypes (Video/Sound/Text/Font), kMDItemLanguages,
+ tag mapping: album, artist, comment, composer, copyright, creation_time,
  description, encoder, genre, keywords, lyricist, performers, publisher, synopsis, title, track
```

→ Ezek a **Get Info**-ban és a Spotlightban jelennek meg.

⭐ **Hogyan renderelt a (mostmár törölt) v2 previewer — nagyon jól újrahasznosítható design:**

```swift
func displayname(title:size:duration:channels:) -> String
// → "Title (1920×1080, 5.1, 1:23:45)"
```

Három preview mód között választott a view mérete alapján
(`kWindowWidthThreshhold = 600`, `kWindowHeightThreshhold = 160` —
kommentje szerint *„Finder Column view max width = 560, Get Info height = 128"*):

1. **`.webView`** — ha a `webViewSupports(ext:codec:)` illeszkedett
   (`webm`+vp8/vp9 → `video/webm`; `mp4`+h264/hevc → `video/mp4`; `m4v` → `video/x-m4v`),
   egy pici `<video controls autoplay>` HTML-t épít és `loadFileURL` + `loadHTMLString`
   a fájl könyvtárával mint `baseURL`. Egy 0.1 s-os `Timer` figyelte a `window.level`-t és
   JS-sel `document.querySelectorAll('video').forEach(v => v.pause())`/`.play()`-t futtatott,
   hogy megálljon amikor nem frontmost.
2. **`.snapshot`** — egy frame az ObjC `Snapshotter`-rel (FFmpeg), a user-konfigurálható
   `SnapshotTime`-ra seekelve (default 60 s; rövid klipeknél felezve; `-1` ha < 5 s),
   borítóképet preferálva (`newCoverArt(with: .thumbnail | .default | .landscape)`).
3. **`.contactSheet`** — egy `NSCollectionView` sidebar max **10** snapshottal,
   legalább 60 s távolságra (vagy fejezetenként egy előre kiszámolt képpel),
   a borítóképet előre fűzve, a kijelöltet nagyban megjelenítve.

⚠️ A metaadat az **ablak címébe** került (`title (W×H, channels, duration)`) — a szerző
saját kommentjével: `// This doesn't actually do anything :(`
→ **Tanulság: a QuickLook ablak címét NEM tudod beállítani egy preview extensionből;
a metaadatot a saját view-ba kell renderelni.**

⚠️ **Build blokkoló:** a `.gitmodules` deklarál **`ffmpeg`, `dav1d`, `zimg`** submodule-okat —
**mindhárom könyvtár üres.** Kell: `git submodule update --init --recursive` +
`brew install meson ninja pkg-config nasm`. Target **15.0**, Swift 5.0.
Mac App Store-on van.

---

## Referencia-mátrix: mihez melyik projektet nézd

| Amire kell | Legjobb referencia | Miért |
|---|---|---|
| Minimál modern QL preview extension | **QLMarkdown** (MIT) | ~200 LOC összesen, `QLIsDataBasedPreview=false` + `WKWebView`, legrégebbi target (10.15) |
| Data-based `QLPreviewProvider` (`QLPreviewReply`) | **QuickNFO** vagy **MermaidViewer** | `providePreview(for:) -> QLPreviewReply(dataOfContentType:.html)`, Swift 6, sandboxolt |
| **Működő thumbnail extension** | **VidPreview** `ThumbnailProvider.swift` (MIT) | rendes `QLThumbnailReply(contextSize:)` + aspect matek + cover-art fallback létra |
| **Ad-hoc aláírás + XcodeGen + Makefile** | **QuickNFO** | `CODE_SIGN_IDENTITY = "-"`, pontosan a mi terjesztési modellünk |
| Sandbox / signing / regisztrációs csapdák | **MermaidViewer** `CLAUDE.md` + `LESSONS_LEARNED.md` | dokumentált buktatók |
| Biztonságos lokális-only WebKit renderelés | **PeekMark** (AGPL ⚠️) / **flux-markdown** (GPL ⚠️) | CSP + nonce + navigáció-blokkolás; flux két `WKURLSchemeHandler`-t használ path containmenttel |
| Markdown → HTML tiszta Swiftben | **QLMarkdown** `Common/HTML.swift` (MIT) | `MarkupWalker` swift-markdown/cmark-gfm felett, GitHub alertek + slugger, nulla JS |
| Catch-all szöveg-detektálás | **qlstephen** (MIT) | de az `/usr/bin/file` `NSTask` sandboxolt appexben nem megy |
| **Videó metaadat kinyerés** | **QuickLookVideo** `mdimporter/GetMetadataForFile.swift` (GPL-2 ⚠️) | komplett FFmpeg → `kMDItem*` leképezés |
| **Legszélesebb videó UTI lista** | **VidPreview** `VidPreviewQuickLook/Info.plist` (MIT ✅) | ~150 UTI, származás szerint kommentelve |
| EPUB parse | **ePub-quicklook** `JTPepub.m` (BSD-3) vagy **EPUBKit** (MIT) | |
| ANSI/NFO CP437 renderelés | **QuickNFO** `NFORenderer` | box-drawing span trükk |
| SRT → HTML tábla | **QLAddict** (GPL-3 ⚠️) | regex cue-parser + CSS témák |

## Licenc-kockázat rangsor

- ✅ **Permisszív:** QLMarkdown (MIT), VidPreview (MIT), AsciiDocQuickLook (MIT),
  qlstephen (MIT), QLSubtitles (MIT), QLAnsilove (BSD-3), ePub-quicklook (BSD-3),
  QLArchives (relikd 2026, MIT-szerű)
- ⚠️ **Nincs LICENSE fájl** (README MIT-et állít — jogilag bizonytalan):
  **MermaidViewer, markdown-prism, QuickNFO, torrent-preview**
- 🚫 **Copyleft:** QLAddict (GPL-3), flux-markdown (GPL-3 + commercial),
  QuickLookVideo (GPL-2+), **PeekMark (AGPL-3 — a legerősebb)**,
  VidCore.framework (LGPL-2.1)
- 🚫 **Bespoke/nem-OSI:** **QLCodec**

> Mivel a ql-all **nem lesz terjesztve** (saját használat), a copyleft nem jogi probléma.
> Higiéniai okból mégis a permisszív forrásokat preferáljuk.

## Ami nem buildel extra munka nélkül

| Projekt | Blokkoló |
|---|---|
| QLCodec | hiányzó appex forrás + VLCKit |
| VidPreview | hiányzó `../VidCore` (lásd `04-DEPENDENCIES.md`) |
| QuickLookVideo | üres `ffmpeg`/`dav1d`/`zimg` submodule-ok |
| flux-markdown | `npm install && npm run build` kell előbb |
| QLSubtitles | nincs forrás |
| mind az 5 `.qlgenerator` projekt | az API-t törölték macOS 15-ben |
