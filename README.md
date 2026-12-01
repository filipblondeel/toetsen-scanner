# Toetsen scanner

Een Mac-app (macOS 14 of nieuwer) die gescande, ingevulde toetsen omzet in lege vragenbladen:
PDF's in grijstinten zonder de antwoorden, met de afbeeldingen goed zichtbaar, één bundel per vak.

## Bouwen
    ./build-app.sh        # maakt "Toetsen scanner.app"

## Gebruik
1. Haal gescande toetsen binnen, op een van deze manieren:
   - **Scan** (⌘K): scant rechtstreeks met je scanner (USB of netwerk), via de glasplaat of de documentinvoer.
     Altijd in kleur, standaard 300 dpi. Scans worden bewaard in Afbeeldingen ▸ Toetsen scanner scans.
   - **Archief ▸ Importeer van iPhone of iPad ▸ Scan documenten**: gebruikt de camera van je iPhone.
   - **Voeg scans toe** (⌘O) of sleep bestanden in het venster: PDF, JPEG, PNG, HEIC of TIFF.
     Eén bestand mag meerdere toetsen bevatten.
2. Het vak wordt uit de paginakop gelezen (trefwoorden in het Nederlands, Frans, Engels en Duits).
   Een stapel wordt gesplitst waar het vak verandert. Wijzig het vak met de keuzelijst of met de
   rechtermuisknop op een toets.
3. Antwoorden in blauwe, rode, groene of andere gekleurde inkt worden automatisch verwijderd.
   Potlood verwijderen is optioneel.
4. Afbeeldingen worden herkend (blauwe stippelkaders) en blijven duidelijk in grijstinten. Klik met
   het gereedschap Selecteer op een blauw kader (of een rood/groen gebied) om grepen te krijgen:
   sleep aan een greep om de grootte te wijzigen, of sleep binnenin om te verplaatsen.
   Zodra je een herkende afbeelding aanpast, worden de afbeeldingen op die pagina vaste gebieden.
   "Niet bewaren" stopt de bescherming, en "Zet automatische afbeeldingsherkenning terug"
   (in het "…"-menu) maakt dat ongedaan.
5. Verbeter wat de automatische opschoning miste: **Wisgebied** (rood) voor antwoorden in zwarte
   balpen, **Bewaar als afbeelding** (groen) voor tekeningen die niet opgeschoond mogen worden.
6. Bewerk pagina's zoals in Voorvertoning (menu Extra, de knoppenbalk, of rechtermuisknop op een miniatuur):
   - Roteer ⌘L / ⌘R, spiegel horizontaal/verticaal, snijd bij (gereedschap Snijd bij, dan de knop of ⇧⌘K)
   - Pas aan… (⌥⌘C): belichting, contrast, scherpte en rechtzetten, plus Zet automatisch recht voor scheve scans
   - Markeringen: tekst, rechthoek, ovaal, lijn, pijl en schets, in zwart of grijs. Ze komen bovenop de
     opgeschoonde pagina, worden dus nooit gewist, en komen als scherpe vectorafbeelding in de PDF.
   - Sleep miniaturen om de paginavolgorde te wijzigen. Zet pagina terug naar origineel maakt alle
     bewerkingen van een pagina ongedaan.
   - Verplaats pagina's naar een andere toets: sleep de miniatuur op een toets in de lijst links, of
     klik met de rechtermuisknop ▸ Verplaats naar toets / Verplaats naar nieuwe toets. Een toets die
     leeg wordt, verdwijnt (⌘Z brengt hem terug).
   - Meerdere pagina's tegelijk: ⌘-klik om pagina's toe te voegen, ⇧-klik voor een reeks, of
     rechtermuisknop ▸ Selecteer alle pagina's. Slepen en de acties in het rechtermuisknopmenu
     gelden dan voor alle geselecteerde pagina's.
   - Herstel/Opnieuw met ⌘Z / ⇧⌘Z. Bewerkingen zijn niet-destructief: de originele scan blijft altijd bewaard.
7. **Voorvertoning** (⇧⌘P) toont de PDF van het huidige vak precies zoals Exporteer hem maakt, geopend op
   de pagina waar je bent, zonder iets te bewaren. Van daaruit kun je afdrukken of openen in Voorvertoning.
8. ⌘E exporteert één PDF in grijstinten per vak (Wiskunde.pdf, Chemie.pdf, …).

## Opdrachtregel
    "Toetsen scanner.app/Contents/MacOS/TestCleaner" --cli --out MAP [--pencil] [--debug] scans…

Zelftests: `--test-open-files <pdf>`, `--test-multi-pages <pdf>`, `--test-move-pages <pdf>`, `--test-rotation <pdf>`, `--test-preview-areas <pdf>`, `--test-remove <pdf>`,
`--test-requestor` (iPhone-menu), `--test-scanner` (maakt verbinding met de eerste scanner, zonder te scannen),
`--snapshot <pdf> <png>` (afbeelding van het hoofdvenster).
Stappen van scanner en iPhone-import worden bijgehouden in `~/Library/Logs/Toetsen scanner/device-import.log`.

## Beperkingen
- Antwoorden in zwarte balpen zien er hetzelfde uit als de gedrukte tekst; wis die met de hand.
- Is de gedrukte tekst zelf gekleurd (bv. blauwe titels), zet die kleur dan uit in de instellingen.
