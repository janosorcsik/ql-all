# 07 — Glance forráskód elemzés

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

Glance forrása: `/Users/janosorcsik/Developer/quicklook/glance`  
Licenc: MIT  
Elemzés dátuma: 2026-07-26

---

## Mi a Glance?

Glance egy macOS Quick Look plugin (Samuel Meuli fork-ja), amely gazdag file preview-t nyújt macOS által natívan nem támogatott formátumokhoz. Swift + Go hibrid projekt, macOS 10.15+ célra, a modern `QLPreviewingController` API-val.

**Fontos:** A Glance architektúrája alapvetően **WKWebView-alapú** — minden preview HTML-t generál egy Go/CGo-alapú konverter könyvtárral (Chroma + goldmark). Ez **nem kompatibilis** a ql-all alapelveivel ("no WebView"), és WKWebView-ban thumbnail sem generálható. Ezért a Glance rendering pipeline-ja egészében **nem átemelhető**, csak bizonyos komponensek.

---

## Könyvtárstruktúra

```
glance/
├── Glance.xcodeproj/       — Xcode project (két scheme: Glance, QLPlugin)
├── Glance/                 — macOS host app (menüsor UI, statisztika ablak)
├── QLPlugin/               — Quick Look extension (a tényleges preview motor)
│   ├── MainVC.swift        — QLPreviewingController belépési pont
│   ├── Views/
│   │   ├── PreviewVCFactory.swift   — routing tábla (extension → Preview osztály)
│   │   ├── PreviewVC.swift          — PreviewVC + Preview protokollok
│   │   ├── Previews/                — fájltípusonkénti renderer osztályok
│   │   │   ├── CodePreview.swift
│   │   │   ├── MarkdownPreview.swift
│   │   │   ├── JupyterPreview.swift
│   │   │   ├── TSVPreview.swift
│   │   │   ├── ZIPPreview.swift
│   │   │   ├── TARPreview.swift
│   │   │   └── SevenZipPreview.swift
│   │   └── PreviewVCs/              — újrahasználható ViewController-ek
│   │       ├── WebPreviewVC.swift   — WKWebView-alapú VC
│   │       ├── OutlinePreviewVC.swift — NSOutlineView archívumokhoz
│   │       └── TablePreviewVC.swift — NSTableView táblázatos adatokhoz
│   ├── Utils/
│   │   ├── File.swift       — URL wrapper typed error-ökkel
│   │   ├── FileTree.swift   — rekurzív fa struktúra NSOutlineView-hoz
│   │   ├── HTMLRenderer.swift — Go CGo bridge
│   │   └── WebAsset/        — Stylesheet + Script HTML injekció
│   ├── Extensions/
│   │   └── String.swift     — matchRegex helper
│   └── Resources/           — CSS/JS assets (Chroma, KaTeX stb.)
├── GlanceTests/             — unit tesztek + fixture fájlok
│   ├── FileTreeTests.swift
│   └── TestFiles/           — .zip, .tar, .tar.gz, .md, .ipynb, .tsv fixture-ök
└── HTMLConverter/
    └── htmlconverter.go     — Go c-archive: Chroma + goldmark + nbtohtml
```

---

## Rendering pipeline (nem átemelhető)

```
macOS Quick Look
      ↓
MainVC.preparePreviewOfFile(at:)         ← QLPlugin/MainVC.swift
      ↓ File(url:)
PreviewVCFactory.getPreviewInitializer() ← routing: file extension alapján
      ↓ Preview.createPreviewVC(file:)
  ┌── CodePreview      → HTMLRenderer.renderCode()     → WebPreviewVC
  ├── MarkdownPreview  → HTMLRenderer.renderMarkdown() → WebPreviewVC
  ├── JupyterPreview   → HTMLRenderer.renderNotebook() → WebPreviewVC (+ KaTeX)
  ├── TSVPreview       → SwiftCSV parser               → TablePreviewVC
  ├── ZIPPreview       → ZIPFoundation → FileTree      → OutlinePreviewVC
  ├── TARPreview       → SWCompression → FileTree      → OutlinePreviewVC
  └── SevenZipPreview  → SWCompression → FileTree      → OutlinePreviewVC
           ↓
  HTMLRenderer → Go CGo (convertCodeToHTML / convertMarkdownToHTML / convertNotebookToHTML)
       ↓ Chroma / goldmark / nbtohtml
  HTML string → WKWebView
```

---

## Átemelhető komponensek

