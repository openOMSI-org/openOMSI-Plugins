# Tempomat & Retarder Plugin für openOMSI

Ein komfortables Tempomat-Plugin für **openOMSI** mit integriertem HUD-Panel, Zonen-Schnellwahl, intelligentem Berg-Retarder, Vollgas-Modus für Verspätungen und frei belegbaren Tasten.

---

## ✨ Funktionen

* **Temporärer Tempomat:** Übernimmt auf Knopfdruck die aktuelle Geschwindigkeit (ab 5 km/h) und hält sie zuverlässig.
* **Intelligenter Retarder & Bergbremse:**
  * Erkennt automatisch, ob der Bus einen eigenen Retarder besitzt, und steuert diesen bevorzugt an.
  * Verfügt der Bus über keinen Retarder (oder reicht die Bremswirkung bergab nicht aus), greift sanft und ruckfrei die Betriebsbremse als Ersatz-Retarder ein.
* **Weiche Bremsrampe:** Beim Herunterschalten auf niedrigere Zonen (z. B. von `50` auf `30 km/h`) baut sich der Bremsdruck sanft auf, damit Fahrgäste nicht durchgeschüttelt werden.
* **OMSI-Standardgas & Berg-Automatik:**
  * Beschleunigt im Normalbetrieb mit max. **70 % Gas** (entspricht dem normalen Gasgeben in OMSI).
  * Erkennt Steigungen automatisch und gibt bergauf bei Bedarf **100 % Kickdown**.
* **Vollgas-Modus (100 %):** Per Tastendruck (`V`) oder Button aktivierbar, um Verspätungen schnell aufzuholen.
* **Live-Telemetrie:** Zeigt im Panel in Echtzeit die aktuelle Gas- und Bremsstärke in Prozent an.
* **Haltestellenbrems-Sperre:** Blockiert bei aktivem Tempomat versehentliche Türfreigaben/Haltestellenbremsen (praktisch, wenn `Numpad -` zum Herunterregeln genutzt wird).
* **Sofort-Abschaltung beim Bremsen:** Sobald du selbst auf die Bremse trittst, schaltet sich der Tempomat sofort ab und gibt alle Pedale frei.

---

## 📥 Installation

1. Öffne den **openOMSI-Launcher**.
2. Gehe zu **Einstellungen → Allgemein** und stelle sicher, dass **Plugins deaktivieren** ausgeschaltet ist.
3. Öffne den Ordner `Plugins` in deinem openOMSI-Verzeichnis (z. B. `openOMSI/Plugins/`).
4. Speichere die Datei `tempomat.lua` direkt in diesem Ordner.
5. Starte openOMSI (oder aktiviere das Plugin im Launcher unter **Plugins**).

---

## 🎮 Standard-Steuerung

Alle Tasten lassen sich im Launcher (**Plugins → Einstellungen**) oder direkt im Spiel über den Button **`Tasten`** anpassen.

| Aktion | Standard-Taste | Beschreibung |
| :--- | :--- | :--- |
| **Tempomat Ein / Aus** | `C` | Speichert aktuelles Tempo oder schaltet Tempomat ab |
| **+1 km/h** | `Numpad +` / `Bild Hoch` | Erhöht Zielgeschwindigkeit um 1 km/h |
| **-1 km/h** | `Numpad -` / `Bild Runter` | Verringert Zielgeschwindigkeit um 1 km/h |
| **Zone 10 km/h** | `1` (Zahlenreihe) | Setzt Tempo direkt auf 10 km/h (Spielstraße) |
| **Zone 20 km/h** | `2` (Zahlenreihe) | Setzt Tempo direkt auf 20 km/h |
| **Zone 30 km/h** | `3` (Zahlenreihe) | Setzt Tempo direkt auf 30 km/h |
| **Zone 50 km/h** | `5` (Zahlenreihe) | Setzt Tempo direkt auf 50 km/h (Innerorts) |
| **Zone 60 km/h** | `6` (Zahlenreihe) | Setzt Tempo direkt auf 60 km/h |
| **Maximal-Tempo** | `9` (Zahlenreihe) | Setzt Tempo auf Bus-Höchstgeschwindigkeit (Standard: 85 km/h) |
| **Vollgas-Modus (100 %)** | `V` | Schaltet zwischen 70 % Normalgas und 100 % Vollgas um |
| **Maus für Panel freigeben** | `F10` | Aktiviert den Mauszeiger, um Buttons im Panel anzuklicken |
| **Not-Aus / Abschalten** | *Eigene Bremstaste* | Schaltet den Tempomat sofort aus |

---

## ⚙️ Tasten anpassen

1. Klicke im Spiel (nach Drücken von `F10`) oben rechts im Tempomat-Fenster auf **`Tasten`** – oder öffne im Launcher **Plugins → Einstellungen**.
2. Trage die gewünschten englischen Tastennamen ein:
   * Buchstaben: `KeyA` bis `KeyZ` (z. B. `KeyC`)
   * Obere Zahlenreihe: `Digit0` bis `Digit9` (z. B. `Digit3`)
   * Numpad: `Numpad0` bis `Numpad9`, `NumpadAdd`, `NumpadSubtract`
   * Funktionstasten: `F1` bis `F12`
3. Die Beschriftung auf den Buttons im Panel passt sich automatisch an deine gewählten Tasten an.
