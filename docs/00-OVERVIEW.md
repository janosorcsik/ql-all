# ql-all — Áttekintés és célok

> **A jelenlegi állapotot a gyökérben lévő [`README.md`](../README.md) írja le.**
> Ez a fájl a projekt indulásakor készült; az alábbi szakaszokat 2026-09-23-án
> a kódhoz igazítottuk (Spotlight importer, extension-szám, Mermaid, útvonalak).
>
> A repó: `/Users/janosorcsik/Developer/ql-all` (önálló git repo). A `docs/` alatt
> a kutatás eredménye van referenciaként.

## Cél

Egy saját, modern macOS QuickLook csomag, ami:

1. **Működik macOS 26 (Tahoe) alatt** — a régi `.qlgenerator` API halott (macOS 15-ben törölték).
2. **Preview** (Space lenyomás) — a Finder előnézeti panelben rendes tartalom.
3. **Thumbnail** — a Finder ikon is rendes generált előnézetet kapjon.
   Ez a legnagyobb hiányosság minden létező megoldásban (Unfold-ban **nulla** thumbnail extension van).

> **A (2) és a (3) az első és legfontosabb. Minden más másodlagos.**

## Scope — 7 csoport (felhasználói döntés)

> „minden fájlt se kell lefedni, csak amiket használok"

| # | Csoport | Formátumok | Preview | Thumbnail |
|---|---|---|:---:|:---:|
| 1 | **Video** | mkv, mp4, mov, avi, webm, wmv, flv… | ✅ | ✅ csak a 14 saját-UTI-s konténerre (`mkv mk3d divx m1v vob m2t nsv nuv wtv y4m amv vro tod rec`) |
| 2 | **Markdown** | md, markdown, mdx, rmd, qmd, mkd, mdown, mdwn, mkdn | ✅ | ❌ |
| 3 | **Code** | ~200 kiterjesztés + config (json, yaml, toml, plist…) + `Makefile`/`.env` + SQL + LOG | ✅ | ❌ |
| 4 | **NFO** | nfo, diz | ✅ | ✅ (az ASCII art képként) |
| 5 | **Subtitle** | srt, vtt, ass, ssa, sub, sbv, ttml, lrc | ✅ | ❌ |
| 6 | **Archive** | zip, 7z, rar, tar.*, gz, bz2, xz, iso, pkg, deb, rpm, apk, whl, cbz, cbr | ✅ | ❌ |
| 7 | **EPUB** | epub | ✅ | ❌ (az Apple Books már a borítót rajzolja) |

> ~~Plusz a Video csoportra egy Spotlight metadata importer (`.mdimporter`).~~
> **Nincs a projektben.** A terv (P8) szerepel a 06/08-as doksiban, de a jelenlegi
> `project.yml`-ben nincs ilyen target, és a telepített appban sincs `.mdimporter`.

> **A thumbnail-politika indoklása** a `06-ARCHITECTURE-PLAN.md §0.2`-ben.
> Röviden: a felhasználó döntése — *„videónál ugye mutatsz egy képet belőle, nfonál a
> grafikát, epubnál a könyv borítóját, de a többinél semmi értelme"* —, az EPUB pedig
> azért esett ki, mert az Apple Books extensionje 24:0 arányban nyeri a versenyt
> (`99-KNOWN-ISSUES.md` ISSUE-8).

### ✅ Állapot: KÉSZ (2026-07-27)

A jelenlegi állapot (2026-09-23): **8 csoport, 11 app extension** (8 preview + 3
thumbnail), Spotlight importer nélkül:

```
+ dev.local.qlall.archive.preview     + dev.local.qlall.code.preview
+ dev.local.qlall.epub.preview        + dev.local.qlall.markdown.preview
+ dev.local.qlall.nfo.preview         + dev.local.qlall.nfo.thumbnail
+ dev.local.qlall.subtitle.preview    + dev.local.qlall.torrent.preview
+ dev.local.qlall.video.preview       + dev.local.qlall.video.thumbnail
+ dev.local.qlall.mobi.thumbnail
```

### 🔄 Folytatás — a scope bővült (2026-07-27)

A felhasználó úgy döntött, hogy **letörli az összes többi QuickLook appot**
(Unfold, Book Preview, PreviewText), hogy csak a QLAll maradjon. Ezzel felszabadulnak
azok a UTI-k, amiket eddig más appok birtokoltak, és négy új munkafázis indul:

