# PerformanceRecorder for SubwaySim 2

[English](#english) · [Deutsch](#deutsch)

---

## English

A mod for SubwaySim 2 beta testers. While you play, it records where the frame time goes and logs every
stutter together with what was happening in the game at that moment. Send the report to the developers
so they can find the cause.

It does not change gameplay, graphics or game settings. It only measures and writes files.
This is a community mod, not made or supported by Simuverse.

### Install

1. Close the game.
2. Download `PerformanceRecorder_v1.pak` from the [latest release](https://github.com/divadsn/SubwaySim2-PerformanceRecorder/releases/latest).
3. Copy it into `Documents\My Games\SubwaySim 2\Mods` (create the `Mods` folder if it does not exist).
4. Start the game.

To uninstall, close the game and delete the file from `Mods`.

### While playing

Play as usual, recording runs automatically.

| Key | What it does |
|---|---|
| `F6` | **Marker.** Press it whenever you notice a stutter or a slowdown. |
| `Shift` + `F6` | Save the report right now. |

### Sending a report

When you quit to the menu or close the game, the report is saved to `Documents\My Games\SubwaySim 2`.
Send these two files:

- `PerfRecorder_<date>_<time>.lua`: the report.
- `log.txt`: **copy it before you start the game again**, because the game overwrites it on every start.

Also write a few words about what you did: map, mode (free play, timetable, scenario), whether you drove
yourself or let the AI drive, and anything unusual you noticed.

Tips:

- Remove other performance mods (for example the JIT cache mod) while recording, they change the results.
- The report contains no personal data, only game information: map, camera position, train counts,
  your graphics settings and installed mods.

### Building from source

Clone this repository into the [SubwaySim 2 Modding SDK](https://github.com/SimuverseInteractive/SubwaySim2-ModdingSDK)
as `Plugins/SubwaySim_Extern/PerformanceRecorder`, import `Lua/` as Lua assets and cook it as a DLC
named `PerformanceRecorder`. Settings (thresholds, hotkeys, which probes run) are in `Lua/Settings.lua`.

---

## Deutsch

Eine Mod für Beta-Tester von SubwaySim 2. Während du spielst, zeichnet sie auf, wofür die Zeit pro Bild
verbraucht wird, und protokolliert jeden Ruckler zusammen mit dem, was in diesem Moment im Spiel passiert
ist. Schick den Bericht an die Entwickler, damit sie die Ursache finden können.

Die Mod verändert weder Gameplay noch Grafik oder Spieleinstellungen. Sie misst nur und schreibt Dateien.
Dies ist eine Community-Mod, sie stammt nicht von Simuverse und wird nicht von Simuverse unterstützt.

### Installation

1. Spiel beenden.
2. `PerformanceRecorder_v1.pak` aus dem [neuesten Release](https://github.com/divadsn/SubwaySim2-PerformanceRecorder/releases/latest) herunterladen.
3. Die Datei nach `Dokumente\My Games\SubwaySim 2\Mods` kopieren (den Ordner `Mods` anlegen, falls er fehlt).
4. Spiel starten.

Zum Deinstallieren das Spiel beenden und die Datei aus `Mods` löschen.

### Beim Spielen

Spiel ganz normal, die Aufzeichnung läuft automatisch.

| Taste | Funktion |
|---|---|
| `F6` | **Markierung.** Drücken, sobald du einen Ruckler oder Einbruch bemerkst. |
| `Umschalt` + `F6` | Bericht sofort speichern. |

### Bericht senden

Wenn du ins Menü zurückkehrst oder das Spiel beendest, wird der Bericht in
`Dokumente\My Games\SubwaySim 2` gespeichert. Schick diese zwei Dateien:

- `PerfRecorder_<Datum>_<Uhrzeit>.lua`: der Bericht.
- `log.txt`: **vor dem nächsten Spielstart kopieren**, weil das Spiel sie bei jedem Start überschreibt.

Schreib außerdem kurz dazu, was du gemacht hast: Karte, Modus (freies Spiel, Fahrplan, Szenario), ob du
selbst gefahren bist oder die KI, und was dir sonst aufgefallen ist.

Hinweise:

- Andere Performance-Mods (zum Beispiel die JIT-Cache-Mod) während der Aufzeichnung entfernen, sie
  verfälschen die Ergebnisse.
- Der Bericht enthält keine persönlichen Daten, nur Spielinformationen: Karte, Kameraposition,
  Anzahl der Züge, deine Grafikeinstellungen und installierte Mods.

### Selbst bauen

Dieses Repository in das [SubwaySim 2 Modding SDK](https://github.com/SimuverseInteractive/SubwaySim2-ModdingSDK)
als `Plugins/SubwaySim_Extern/PerformanceRecorder` klonen, `Lua/` als Lua-Assets importieren und als
DLC mit dem Namen `PerformanceRecorder` cooken. Einstellungen (Schwellwerte, Tasten, aktive Messpunkte)
stehen in `Lua/Settings.lua`.

---

License / Lizenz: [MIT](LICENSE)