### 1. `FileTree.swift` + `FileTreeNode` — **MAGAS prioritás**

**Cél:** Archive (P7)

Rekurzív fa adatstruktúra archívum tartalomhoz. Az `NSOutlineView` / `NSTreeController` bindinghoz `@objc` annotált. Képes implicit könyvtárakat létrehozni path-splitting alapján.

```swift
// FileTree.swift — főbb pontok
class FileTree {
    var root: FileTreeNode
    func addEntry(path: String, size: Int?, date: Date?, isDirectory: Bool)
    // implicit könyvtár-node-ok automatikus létrehozása path komponensekből
}

@objc class FileTreeNode: NSObject {
    @objc var name: String
    @objc var size: Int?
    @objc var date: Date?
    @objc var isDirectory: Bool
    @objc var children: [FileTreeNode]
    // NSTreeController-rel közvetlenül bindingelható
}
```

**Miért értékes:** A ql-all tervben NSOutlineView szerepel az Archive (P7) csoporthoz. Ez a struktúra teljes, tesztelt, MIT licencű.

**Tesztek:** `GlanceTests/FileTreeTests.swift` — ez is átemelhető.

---

### 2. `OutlinePreviewVC.swift` — **MAGAS prioritás**

**Cél:** Archive (P7)

Teljes `NSOutlineView` implementáció archívum fa megjelenítéshez `NSTreeController` + `FileTreeNode` alapon. Három `ValueTransformer` subclass-t tartalmaz:

| ValueTransformer | Bemenet | Kimenet |
|---|---|---|
| `DateTransformer` | `Date?` | `String` (lokalizált dátum) |
| `IconTransformer` | `FileTreeNode` | `NSImage` (rendszer mappa/fájl ikon) |
| `SizeTransformer` | `Int?` (byte) | `String` (pl. "1.2 MB") |

**Miért értékes:** A ValueTransformer-ek megspórolják a macOS fájl-ikon és méret-formattálás implementálását. Közvetlen referencia az Archive NSOutlineView-hoz.

---

### 3. `TablePreviewVC.swift` — **KÖZEPES prioritás**

**Cél:** ⭐ **Tabular csoport (CSV / TSV)** — `08-CONTINUATION-PLAN.md §5.2`

