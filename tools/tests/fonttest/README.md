# Font test for the Windows engine

Draws common Windows fonts normal, bold and italic with GDI and measures the same with DirectWrite. Results in
`fonttest.log` next to the program (Test Link: log `own`); lines that draw nothing end in `BLANK`.

- Build: `x86_64-w64-mingw32-g++ -O2 -municode -mwindows -static -o FontTest.exe fonttest.cpp -ldwrite -lgdi32 -luuid`
- On the iPad: Test Link `/api/download` with the raw link of `FontTest.zip`, then `/api/play`.
- Here: `env -i HOME=/root PATH=$PATH WINEPREFIX=/tmp/wp xvfb-run -a wine FontTest.exe --exit`
