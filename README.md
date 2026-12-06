> **Rozwój wstrzymany (06.12.2026).** Eksperymenty i wyniki zapisano na [archive/drafttool-2d-experiments](https://github.com/laprafal/DraftTool/tree/archive/drafttool-2d-experiments). Następny etap: reprezentacje techniczne w CabinetTool. Kod poniżej pozostaje dostępny jako archiwalna dokumentacja.

# DraftTool — dokumentacja techniczna (0.0.24-dev)

SketchUp 2026 / Windows. Wersja rozwojowa.

## Instalacja (jednorazowa)

W Git Bash (wymagany Git for Windows):

```bash
git clone --branch develop https://github.com/laprafal/DraftTool.git
cd DraftTool
bash install-dev.sh
```

Jeżeli repozytorium jest już sklonowane, w jego katalogu wykonaj `git pull --ff-only origin develop` i `bash install-dev.sh` tylko w przypadku pierwszej instalacji lub zmian loadera.

Jeżeli SketchUp jest otwarty, można jednorazowo w Ruby Console wykonać:

```ruby
load File.join(ENV['APPDATA'], 'SketchUp', 'SketchUp 2026', 'Plugins', 'drafttool_dev.rb')
```

## Aktualizacja

Rozszerzenia → DraftTool DEV → Update from GitHub + Reload.
Loader pozostaje bez zmian. Wymaga brancha develop i czystego lokalnego repozytorium.
Po reorganizacji menu jednorazowy restart SketchUp usuwa stare wpisy z bieżącej sesji.

## Codzienna praca

Rozszerzenia → DraftTool:

- Generuj rzut wektorowy: widok z góry, rzut równoległy, opcjonalny poziomy przekrój. Limit powierzchni 0 oznacza brak filtrowania ciężkich obiektów. Wyższe limity pomijają całe ciężkie grupy główne, nie upraszczają siatki. Ukryj poprzedni podgląd przed renderowaniem.
- Przekrój i kreskowanie: wymaga poziomej płaszczyzny przekroju; wybierz źródło ścian i rozstaw.
- Narzędzia pomocnicze: diagnostyka ciężkich komponentów, dziedziczenie tagów po rodzicu, DO_UKRYCIA według folderów.

Wynik jest tymczasowym podglądem po prawej stronie modelu. Następny podgląd zastępuje poprzedni.
Renderer przekazuje tymczasową kopię SKP do LayOut. Kopia diagnostyczna jest opcjonalna; log znajduje się w %LOCALAPPDATA%/DraftTool/logs/diagnostyka.log.

## Tagi pomocnicze

DO_UKRYCIA według folderów tworzy oddzielne tagi, np. DO_UKRYCIA – KUCHNIA oraz DO_UKRYCIA – SYPIALNIA, w istniejących folderach nadrzędnych. Identyfikuje pomieszczenie po tagach rodziców lub jednoznacznych tagach wewnątrz grupy. Może przenieść też grupy ze starego globalnego DO_UKRYCIA. Brak lub konflikt danych nie powoduje losowego przypisania. Nierozpoznane grupy pozostają bez zmian, z raportem w konsoli.

Zablokowane obiekty, surowe krawędzie i powierzchnie oraz podglądy pozostają bez zmian. Retagowanie wpływa na widoczność i może wymagać sprawdzenia scen. Zmiany wykonywane są w otwartym projekcie; Ctrl+Z cofa całą operację.

## Kod

- runtime.rb — wejście i obsługa parametrów
- vector.rb — render, filtrowanie i odczyt wektorów
- section.rb — przecięcia, kreskowanie i podgląd
- menu.rb — stałe menu z przeładowywalnym runtime
- diagnostics.rb / tag_tool.rb — narzędzia pomocnicze

Punkt powrotu do 0.0.22-dev: archive/v0.0.22-experiments. Stare algorytmy proxy i próbkowania oraz LineTool nie są używane w aktualnym runtime.
Nowa organizacja i przypisywanie tagów według folderów wymagają testu w SketchUp.
