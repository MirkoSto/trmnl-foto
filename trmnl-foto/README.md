# TRMNL Foto

Aplikacija za iPhone i Android koja šalje fotografije na TRMNL 7.5" DIY Kit
(XIAO ESP32-S3 Plus) preko lokalne Wi-Fi mreže.

Aplikacija sama pretvara fotografiju u 800×480 sa 4 nijanse sive (Atkinson dithering,
izoštravanje, autokontrast), prikazuje pregled u tonovima e-ink panela i šalje gotovu
sliku ploči.

## Ploča

Na ploči mora biti firmver `trmnl_photo_server` (folder `firmware/`).
U `secrets.h` upiši Wi-Fi mrežu (2,4 GHz).

## Korišćenje

1. Izaberi fotografiju, podesi uklapanje, tačkice i belinu.
2. **Pošalji na ploču** → pritisni **D1** na ploči.
3. Aplikacija čeka da se ploča javi, pošalje sliku i (opciono) uspava ploču.

Adresa ploče je podrazumevano `trmnl.local`. Ako je telefon ne pronađe,
u podešavanjima upiši IP adresu koju ploča prikaže na ekranu pri prvom pokretanju.

## Instalacija

Gotove fajlove pravi GitHub Actions. Nalaze se na stranici **Releases**
(za tagove `v*`) ili u **Actions → poslednji build → Artifacts**.

- **Android:** preuzmi `TRMNL-Foto.apk` na telefon i otvori ga
  (jednom dozvoli instalaciju iz nepoznatih izvora).
- **iPhone:** preuzmi `TRMNL-Foto-unsigned.ipa` na Mac i instaliraj ga preko
  [Sideloadly](https://sideloadly.io) svojim Apple ID-jem. Sa besplatnim nalogom
  potpis važi 7 dana.

## Nova verzija

```bash
git tag v1.0.1 && git push --tags
```
