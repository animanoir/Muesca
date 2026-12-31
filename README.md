# Muesca

Biblioteca de sonidos local para macOS: escuchar, buscar y arrastrar directo a Ableton Live o Max/MSP. Swift y AppKit, sin dependencias.

## Instalar

Pide macOS 14 y las Command Line Tools (`xcode-select --install`).

```sh
./build-app.sh install
open /Applications/Muesca.app
```

## Usar

| Acción | Cómo |
|---|---|
| Añadir carpetas | **Add folder**, ⌘O, o soltarlas en la ventana o en el icono del Dock |
| Quitar, reescanear | Clic derecho en la carpeta. Quitarla nunca borra archivos |
| Escuchar | ↑ ↓ para recorrer, espacio para parar o repetir, clic en la onda para saltar |
| Buscar | ⌘F. `metal -loud` busca "metal" sin "loud" |
| Llevar a Live o Max | Arrastrar la fila. ⌘C copia el archivo |
| Mantener encima de Live | **Float over Live**, ⌘T |

## Tags en el nombre

`balero_seco+mechanical+dry.wav` es el sonido `balero_seco` con dos tags. El nombre del archivo es la fuente de verdad; `~/Library/Application Support/Muesca/library.sqlite` es solo caché, salvo la lista de carpetas.

## Estructura

- `Sources/MuescaCore`: nombres, escaneo, búsqueda, ondas y SQLite. Sin AppKit, con pruebas (`swift test`, que pide Xcode).
- `Sources/Muesca`: la app.
- `.github/workflows/build.yml`: compila, prueba y captura la app en una Mac. Solo se lanza a mano.

## Pendiente

- [x] Carpetas, lista, búsqueda y reproducción
- [x] Arrastrar a Live y Max
- [ ] Escribir tags desde la app (renombra el archivo y su `.asd`, avisa si un Live Set lo usa)
- [ ] Playlists, Anchor y Tray
- [ ] Cortar a mano: quitar partes, guardar como nuevo o reemplazar

La tipografía Chakra Petch usa la licencia OFL (`Resources/Fonts/OFL.txt`).