Dinamikus `NSTableView` implementáció: oszlopok a parsed headerek alapján jönnek létre futási időben. Pontosan ez kell a CSV/TSV táblázat-nézethez (a felhasználó kérése: „táblázat nézet, ez kellene csv-nél is"), ahol az oszlopszám fájlonként változik (a `~/Downloads/sample-1.tsv`-ben 27 oszlop van). A Subtitle csoport fix 3-oszlopos táblájához (`# | kezdet → vég | szöveg`) is referencia volt.

Az Archive `NSOutlineView`-ja pedig a **Torrent** csoport fájlfájához újrahasználható (`§5.1`).

---

### 4. Lexer lookup tábla (`CodePreview.swift`) — **MAGAS prioritás**

**Cél:** Code (P6) `LanguageSpec`

A Glance `CodePreview.swift` két táblát tartalmaz, amelyek a ql-all Code csoport `LanguageSpec` megírásakor közvetlen kiindulópontként szolgálnak:

#### Dotfile / basename tábla (extensió nélküli fájlok)
```
"zshrc", "zshenv", "zprofile", "zlogin", "zlogout" → zsh
"bashrc", "bash_profile", "bash_login", "bash_logout" → bash
"vimrc", "gvimrc" → vim
"Makefile", "GNUmakefile", "BSDmakefile" → makefile
"Dockerfile" → dockerfile
"Gemfile", "Podfile", "Fastfile" → ruby
"Pipfile" → toml
"Procfile" → yaml
".gitignore", ".gitattributes", ".gitmodules" → gitignore
".editorconfig" → ini
"CMakeLists.txt" → cmake
"nginx.conf" → nginx
"supervisord.conf" → ini
```

#### Extension alias tábla (nem-standard kiterjesztések)
```
"plist" → xml
"cjs"   → javascript
"mjs"   → javascript
"h"     → c
"hpp"   → cpp
"hxx"   → cpp
"tpp"   → cpp
"ipp"   → cpp
"inl"   → cpp
"tcc"   → cpp
"cc"    → cpp
"cxx"   → cpp
"c++"   → cpp
"mm"    → objectivec
"m"     → objectivec  (macOS-specifikus! Nem MATLAB)
"rmd"   → r
"qmd"   → markdown
"mdx"   → markdown
"svelte"→ html
"vue"   → html
"njk"   → html
"astro" → html
```

**Megjegyzés:** A ql-all Code csoportjának saját `LanguageSpec` rendszere lesz (nem Chroma-alapú), de ez a tábla évek alatt kialakult, éles edge case-eket lefedő referencia.

---

### 5. `File.swift` — **ALACSONY prioritás**

**Cél:** `TextFileReader.swift` bővítése (referencia)

A `File` wrapper mintája (`path`, `size`, `isDirectory`, `isArchive`, `read() -> String`) és a `FileError` enum (typed hibák: `fileTooLarge`, `unreadable` stb.) jó referencia, de a ql-all `TextFileReader.swift` már megvalósítja a lényeget (size limit, CP437, UTF-8, BOM).

---

### 6. `Log.swift` — **ALACSONY prioritás**

**Cél:** `QLAllLog.swift` refactor ötlet

A Glance három külön `OSLog` instance-t használ kategóriák szerint:
```swift
// Glance/Shared/Utils/Log.swift
let log = OSLog(subsystem: "com.chamburr.glance", category: "general")
let parseLog = OSLog(subsystem: "com.chamburr.glance", category: "parse")
let renderLog = OSLog(subsystem: "com.chamburr.glance", category: "render")
```

Megfontolható a ql-all `QLAllLog.swift`-ban is: `general`, `parse`, `render` — ez a szeparáció Instruments és Console.app-ban átláthatóbb logokat eredményez.

---

### 7. `MainVC.swift` — 10 MB limit pattern (referencia)

```swift
// QLPlugin/MainVC.swift — file size limit
let fileSizeLimit = 10 * 1024 * 1024 // 10 MB
if file.size > fileSizeLimit {
    completionHandler(nil) // fallback macOS default preview-ra
    return
}
```

A ql-all `TextFileReader.swift`-ban már van size limit logika, de ez megerősíti a 10 MB-os küszöbértéket mint bevett gyakorlatot.

---

### 8. ⭐ A 265-elemű `QLSupportedContentTypes` lista — **MAGAS prioritás**

**Cél:** Code (P6) Info.plist, részben Subtitle (P3) és NFO (P1)

Ez a doksi eredeti verziójából kimaradt, pedig a Glance legértékesebb közvetlenül átemelhető eszköze. A `glance/QLPlugin/Info.plist` **265 UTI-t** sorol fel:

- **133 igazi UTI** (rendszer + harmadik-fél app deklarációk)
- **132 `dyn.*`** pseudo-UTI ismeretlen kiterjesztésekhez

Kinyerés:
```bash
plutil -extract NSExtension.NSExtensionAttributes.QLSupportedContentTypes json -o - \
  glance/QLPlugin/Info.plist | jq -r '.[]'
```

**Kritikus megfigyelés:** a Glance **NULLA** `UTImportedTypeDeclarations` / `UTExportedTypeDeclarations`-t deklarál — sem a host appban, sem az appexben. Tehát tisztán a már ismert rendszer-UTI-kra + a `dyn.*` stringek közvetlen felsorolására épít. Ez a QLArchives-szal azonos, dependency-mentes de törékeny stratégia (ha egy másik app regisztrál igazi UTI-t egy kiterjesztéshez, a hozzá tartozó `dyn.*` megszűnik létezni, és az a formátum csendben elhal). A ql-all terve **kombinál**: saját `UTImportedTypeDeclarations` a host appban (ami a `dyn.*`-ra conformál) **ÉS** a `dyn.*` string is a `QLSupportedContentTypes`-ban — ez robusztusabb.

A listában szereplő, más csoportokat is érintő tételek:

| UTI | ql-all csoport |
|---|---|
| `public.data` | Code catch-all — megerősíti a tervet |
| `com.firecore.fileformat.srt`, `com.firecore.fileformat.ass`, `org.w3.webvtt` | Subtitle (P3) |
| `org.nfo` | NFO (P1) |
| `public.zip-archive`, `public.tar-archive`, `org.gnu.gnu-zip-archive`, `org.gnu.gnu-zip-tar-archive`, `org.7-zip.7-zip-archive`, `com.sun.java-archive`, `com.sun.web-application-archive` | Archive (P7) |
| `net.daringfireball.markdown`, `public.markdown`, `net.ia.markdown`, `com.nutstore.down`, `com.unknown.md`, `org.quarto.qmarkdown` | Markdown (P5) |
| `org.iso.sql`, `com.sequelpro.sequelpro.sql`, `org.n8gray.structured-query-language-source` | Code / SQL (P6) |

Ezen felül a `05-UTI-CATALOG.md`-ben még nem szereplő, itt megtalált igazi UTI-k a Code csoporthoz: `public.ada-source`, `public.assembly-source`, `public.fortran-source`, `public.fortran-90-source`, `public.pascal-source`, `public.opencl-source`, `public.module-map`, `public.rss`, `public.jupyter-notebook`, `org.jupyter.ipynb`, `com.apple.xcode.projectdata`, `com.apple.xcode.strings-dictionary`, `com.apple.dt.document.scheme`, `com.apple.applescript.script(-bundle)`, `org.omg.ecore`, `org.rdf.source`, `org.xul.source`, `org.eiffel.source-code`, `org.inno.source`, `org.microsoft.inf`, `org.cson.source`, `org.coffee.source`, `org.coffeescript.coffeescript`, `org.kmt.source`, `org.gcc.files`, `org.arduino.source`, `org.n8gray.jsp-source`, `org.n8gray.standard-ml-source`, `org.n8gray.railstemplate`, `com.adobe.jsx`, `com.seriflabs.xmp`, `com.vallettaventures.texpadm.tex`, `com.vallettaventures.texpadm.bibtex`, `com.runningwithcrayons.alfred.appearance`, `com.apple.disk-image-dart`.

⚠️ **Amit NEM veszünk át a listából:** `com.apple.dt.interfacebuilder.document.storyboard` és `com.apple.interfacebuilder.document.cocoa` (a `.storyboard`/`.xib` XML, de az Xcode saját previewja jobb), valamint az `org.gnu.gnu-zip-archive`-féle archívum-típusok a Code extensionből (azok az Archive csoportba tartoznak — a Glance monolitikus, nekünk 8 külön extension van).

---

### 9. ❌ Glance-nek NINCS thumbnail extension — megerősítés

```bash
$ rg -l "quicklook.thumbnail|QLThumbnailProvider" glance/
(nincs találat)
```

Egyetlen appex, `com.apple.quicklook.preview` extension pointtal. Tehát a Glance **ugyanabban a hiányban szenved mint az Unfold**: nem ad Finder-ikont. Ennek pontosan ugyanaz az oka — a rendering WKWebView-ben történik, amit a thumbnail extension szűk időbudgetű, sandboxolt XPC service-ében nem lehet offscreen snapshotolni.

Ez immár a **harmadik független megerősítés** (Unfold, Glance, és a gépen mért `pluginkit -mAvvv -p com.apple.quicklook.thumbnail` → `(no matches)`) arra, hogy a natív (nem-webview) rendering nem kompromisszum, hanem **ez az egyetlen út a thumbnailhez** — vagyis a ql-all fő differenciátorához.

---

## Összefoglaló: prioritás mátrix

| Komponens | Fájl | Prioritás | ql-all célpont | Közvetlen átemelés? |
|---|---|---|---|---|
| `FileTree` + `FileTreeNode` | `Utils/FileTree.swift` | **MAGAS** | Archive (P7) | Igen, MIT |
| `OutlinePreviewVC` + ValueTransformer-ek | `PreviewVCs/OutlinePreviewVC.swift` | **MAGAS** | Archive (P7) | Igen, MIT |
| Lexer lookup tábla (basename + alias) | `Previews/CodePreview.swift` | **MAGAS** | Code (P6) LanguageSpec | Referencia |
| `TablePreviewVC` | `PreviewVCs/TablePreviewVC.swift` | **KÖZEPES** | — (tartalék, Subtitle tábla) | Igen, MIT |
| `FileTreeTests` + fixture-ök | `GlanceTests/` | **KÖZEPES** | ql-all tesztek | Igen, MIT |
| `File.swift` typed error pattern | `Utils/File.swift` | **ALACSONY** | `TextFileReader` ref. | Referencia |
| 3-kategóriás OSLog minta | `Shared/Utils/Log.swift` | **ALACSONY** | `QLAllLog` refactor | Referencia |
| WKWebView / HTMLRenderer / Go | teljes rendering stack | **NEM** | — | Tiltott arch. |

---

## Mikor vegyük elő?

| Fázis | Glance komponens |
|---|---|
| **P6 — Code** | Lexer basename + alias tábla → `LanguageSpec` |
| **P7 — Archive** | `FileTree` + `OutlinePreviewVC` + összes `ValueTransformer` + `FileTreeTests` |
