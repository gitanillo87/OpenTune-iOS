# Notas del port (Android → iOS)

Documento de trabajo: qué se tradujo, qué cambió y por qué.

## Correspondencias

| OpenTune Android | Aquí | Nota |
|---|---|---|
| `InnerTube.kt` (`WEB_REMIX`, `X-YouTube-Client-Name: 67`) | `Core/InnerTube.swift` | Mismo `clientVersion`, cabeceras y endpoints (`browse`, `search`, `next`, `player`, `music/get_search_suggestions`). |
| `YouTube.kt` + `RegexUtils` | `Core/Parser.swift` + `JSONValue.swift` | En vez de rutas fijas, se buscan renderers por clave en el árbol. |
| `MediaItem` / `Song` / `Album` / `Artist` / `Playlist` | `Models/Models.swift` | Un solo `MediaRef` representa cualquier fila o tarjeta navegable. |
| `PlayerConnection` (Media3) | `Player/PlayerEngine.swift` | `AVPlayer`, cola propia, `MPRemoteCommandCenter`. |
| `StreamResolver`/`NewPipe`-style decipher | `Player/StreamResolver.swift` | No se descifra firma: se piden los clientes IOS/ANDROID/ANDROID_VR, que dan URLs directas. |
| `Database` (Room) | `Store/LibraryStore.swift` | JSON atómico en Application Support. |
| `DataStore` (ajustes) | `Store/SettingsStore.swift` | `UserDefaults` + `Codable`. |
| `HomeScreen`, `SearchScreen`… | `Views/*` | SwiftUI, `NavigationStack` y `navigationDestination(for: MediaRef.self)`. |

## Decisiones

1. **Sin dependencias.** Todo con Foundation/SwiftUI/AVFoundation. Menos frágil y compila sin
   resolver paquetes.
2. **Parser tolerante.** `findAll(key:)` recorre el JSON entero: un renderer nuevo o una capa
   `itemSectionRenderer` extra no rompe la pantalla.
3. **Solo AAC.** `StreamResolver.choose` filtra `audio/mp4` y, si un vídeo solo ofrece Opus/WebM,
   falla con un mensaje claro en vez de entregarle a AVPlayer algo que no sabe decodificar.
4. **Cola única.** El índice actual vive en `queue`, así que "reordenar" y "eliminar" no
   desincronizan el ítem en reproducción.
5. **Radio al terminar.** Con `autoplayRadio` activo, al acabar la cola se pide `next` con
   `playlistId: RDAMVM<videoId>` y se añaden hasta 30 temas (la API devuelve 50).
6. **Archivos locales.** La Librería copia el archivo elegido al contenedor de la app
   (`Application Support/OpenTune/Audio`) y lo reproduce con `file://`, sin pasar por YouTube. Sirve
   para probar reproductor, cola y controles sin depender del endpoint `player`.
7. **Compilación en la nube.** `.github/workflows/ios.yml` usa un runner macOS para compilar lo mismo
   que compilaría Xcode en un Mac (simulador + archivo sin firmar) y deja un `.ipa` descargable. Es la
   forma de detectar errores de compilación sin tener el Mac delante; la verificación es la ejecución
   verde en Actions, no el build local.

## Verificado contra la API real (2026-12)

Con `curl`/Python, mismos parámetros que usa la app:

- `browse FEmusic_home` → 3 carruseles ("Song mixes", "This year in music", "New releases").
- `search` con `params` de canciones/álbumes/artistas/listas → 20/20/9/20 filas.
- `browse MPRE…` (álbum) → `musicResponsiveHeaderRenderer` + pista + "Releases for you".
- `browse UC…` (artista) → `musicImmersiveHeaderRenderer` + "Top songs" + "Albums".
- `music/get_search_suggestions` → 6 sugerencias (`searchSuggestionRenderer`).
- `next` con `playlistId: RDAMVM<videoId>` → 50 elementos de cola (`playlistPanelVideoRenderer`).
- `player` anónimo, 9 de diciembre de 2026, vídeo `dQw4w9WgXcQ`:
  `IOS` (5), `ANDROID` (3) y `ANDROID_VR` (28) → `OK` con 27–30 formatos, **todos con `url` directa**
  (ninguno con `signatureCipher`) y sin `&n=`; `itag 140` AAC 130 kbps descarga con `Range` a
  230–330 KB/s. `WEB_REMIX`, `IOS_MUSIC`, `ANDROID_MUSIC`, `MWEB` y `TVHTML5` → `LOGIN_REQUIRED`
  ("Please sign in") o `UNPLAYABLE` ("The page needs to be reloaded"). Repetido con cinco vídeos
  distintos, mismo resultado.
- Por eso `InnerTube.audioStreams` prueba IOS → ANDROID → ANDROID_VR y deja los clientes de música
  para cuando hay cookies. `StreamResolver` descarta Opus/WebM y se queda con AAC en MP4.

## Fallos que solo aparecen en el teléfono (2026-12-09)

La primera compilación verde reproducía sin sonido en un iPhone real, con el botón parpadeando. Tres
cosas distintas se sumaban:

1. **Categoría de audio.** Se pedía `.playback` con `policy: .longFormAudio` y `try?`, y esa política
   el sistema la rechaza en rutas que no la soportan; el error se descartaba y la app se quedaba en la
   categoría por defecto, que **respeta el interruptor de silencio**. Ahora es `.playback` a secas y se
   reactiva justo antes de `play()`.
2. **`User-Agent` del stream.** Google firma la URL para el cliente que la pidió. `AVPlayerItem(url:)`
   descarga como `AppleCoreMedia`; ahora el asset se crea con `AVURLAssetHTTPUserAgentKey` oficial
   (iOS 16+) y el `Referer`/`Origin` por `AVURLAssetHTTPHeaderFieldsKey`.
3. **Firma atada a la IP.** La URL lleva `ip=`; si el `player` se pidió por IPv6 y el audio se descarga
   por IPv4 (o hay CGNAT), Google contesta 403. `StreamResolver` hace un `GET` con `Range: bytes=0-0`
   antes de entregar la URL y, si no es 2xx, rota al siguiente cliente (`InnerTube.rotatePlayerClient`).

Un cuarto fallo, mudo por diseño: si el ítem nunca arranca no llega `AVPlayerItemDidPlayToEndTime`.
`PlayerEngine` vigila a los 5/11/17 s y escribe la razón (incluido el interruptor de silencio) en vez
de dejar el reproductor parado sin explicación.

Ajustes → **Diagnostics → Test streaming** recorre los cinco pasos (player, resolución, `GET`,
`AVPlayerItem.status`, avance real del reloj) y deja el resultado en pantalla para copiarlo: es la única
forma de depurar en un dispositivo al que no se puede enchufar un depurador.

## Pendiente

- Login con el flujo de dispositivo de Google (cookies automáticas).
- Letras (browse del `lyrics` id que llega en `next`).
- Descarga offline y AirPlay explícito.
- Tests de parser con respuestas grabadas en `Tests/Fixtures`.

## Cómo probar un cambio de parser

Copia una respuesta real (Ajustes → Streams no la imprime; usa `print` en `InnerTube.post` mientras
desarrollas) y añádela como fixture. `Parser.page(from:endpoint:)` es una función pura: se puede
probar sin red.
