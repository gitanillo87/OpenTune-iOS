# OpenTune iOS

Port a iOS, escrito desde cero en **Swift + SwiftUI**, de OpenTune (el cliente de YouTube Music para
Android, cuyo repositorio original ya no está en GitHub: ver *Créditos*). Misma idea, mismas
pantallas, otra plataforma.

> Estado: **0.1.0 — navegación completa, reproducción condicionada.** La app explora, busca y
> muestra el catálogo real de YouTube Music; la reproducción necesita un resolvedor propio o una
> cuenta con cookies. Abajo está explicado por qué y cómo resolverlo.

---

## Qué hay dentro

| Android (OpenTune) | iOS (este repo) |
|---|---|
| Kotlin + Jetpack Compose | Swift 5.9 + SwiftUI |
| Media3 / ExoPlayer | AVPlayer + `MPNowPlayingInfoCenter` |
| InnerTube (Ktor/OkHttp) | `InnerTube.swift` sobre `URLSession` async |
| Hilt | `AppState` + `@EnvironmentObject` |
| Room / DataStore | JSON en Application Support y `UserDefaults` |
| Coil | `ArtworkView` con caché `NSCache` |

Pantallas incluidas:

- **Home**: mixes, novedades, listas y carruseles tal como los manda YouTube Music.
- **Explore**: la página de exploración.
- **Search**: con filtros (todo, canciones, álbumes, artistas, listas) y sugerencias.
- **Library**: canciones que te gustan, historial, listas propias (crear, renombrar, borrar) y
  **archivos locales** (importa un m4a/mp3 y suena offline, sin YouTube).
- **Detalle**: álbum, artista y playlist con cabecera, "Play" y "Shuffle".
- **Reproductor**: pantalla completa, cola reordenable, aleatorio, repetir, like, menú de canción.
- **Ajustes**: calidad, idioma/región, color de acento, cookies, resolvedor de streams.

Además: reproducción en segundo plano, controles en la pantalla de bloqueo y en los auriculares
(`Info.plist` → `UIBackgroundModes: audio`), mini reproductor sobre las pestañas.

## Requisitos

- macOS con **Xcode 15 o superior** (iOS 16+). No se compila en Windows ni en Linux.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- Cuenta de desarrollador para firmar, o AltStore/Sideloadly para instalar en tu iPhone.

## Compilar

```bash
git clone <este-repo> OpenTune-iOS
cd OpenTune-iOS
xcodegen generate
open OpenTune.xcodeproj
```

En Xcode: elige tu equipo en *Signing & Capabilities*, selecciona tu iPhone y pulsa Run.
Para generar un `.ipa` que puedas sideloadear: *Product → Archive → Distribute App → Ad Hoc*.

El proyecto no tiene dependencias externas (ni SPM ni CocoaPods): se abre y compila tal cual.

Sin XcodeGen también vale: crea un proyecto iOS de tipo *App* con SwiftUI, arrastra la carpeta
`OpenTune/` y usa `OpenTune/Info.plist` como Info.plist.

## Reproducción: lo que tienes que saber

La reproducción de audio depende del endpoint `player` de YouTube. A día de hoy YouTube responde
`LOGIN_REQUIRED` / `UNPLAYABLE` a las peticiones anónimas de ese endpoint (y exige atestación con
*tokens* PO), así que la app **no puede** sacar audio "de la nada" aunque la navegación funcione.

`StreamResolver` admite tres fuentes, en este orden:

1. **Archivos locales** — Librería → **+ → Import audio file** copia el m4a/mp3 que elijas al
   contenedor de la app y lo reproduce con `file://`. Es la forma de usar reproductor, cola,
   aleatorio y controles sin depender de YouTube (y sin red).
2. **Resolvedor propio** — en Ajustes → Streams, escribe una plantilla como
   `https://mi-servidor/audio/{id}`. `{id}` se sustituye por el id del vídeo y la app reproduce esa
   URL. Es la vía limpia para quien tenga su propio backend.
3. **Cookies de tu cuenta** — pega la cabecera `Cookie` de una sesión de YouTube Music
   (`SAPISID=...; __SECURE-3PAPISID=...`) en Ajustes → Streams. La app la envía solo al endpoint
   `player`; si tu sesión tiene acceso, el stream se resuelve y se reproduce.

Si nada de eso está configurado, la app enseña el catálogo igual y muestra un aviso claro en el
reproductor con un acceso directo a los ajustes. No hay descargas ni caché de audio de YouTube.

## Cómo está montado

```
OpenTune/
  App/        OpenTuneApp, AppState
  Core/       JSONValue, InnerTube (cliente), Parser (renderers → modelos)
  Models/     Song, MediaRef, Shelf, Page, SearchFilter
  Player/     PlayerEngine (AVPlayer, cola, now playing), StreamResolver
  Store/      SettingsStore, LibraryStore
  Views/      RootView, Home/Explore, Search, Library, Player, Queue, Settings, Components
```

- `JSONValue` evita atar la app a cientos de `Codable` que YouTube cambia cada mes.
- `Parser` busca renderers por nombre (`musicCarouselShelfRenderer`, `musicShelfRenderer`,
  `musicResponsiveListItemRenderer`, `musicTwoRowItemRenderer`) y los convierte en `MediaRef`, así
  que la misma pantalla sirve para home, búsqueda, artista, álbum y playlist.
- Las miniaturas se reescriben a `=w544-h544` para que se vean nítidas.
- El audio elige siempre AAC en MP4 antes que Opus/WebM, que AVPlayer no reproduce bien.

## Limitaciones conocidas

- Sin login OAuth: solo cookies pegadas a mano (el flujo de dispositivo de Google se puede añadir
  después).
- Sin letras, sin descargas, sin Chromecast/AirPlay explícito (el botón de AirPlay del sistema sí
  aparece si lo activas en `PlayerView`).
- Sin notificaciones de "nuevo lanzamiento".
- La paginación de Home/Explore funciona, pero la de listas largas aún carga de golpe.
- `Info.plist` deja ATS abierto (`NSAllowsArbitraryLoads`) para que un resolvedor propio por `http://`
  funcione; si solo vas a usar `https`, quítalo antes de publicar en la App Store.

## Créditos y licencia

GPL-3.0 (ver `LICENSE` y `NOTICE`). Inspirado en OpenTune de Arturo254, que a su vez viene de
InnerTune. Este port está escrito de cero en Swift: no contiene código Kotlin/Java del original.
No está afiliado a YouTube, Google ni a los autores de OpenTune.

El repositorio original de OpenTune fue retirado de GitHub por una disputa de atribución de la
GPL-3.0 entre proyectos del mismo linaje; por eso aquí se mantiene `NOTICE` con la cadena completa
de créditos.
