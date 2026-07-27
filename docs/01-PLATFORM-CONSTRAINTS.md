# macOS 26 QuickLook — platform-tények és csapdák

Ez a fájl a kutatás során megerősített kőbe vésett szabályokat tartalmazza.
Minden pont vagy Apple-dokumentáció, vagy egy konkrét projekt kódjából/tapasztalatából jön.

---

## 1. Az API generációk

| Generáció | Mi | Állapot macOS 26-on |
|---|---|---|
| `.qlgenerator` CFPlugIn | `CFPlugInFactories` → `QuickLookGeneratorPluginFactory`, type UUID `5E2D9680-5022-40FA-B806-43349622E5B9`, `GeneratePreviewForURL.m` | 🔴 **HALOTT.** macOS 15 (Sequoia) teljesen eltávolította a támogatást. Csak referenciaként használható. |
| Quick Look **Preview Extension** | `NSExtensionPointIdentifier = com.apple.quicklook.preview` | 🟢 Az aktuális API. |
| Quick Look **Thumbnail Extension** | `NSExtensionPointIdentifier = com.apple.quicklook.thumbnail` | 🟢 Az aktuális API. |
| **MediaExtension** (videó) | `EXAppExtensionAttributes` → `com.apple.mediaextension.formatreader` / videodecoder | 🟢 macOS 15+. Ez az AVFoundation-be épül be, így a *rendszer* QuickLook is megtanulja a formátumot. |
| `.mdimporter` Spotlight plugin | `CFPlugInFactories` → `MetadataImporterPluginFactory`, type `8B08C4BF-415B-11D8-B3F9-0003936726FC` | 🟢 Még él (QLVideo v3 használja). Ez adja a **Get Info / Spotlight** metainfót. |

**A mappában lévő halott (`.qlgenerator`) projektek:**
`AsciiDocQuickLook`, `ePub-quicklook`, `QLAddict`, `QLAnsilove`, `qlstephen`.

---

## 2. Preview Extension — a két üzemmód

### A) View-controller alapú (`QLIsDataBasedPreview = false`)

```swift
class PreviewViewController: NSViewController, QLPreviewingController {
    func preparePreviewOfFile(at url: URL) async throws { ... }
}
```

- Ez a default (ha a kulcs nincs megadva).
- Saját `NSView` hierarchiát rakhatsz össze (`WKWebView`, `NSTextView`, `NSOutlineView`, `NSHostingView`).
- `preferredContentSize` beállítható → befolyásolja a QL panel méretét.
- **Unfold mind a 12 extensionben ezt használja.** QLMarkdown, PeekMark, VidPreview, QLArchives, torrent-preview is.

### B) Data-based (`QLIsDataBasedPreview = true`)

```swift
class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    nonisolated func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let reply = QLPreviewReply(dataOfContentType: .html,
                                   contentSize: CGSize(width: 800, height: 600)) { r in
            r.stringEncoding = .utf8
            return htmlData
        }
        reply.title = request.fileURL.lastPathComponent
        return reply
    }
}
```

- `CFBundlePackageType = XPC!`
- Csak adatot adsz vissza (HTML / PDF / image / plain text), a rendszer rendereli.
- Egyszerűbb és robusztusabb, **de nincs interaktivitás** (nincs kattintható link, nincs saját scroll, nincs kijelölés-kezelés).
- Használják: `QuickNFO`, `MermaidViewer`.

**Döntés a ql-all-hoz:** view-controller alapú (A), mert kell interaktivitás
(scroll pozíció, kijelölés+⌘C, videó lejátszás, TOC, fa kinyitás).

---

## 3. Thumbnail Extension

```swift
class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let reply = QLThumbnailReply(contextSize: size) { (ctx: CGContext) -> Bool in
            // rajzolás CoreGraphics-szal
            return true
        }
        handler(reply, nil)
    }
}
```

Három visszatérési forma: `contextSize:drawing:`, `contextSize:currentContextDrawing:`, `imageFileURL:`.

### Kritikus szabályok

- **`QLThumbnailMinimumDimension`** (`NSExtensionAttributes`): ha `0`, minden méretben hívódik.
  VidPreview `0`-t használ.
- **Szűk időkorlát.** A thumbnail extension néhány másodpercen belül végezzen, különben
  a `thumbnaild` kilövi és a Finder generikus ikont mutat.
- **`WKWebView` a thumbnail providerben rossz ötlet.** Aszinkron, offscreen snapshothoz
  window kell, és a sandboxolt thumbnail extension XPC kontextusában bizonytalan.
  → **Natív CoreText / CoreGraphics rajzolás kell.**
  Következmény: a szintaxis-kiemeléshez **saját Swift tokenizer** kell a thumbnailhez,
  nem használható a highlight.js.
