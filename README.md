# DraftTool — archiwum eksperymentów (0.0.30-dev)

**Status: rozwój wstrzymany 6 grudnia 2026.** Kod zachowujemy jako materiał do ponownego wykorzystania, nie jako gotowe narzędzie produkcyjne.

## Cel
Lekkie rysunki techniczne z modeli SketchUp 2026, do wymiarowania i składania w LayOut. Pełny model 3D pozostaje źródłem projektu.

## Co sprawdziliśmy

| Podejście | Wynik |
| --- | --- |
| Geometryczny przekrój poziomy | Dobre kontury ścian; nie obejmuje automatycznie całego wyposażenia poniżej płaszczyzny. |
| Kreskowanie odcinkami | Działało przy właściwym źródle ścian; usunięte z aktywnego kodu na rzecz przyszłych wypełnień. |
| Raycasting / proxy | Powolny, poszarpane kontury, zlewanie wyposażenia; wcześniejszy kod w archive/v0.0.22-experiments. |
| Natywne ścieżki wektorowe LayOut | Możliwy odczyt, lecz koszt renderowania i nadmiar krawędzi oraz problemy widoczności w starym projekcie. |
| Filtrowanie ciężkich obiektów | Przyspiesza, ale pomija również potrzebne wyposażenie. |
| Eksport 2D DXF i import do pustego SKP | Kompletny rysunek; 47 MB DXF, 10 MB wynikowy SKP zamiast 141 MB źródła. Import raportował 251 394 linie. Wektor i hybryda nadal rwały przy przesuwaniu/zoomie; raster płynniejszy, ale nie odpowiada docelowemu sposobowi pracy. |
| Scalanie współliniowych odcinków | Analiza 243 506 krawędzi: 300 łańcuchów, potencjalna redukcja 407 (0,17%), 3,78 s. Bez edycji modelu. |

Douglas–Peucker z analizą tolerancji 0,5/1/2/5 mm rozważano, ale nie wdrożono przed zmianą kierunku.

## Co zachowujemy
- Loader DEV, aktualizacja z GitHub przez Git Bash i przeładowanie bez restartu.
- Przekroje, diagnostyka ciężkich komponentów, TagTool, analiza/scalanie 2D.
- Eksperymentalna stała grupa rzutu, scena dokumentacyjna, publikacja definicji do osobnego lekkiego SKP.
- Publikacja i trwałość wymiarów LayOut po aktualizacji nie zostały potwierdzone w praktyce; sceny i identyfikatory geometrii pozostają otwartym tematem.

## Dlaczego zmieniamy kierunek
Rysunek techniczny nie jest wyłącznie uproszczonym eksportem rzeczywistej geometrii. Blendy, płyty, szczeliny, obrzeża, detale AGD i mebli mogą tworzyć poprawne geometrycznie, lecz niepotrzebne linie. Po eksporcie DXF tracimy semantykę elementów; algorytm nie może niezawodnie rozpoznać, którą równoległą linię zachować.

## Następny etap: CabinetTool
Rozwój nowych komponentów meblowych z dwiema reprezentacjami: pełną wizualizacyjną 3D oraz uproszczoną techniczną, zasilanymi wspólnymi parametrami i współrzędnymi. Rozważamy zagnieżdżone grupy/komponenty i oddzielne tagi reprezentacji przełączane scenami. Techniczna bryła powinna umożliwiać rzuty oraz widoki ścian. Zaczynamy od jednej szafki, testów wymiarów, obrotu i eksportu 2D. Nie wymagamy migracji zamkniętych projektów. Nie rozwijamy obecnie własnego renderera, optymalizacji DXF ani systemu wielor­zutowej dokumentacji.

## Powrót do kodu
`git fetch origin`
`git switch archive/drafttool-2d-experiments`

Uwaga: dotychczasowy loader DEV oczekuje gałęzi develop; archiwum nie jest gałęzią do automatycznej aktualizacji loadera. Główna gałąź i develop pozostają zachowane.
