# DraftTool — Developer Bootstrap 0.0.1

SketchUp 2026 / Windows. Projekt narzędzi do dokumentacji technicznej.

## Instalacja (jednorazowa)

Wymagany Git for Windows. W Git Bash:

```bash
git clone --branch develop https://github.com/laprafal/DraftTool.git
cd DraftTool
bash install-dev.sh
```

Jeżeli repozytorium jest już sklonowane, w jego katalogu wykonaj `git pull --ff-only origin develop` i `bash install-dev.sh`. Instalator zapisuje bezwzględną ścieżkę do Git Bash. PowerShell nie jest wymagany.

Jeżeli SketchUp jest już otwarty, w Developer > Ruby Console wklej jednorazowo:

```ruby
load File.join(ENV['APPDATA'], 'SketchUp', 'SketchUp 2026', 'SketchUp', 'Plugins', 'drafttool_dev.rb')
```

Alternatywnie otwórz SketchUp ponownie. W menu Extensions > DraftTool DEV uruchom Smoke test. Test tylko odczytuje informacje o aktywnym modelu.

## Kolejne aktualizacje

- Update from GitHub + Reload — git pull --ff-only z develop, następnie nowa instancja modułu runtime.
- Reload local code — przeładowanie bez pobierania.
- Smoke test — kontrola załadowanej wersji.
- Diagnostics — raport z wersją, commitem i logami, do skopiowania.

Aktualizacja wymaga czystego lokalnego repozytorium i brancha develop. Nie nadpisuje lokalnych zmian. Jeśli nowy runtime nie daje się załadować, poprzedni pozostaje w pamięci; repozytorium na dysku pozostaje na pobranym commicie. Kod ładowany w runtime nie powinien tworzyć menu, timerów, observerów ani modyfikować modelu na poziomie pliku. Zmiany samego loadera wymagają ponownego uruchomienia instalatora i wczytania pliku loadera w Ruby Console (lub restartu SketchUpa). Git pull działa synchronicznie, więc może chwilowo blokować interfejs. Pierwsza wersja nie jest jeszcze przetestowana w SketchUpie.

## Plan

Najpierw test loadera. Następnie odczyt przekroju, kreskowanie ścian i uproszczone widoczne obrysy. Branch main pozostaje na stabilne wersje. Na tym etapie nie ma geometrii ani pakietu RBZ.