- **A Finder agresszíven cache-el.** Fejlesztés közben: `qlmanage -r`, `qlmanage -r cache`,
  `killall Finder`, `killall QuickLookUIService`, `killall thumbnaild`.
- ⚠️ **NE claimelj `public.data`-t thumbnail extensionben!** Az minden fájlra rá lenne hívva,
  és felülírhatná az app ikonokat, képeket, PDF-eket. Thumbnailnél csak konkrét UTI-k.

### Élő megfigyelés a gépen

```
$ pluginkit -mAvvv -p com.apple.quicklook.thumbnail
  (no matches)
```

→ **Nulla thumbnail extension van telepítve.** Sem az Unfold, sem semmi más nem szállít ilyet.
Ez a ql-all fő differenciátora.

---

## 4. Sandbox

- **A sandboxot BE KELL kapcsolni** az extensionökben.
  MermaidViewer `LESSONS_LEARNED.md`: *a sandbox kikapcsolása csendben megtöri az előnézetet.*
- A sandboxolt extension **csak** ezeket olvashatja:
  - az előnézetre kapott fájl (a QuickLook ad rá sandbox extension grantot),
  - a saját bundle-je,
  - a saját containere / app group containere.
- **Az `NSTask` / külső binárisok hívása nem működik** sandboxolt appexben.
  → `qlstephen` `/usr/bin/file` trükkje **NEM átvehető**.
  → `AsciiDocQuickLook` `/usr/local/bin/asciidoctor` hívása **NEM átvehető**.
  (Megoldás AsciiDoc-ra: `asciidoctor.js` bundle-özve WKWebView-ban.)

### Unfold entitlements (működő, sandboxolt referencia — mind a 12 appex azonos)

```xml
com.apple.security.app-sandbox                    true
com.apple.security.application-groups             [group.gg.flew.unfolded]
com.apple.security.assets.movies.read-only        true
com.apple.security.assets.music.read-only         true
com.apple.security.assets.pictures.read-only      true
com.apple.security.files.downloads.read-only      true
com.apple.security.files.user-selected.read-only  true
com.apple.security.network.client                 true   ← csak a licenc-ellenőrzéshez!
```

Nincs `files.all`, nincs temporary-exception, nincs `cs.allow-jit`,
nincs `disable-library-validation`.

**ql-all-nak nem kell `network.client`.** (Unfold-ban ez csak a licencszerver hívás miatt van —
azaz az Unfold QuickLook extensionjei hazatelefonálnak.)

### App Group csapda

MermaidViewer dokumentálja: **App Group fizetős dev accountot igényel.**
Ad-hoc aláírással az entitlement beágyazódik és a sandbox a group container útvonalat
használja — ez lokálisan gyakran működik, de **ezt korán le kell tesztelni egy spike-kal**.

Fallback ha nem működik: minimális/nulla beállítás, minden default bedrótozva,
vagy `CFPreferences` közvetlen suite név nélküli megoldás.

---

## 5. Milyen fájlt kap meg egyáltalán az extension — a routing

macOS a `QLSupportedContentTypes` alapján **UTI-specifikusság szerint** választ generátort.

### A catch-all trükk (Unfold-tól, működik)

Az egyik extension `QLSupportedContentTypes`-ban ott van:

```
public.data
```

`public.data` **minden** fájl UTI-gyökere → az az extension **minden** fájlra
felajánlásra kerül, amit nem visz el egy specifikusabb generátor.

**Miért kell 12+ külön extension és nem egy monolit?**
Mert a specifikusság dönt. Egy dedikált Markdown extension ami `public.markdown`-t claimel,
**megnyeri** a versenyt a `public.data`-t claimelő PlainText extension ellen.
Egy monolit `public.data` extension mindent-vagy-semmit lenne, elvesztené a
specifikussági versenyeket, és a user sem tudná kategóriánként ki/be kapcsolni.

→ **Ez az Unfold legjobb ötlete, és ezt átvesszük.**

### Runtime gate

A `public.data` miatt bejövő fájlokat az extension **újra megvizsgálja** (kiterjesztés,
basename, tartalom-sniffing) és eldönti, melyik renderert használja, vagy bail-el
plain-text fast pathre. Unfold logstringje: `"extension gate: %{public}s saw %{public}s"`.

---

## 6. Nem működő / félreértett dolgok

| Dolog | Valóság |
|---|---|
| `view.window?.title` beállítása | **Nem működik.** A QuickLook ignorálja. QLVideo kódkommentje: `// This doesn't actually do anything :(`. → A metainfót a saját view-ba kell renderelni. |
| `NSTask` sandboxolt appexben | Nem működik. |
| `.qlgenerator` | macOS 15+ alatt halott. |
| `QLSupportsSearchableItems` | Unfold mindenhol `false`. Csak akkor kell, ha a preview tartalmát Spotlightba akarod indexelni. |
| WKWebView + relatív képek | `loadHTMLString(html, baseURL: fileDirectory)` kell, vagy egy `WKURLSchemeHandler`. QLMarkdown trükkje: előbb `loadFileURL(dummy, allowingReadAccessTo: URL(string:"file:///")!)` hogy a webview olvasási jogot kapjon, aztán injektálja a HTML-t. |
| Kép/PDF/Office | Ne nyúlj hozzá, az Apple beépített generátorai jók. Unfold sem linkeli a PDFKit-et. |

