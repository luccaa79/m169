<div align="left">
  <img src="https://github.com/luccaa79/M169/blob/main/img/titel.png" />
</div>

[![](https://img.shields.io/badge/Luca_Vatrella-FF7F50?style=for-the-badge)](https://github.com/luccaa79)
[![](https://img.shields.io/badge/Kubilay_Yildiz-00FA9A?style=for-the-badge)](https://github.com/K-Y-77)
[![](https://img.shields.io/badge/Nico_Frei-4682B4?style=for-the-badge)](https://github.com/nifrtestacc)
[![](https://img.shields.io/badge/Jon_Gisler-E67E22?style=for-the-badge)](https://github.com/jonigebony)
[![](https://img.shields.io/badge/Lizenz-DAA520?style=for-the-badge)](https://github.com/luccaa79/m169?tab=MIT-1-ov-file)


## 🔍 1 Ausgangslage

Eine ältere Moodle-Instanz muss auf die aktuelle Version als Docker-Container migriert werden, inklusive aller Daten. Dies erfolgt im Rahmen des Modulprojekts und wird in mehreren Schritten durchgeführt.

---

## 📦 2 Installation

### Git installieren

Sicherstellen, dass Git auf dem System installiert ist:

```bash
sudo apt update
sudo apt install git
```

### Git-Repository klonen

Klonen des Repositories:

```bash
git clone https://github.com/luccaa79/m169
cd m169
```

### Skript ausführbar machen (falls nötig)

Falls das Skript nicht ausführbar ist, kann es wie folgt freigegeben werden:

```bash
chmod +x install.sh
```

### Skript ausführen

Anschliessend kann das Installationsskript gestartet werden:

```bash
./install.sh
```

---

## 👋 3 Einführung

In dem folgenden Abschnitt wird die Einführung der neuen Moodle-Instanz nach der Migration vorgenommen. Zuerst werden die Abnahmetests dokumentiert. Anschliessend wird das Einführungsvorgehen, die Einführungsmassnahmen und der Einführungsplan vorgezeigt. 

---

### Testplan

Die Migration der Benutzerkonten sowie die Erreichbarkeit und Funktionalität der neuen Moodle-Instanz werden getestet. Dabei wird folgendermassen vorgegangen:

- Test der Benutzeranmeldung
- Migration der Benutzerkonten
- Erreichbarkeit

Für die Durchführung der Tests werden die folgenden Testmethoden verwendet:

- Funktionstest
- Vergleichstest
- Manueller Test

Bei den Tests wurden bewusst einige Sachen nicht getestet. Dazu zählen allgemeine Lasttests mit vielen gleichzeitig angemeldeten Benutzern, Sicherheitstest, oder individuelle Spezialfälle der Benutzer.

---

### Testfälle

#### Testfall 1 – Benutzeranmeldung

| Bereich | Beschreibung |
|---|---|
| Prüfung | Benutzer kann sich mit Benutzername und Passwort anmelden. |
| Erwartetes Ergebnis | Anmeldung funktioniert und Benutzer landet auf seiner Seite. |
| Testmethode | Funktionstest |
| Ergebnis | Erfolgreich, dem angemeldeten Benutzer werden die Moodle-Kurse angezeigt. |
| Status | Bestanden |

#### Fazit

Die Benutzeranmeldung funktioniert wie erwartet.
Es wurden keine Abweichungen festgestellt.
Die Funktion kann produktiv eingesetzt werden.

---

#### Testfall 2 – Benutzerkontenmigration

| Bereich | Beschreibung |
|---|---|
| Prüfung | Benutzerkonten wurden korrekt übernommen. |
| Erwartetes Ergebnis | Namen, E-Mail-Adressen und weitere Daten stimmen. |
| Testmethode | Funktionstest, Vergleichstest |
| Ergebnis | Daten stimmen mit alter Moodle-Datenbank überein. Es wurde aber nur ein einzige Benutzer übernommen. Mehr als dieser Benutzer war nicht in der Datenbank vorhanden. |
| Status | Bestanden |

#### Fazit

Die Benutzerdaten wurden korrekt aus der alten Moodle-Datenbank übernommen.
Es konnten keine fehlerhaften oder fehlenden Daten festgestellt werden.
In der Datenbank befand sich aber nur ein Benutzer, nicht wie vermutet mehrere. Dies ist eine kleine, aber feine Abweichung.

---

#### Testfall 3 – Erreichbarkeit

| Bereich | Beschreibung |
|---|---|
| Prüfung | Moodle-Weboberfläche ist erreichbar. |
| Erwartetes Ergebnis | Benutzer kann problemlos zugreifen. |
| Testmethode | Manueller Test |
| Ergebnis | Zugriff erfolgreich, die Moodle-Weboberfläche wird angezeigt. |
| Status | Bestanden |

#### Fazit

Die Moodle-Weboberfläche ist über den Browser erreichbar.
Der Zugriff funktioniert ohne Fehler oder auffällige Ladeprobleme.
Die Funktionalität der Plattform ist erfolgreich.

---

### Testprotokoll

| Datum | Tester | Testfall | Ergebnis |
|---|---|---|---|
| 27.05.2026 | Luca Vatrella | Benutzeranmeldung | Erfolgreich |
| 27.05.2026 | Luca Vatrella | Benutzerkonten Übernahme | Erfolgreich |
| 27.05.2026 | Luca Vatrella | Erreichbarkeit der Weboberfläche | Erfolgreich |

#### Zusammenfassung

Alle definierten Testfälle wurden erfolgreich durchgeführt. Die Grundfunktionalitäten der Moodle-Migration funktionieren korrekt. Es wurden keine kritischen Fehler festgestellt.

#### Empfehlungen

- Durchführung späterer Lasttests
- Durchführung von Sicherheitstests

---

### Einführungsvorgehen

Die Einführung erfolgt schrittweise in mehreren Phasen. Es ist darauf zu achten, dass die Einführung genau nach dieser Reihenfolge durchgeführt wird:

1. Vorbereitung der Zielumgebung
2. Sicherung der bestehenden Moodle-Datenbank
3. Migration der Daten
4. Funktionstests
5. Produktive Freischaltung
6. Abschlusskontrolle

---

### Einführungsmassnahmen

- Backup der alten Moodle-Instanz erstellt
- Neue Serverumgebung vorbereitet
- Benutzerkonten migriert
- Datenbank geprüft
- Webzugriff getestet
- Funktionstests durchgeführt

---

### Einführungsplan

Hier wird der Einführungsplan vorgestellt, den es zu beachten gilt. Als erstes sind die Meileinsteine deklariert, die erreicht werden müssen, um das Projekt sauber und ohne Probleme abschliessen zu können. Anschliessend wir die Detailplanung dargestellt.

| Meilenstein | zu erreichender Status |
|---|---|
| Server vorbereitet | ✅ Abgeschlossen |
| Backup erstellt | ✅ Abgeschlossen |
| Daten migriert | ✅ Abgeschlossen |
| Tests erfolgreich | ✅ Abgeschlossen |
| Plattform freigegeben | ✅ Abgeschlossen |

#### Detailplanung

Vorbereitung:

- Installation der neuen Moodle-Umgebung
- Konfiguration der Datenbank
- Netzwerkzugriffe konfigurieren

Migration:

- Export der alten Datenbank
- Import in neue Umgebung
- Kontrolle der Benutzerdaten

Testphase:

- Anmeldung testen
- Benutzerkonten prüfen
- Erreichbarkeit kontrollieren

---

### Abnahmeorganisation

Die Abnahme erfolgt nach einer erfolgreichen Durchführung aller zuvor definierten Testfälle.

#### Abnahmekriterien

- Benutzeranmeldung funktioniert
- Benutzerkonten wurden korrekt übernommen
- Moodle-Weboberfläche ist erreichbar
- Keine kritischen Fehler vorhanden

#### Verantwortlichkeiten

| Rolle | Aufgabe |
|---|---|
| Projektleiter | Organisation der Migration |
| Tester | Durchführung der Funktionstests |
| Auftraggeber | Endabnahme der migrierten Moodle-Instanz. |

---

## 🪞 4 Reflexion

Zum Schluss erfolgt eine Reflexion aller Teilnehmenden an diesem Projekt. Hier werden wir unsere persönliche Meinung und unser Gefühl zu diesem Projekt äussern.

** Jon Gisler: ** Ich habe im Projekt vor allem bei der Kontrolle geholfen und verschiedene Arbeiten überprüft. Dadurch konnten kleinere Fehler noch rechtzeitig erkannt werden. Positiv fand ich, dass ich das Team unterstützen konnte, wo Hilfe gebraucht wurde.
Beim nächsten Projekt möchte ich mich aktiver an den Hauptaufgaben beteiligen und früher mehr Verantwortung übernehmen.

** Nico Frei: ** Ich habe im Projekt viele unterschiedliche Aufgaben übernommen und oft dort geholfen, wo gerade Unterstützung nötig war. Besonders gut fand ich die Zusammenarbeit im Team und dass wir gemeinsam Lösungen finden konnten.
Teilweise waren die Leitfragen und Anforderungen aber etwas unklar, weshalb man manchmal nicht genau wusste, was eigentlich erwartet wird. Beim nächsten Mal würde ich offene Fragen früher ansprechen und genauer klären.

** Kubilay Yildiz: ** Ich war hauptsächlich für die Dokumentation zuständig und habe darauf geachtet, dass die Arbeitsschritte und Tests sauber festgehalten werden. Positiv war, dass dadurch eine übersichtliche Dokumentation entstanden ist.
In Zukunft würde ich die Dokumentation noch direkter während der Arbeit führen, damit weniger nachgetragen werden muss.

** Luca Vatrella: ** Ich war hauptsächlich für das Funktionieren des Skripts verantwortlich und habe mich um die technischen Probleme gekümmert. Es war gut zu sehen, dass die wichtigsten Funktionen am Ende zuverlässig funktioniert haben.
Für ein nächstes Projekt würde ich technische Tests noch früher durchführen und mich noch enger mit dem Team absprechen.