| Új | Mit |
|---|---|
| **Torrent** csoport | ⤴️ **Visszakerült a scope-ba.** Bencode parser + fájlfa `NSOutlineView`-ban, mint az Archive-nál. A Transmission extensionjét letiltjuk (`pluginkit -e ignore`), az appot nem töröljük. |
| **Tabular** (CSV/TSV) | Táblázat-nézet automatikus fejléc-detektálással, a Code csoporton belül (nem kell új appex). |
| **MOBI / AZW / AZW3** | Saját minimál Swift parser (PDB + MOBI header + EXTH + PalmDOC LZ77). Preview **és** thumbnail (borító). |
| **Mermaid** | `MermaidKit` 1.0.0 (natív; a `BeautifulMermaidSwift`-et lecseréltük, lásd `project.yml`) — csak a Markdown ` ```mermaid ` blokkokban, `NSTextAttachment`-ként. |

Plusz négy bugfix (Code preview attribútum-vesztés, Archive ikonok, EPUB olvashatóság,
Log highlight egyszerűsítése).

> A lépésről lépésre terv (azóta lezárva): [`08-CONTINUATION-PLAN.md`](08-CONTINUATION-PLAN.md)
>
> A tervezett végállapot „9 csoport, 13 appex" volt; ténylegesen **8 csoport,
> 11 appex** lett (a MOBI az EPUB-appexben kapott preview-t, EPUB-thumbnail és
> Spotlight importer nincs).

## Vezérelvek

- ❌ **Nincs webview / Chrome az appban.** Swift + natív AppKit/TextKit/CoreText mindenhol.
  → Ez nem kompromisszum: az Unfold pontosan azért nem tud thumbnailt, mert `WKWebView`-vel renderel.
- ✅ **Ahol lehet, beépített macOS API vagy kész Swift library** — ne írjunk újra semmit.
- ✅ **Csoportokra osztva**: 8 preview + 3 thumbnail appex, egyesével
  ki-bekapcsolható.
- ❌ **Nincs Spotlight / metadata importer** — csak QuickLook.
- ✅ A többi QuickLook appot a felhasználó végül letörölte; a Transmission maradt,
  csak a QuickLook extensionje van letiltva (`make enable`).
- ✅ A videó csoport saját, statikusan linkelt FFmpeg-et használ (nem VidPreview/VidCore),
  és contact sheetet mutat, nem lejátszót.

## Környezet (megerősítve)

| | |
|---|---|
| OS | macOS **26.5.2** (build 25F84), arm64 |
| Xcode | **26.6** (build 17F113) |
| Swift | **6.3.3** (swiftlang-6.3.3.1.3), target `arm64-apple-macosx26.0` |
| Munkakönyvtár | `/Users/janosorcsik/Developer/ql-all` |
| Git repo? | igen, önálló repo (`github.com/janosorcsik/ql-all`) |

## Terjesztési modell (felhasználói döntés)

> „nem akarom publikálni majd app store-ba, csak saját magam használni,
> majd a settingsben a privacy-nál engedélyezem a megnyitásást"

Következmények:

- **Nem kell** notarizáció, nem kell Developer ID.
- **Ad-hoc signing** (`CODE_SIGN_IDENTITY = "-"`) elég — így nincs 7 napos profil-lejárat,
  mint egy ingyenes Apple ID-s Development certnél. A `QuickNFO` projekt pontosan ezt teszi.
- A GPL/AGPL licencű kódok másolása **saját használatra jogilag nem probléma**
  (nincs terjesztés), de higiéniai okból a permisszív forrásokat preferáljuk.
- Az extensionöket a felhasználónak engedélyeznie kell:
  **System Settings → General → Login Items & Extensions → Quick Look**.
- Első indításnál: **Privacy & Security → Open Anyway** (aláíratlan/ad-hoc app).

## Dokumentumok

| Fájl | Tartalom |
|---|---|
| `00-OVERVIEW.md` | ez a fájl |
| `01-PLATFORM-CONSTRAINTS.md` | macOS 26 QuickLook API tények, sandbox, aláírás, csapdák |
| `02-UNFOLD-REVERSE-ENGINEERING.md` | `/Applications/Unfold.app` teljes visszafejtése (referencia-architektúra) |
| `03-PLUGIN-SURVEY.md` | a 17 letöltött plugin projekt felmérése |
| `04-DEPENDENCIES.md` | VidCore, torrent-preview, QLArchives részletek + build blokkolók |
| `05-UTI-CATALOG.md` | **kimért** UTI-táblák, `dyn.*` mechanika, `.ts` csapda, catch-all stratégia. ⭐ **A §0 a projekt legfontosabb szabálya** |
| `06-ARCHITECTURE-PLAN.md` | **a megvalósítási terv** — projektstruktúra, technológiai döntések, csoportonkénti render-terv, fázisok |
| `07-GLANCE-ANALYSIS.md` | a Glance (WKWebView-alapú) elemzése, mit érdemes átvenni |
| `08-CONTINUATION-PLAN.md` | a 2026-07-27-i munkaterv (lezárva, történeti) — bugfixek, UTI-visszahódítás, Torrent / Tabular / MOBI / Mermaid csoportok |
| `99-KNOWN-ISSUES.md` | ⭐ **a 8 platform-akadály és a megoldásuk** + eszköz-tanulságok + újrahasználható eljárások |

## Gyorsindulás

```bash
cd ql-all

make bootstrap      # a projekt saját FFmpeg-je (egyszer)
make test           # parser unit tesztek
make build          # xcodegen + xcodebuild install → build/Root (ad-hoc signing, inkrementális)
make install        # a stale LS-regisztrációk kivezetésével együtt — ez KÖTELEZŐ lépés
make status         # melyik appex van engedélyezve (+ / -)
make logs           # log stream a mi subsystemünkre + a ThumbnailsAgentre

make preview F=path/to/sample.md            # qlmanage -p — a preview appexet hívja
make finder-test F=path/to/sample.nfo       # az EGYETLEN érvényes thumbnail-teszt
```

⚠️ **Amit NE használj:** `qlmanage -t` és a `QLThumbnailGenerator` saját CLI-ből —
mindkettő megkerüli a modern thumbnail extensionöket és a rendszer renderét adja vissza.
Részletek: `99-KNOWN-ISSUES.md` → Eszköz-tanulságok.

```bash
# UTI kimérés egy kiterjesztésre (mit ad a LaunchServices és mire conformál)
swiftc -O /tmp/utidump.swift -o /tmp/utidump   # a snippet: 05-UTI-CATALOG.md §6
/tmp/utidump mkv nfo srt epub md swift zip

# Ki deklarálta azt a UTI-t, és trusted-e?
lsregister -dump | grep -B3 -A12 "uti: *<UTI>"

# Konkurens harmadik feles appex kikapcsolása teszthez
pluginkit -e ignore -i <bundle-id>
```