---

## 7. Fejlesztői ciklus — hasznos parancsok

```bash
# Regisztrált preview extensionök
pluginkit -mAvvv -p com.apple.quicklook.preview
# Regisztrált thumbnail extensionök
pluginkit -mAvvv -p com.apple.quicklook.thumbnail
# Egy konkrét extension állapota  ( + = enabled, - = disabled, üres = default )
pluginkit -m -v -i <bundle.id>

# Kényszerített (de)regisztrálás
pluginkit -a /path/to/App.app/Contents/PlugIns/X.appex
pluginkit -r /path/to/App.app/Contents/PlugIns/X.appex
pluginkit -e use  -i <bundle.id>     # enable
pluginkit -e ignore -i <bundle.id>   # disable

# Cache reset
qlmanage -r
qlmanage -r cache
killall Finder QuickLookUIService thumbnaild

# Preview tesztelése CLI-ből
qlmanage -p /path/to/file.md
qlmanage -t -s 512 /path/to/file.md   # thumbnail

# Logok
log stream --predicate 'subsystem CONTAINS "quicklook" OR process == "QuickLookUIService"' --level debug
log stream --process thumbnaild --level debug

# UTI ellenőrzés
mdls -name kMDItemContentType -name kMDItemContentTypeTree /path/to/file
```

⚠️ **Ikon PNG-k**: MermaidViewer dokumentálja, hogy `xattr -cr` kell az asseteken,
különben az extended attribute-ok miatt elhasal az aláírás.

---

## 8. Ütközés a már telepített szoftverrel

A gépen **jelenleg telepítve**:

- `/Applications/Unfold.app` (2.7.3) — 12 preview appex, licencelt/trial, `public.data` catch-all.
  A `qltext` (PlainText catch-all) appex **explicit DISABLED** (`-` prefix a pluginkitben),
  a `qlsubtitle` explicit ENABLED (`+`).
- `/Applications/VidPreview.app` (5.1) — preview appex explicit ENABLED (`+`).
- `/Applications/Transmission.app` (4.1.3) — `Contents/PlugIns/QuickLookExtension.appex`,
  bundle ID `org.m0k.transmission.QuickLookExtension`, `com.apple.quicklook.preview`,
  `QLSupportedContentTypes = [org.bittorrent.torrent]`, `QLIsDataBasedPreview = true`,
  principal class `PreviewProvider`, `pluginkit` szerint **explicit ENABLED (`+`)**.
  A binárisában megvan: `creation date`, `created by`, `comment`, `hash`, `announce-list`, `files`
  → mindent mutat, amit a Torrent csoporthoz terveztünk. Thumbnail extensionje **nincs**.
  → **Ezért a Torrent csoport ki van véve a ql-all scope-jából** (lásd `00-OVERVIEW.md`).
  Egy második, ugyanezt a UTI-t claimelő preview extension nemdeterminisztikus győztest adna.

**Az Unfold UTI-deklarációi már átvették a rendszerben az extension→UTI leképezést.**
Bizonyíték (`UTType(filenameExtension:)` a gépen):

```
srt   → gg.flew.unfold.subtitle-srt
ass   → gg.flew.unfold.subtitle-ass
cbz   → gg.flew.unfold.cbz-archive
cbr   → gg.flew.unfold.cbr-archive
fb2   → gg.flew.unfold.fb2
mht   → gg.flew.unfold.mhtml-webarchive
tab   → gg.flew.unfold.tab-separated-values-text
gro   → gg.flew.unfold.gromacs-structure
itp   → gg.flew.unfold.gromacs-include-topology
xvg   → gg.flew.unfold.gromacs-xvg
ndx   → gg.flew.unfold.gromacs-index
top   → gg.flew.unfold.gromacs-topology
mdp   → gg.flew.unfold.gromacs-parameter
sif   → gg.flew.unfold.sif
err   → gg.flew.unfold.plain-error-log
out   → gg.flew.unfold.plain-output-log
```

**Következmény:** ql-all fejlesztése/tesztelése előtt az **Unfold.app-ot el kell távolítani**,
különben zavaros UTI-versenyek lesznek. Vagy — átmenetileg — a ql-all claimelje a
`gg.flew.unfold.*` UTI-kat is (ahogy az Unfold claimeli a Typora/iA Writer/RStudio UTI-kat).
