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
   descarga como `AppleCoreMedia`; el asset se creó con `AVURLAssetHTTPUserAgentKey` oficial (iOS 16+)
   y el `Referer`/`Origin` por `AVURLAssetHTTPHeaderFieldsKey` (paso sustituido luego, ver abajo).
3. **Firma atada a la IP.** La URL lleva `ip=`; si el `player` se pidió por IPv6 y el audio se descarga
   por IPv4 (o hay CGNAT), Google contesta 403. `StreamResolver` hace un `GET` con `Range: bytes=0-0`
   antes de entregar la URL y, si no es 2xx, rota al siguiente cliente (`InnerTube.rotatePlayerClient`).

Un cuarto fallo, mudo por diseño: si el ítem nunca arranca no llega `AVPlayerItemDidPlayToEndTime`.
`PlayerEngine` vigila y escribe la razón (incluido el interruptor de silencio) en vez de dejar el
reproductor parado sin explicación.

### El que quedaba: `readyToPlay` y el reloj a cero

Con lo anterior, el diagnóstico del teléfono decía: `player` OK, URL OK (206), ítem `ready` con la
duración correcta y **el reloj sin moverse**. Es decir, AVFoundation leía la cabecera del MP4 y no
consumía el resto. Eso no es YouTube: es el cliente HTTP de AVPlayer contra `googlevideo`, que no se
puede configurar ni instrumentar.

La salida es darle al reproductor un esquema que no pueda descargar él (`opentune-stream://`) y
atender cada rango en `StreamResourceLoader` con `URLSession`, que es el cliente que sí recibe `206`.
El reproductor pide rangos mientras suena y cada uno se reenvía al vuelo: sigue siendo streaming, sin
copia previa, y con el `User-Agent`/`Referer` del cliente que firmó la URL. Además desaparece
`AVURLAssetHTTPHeaderFieldsKey`, que no es API pública. `automaticallyWaitsToMinimizeStalling` pasa a
`false`: con una URL firmada, AVPlayer puede decidir que nunca hay búfer suficiente y no arrancar
jamás. (La lectura inicial era con `URLSession.bytes(for:)` y 16 KB; la sección de 0.1.8 cuenta por qué
se cambió a ventanas con `data(for:)`.)

El diagnóstico ahora imprime `timeControlStatus`, `reasonForWaitingToPlay`, segundos en búfer,
`isPlaybackLikelyToKeepUp` e `isPlaybackBufferEmpty`, y si no arranca **reproduce la misma canción
desde disco** como control: así se distingue "el transporte falla" de "el audio no vale".

Ajustes → **Diagnostics → Test streaming** recorre los pasos (player, resolución, `GET`, asset del
loader, `AVPlayerItem.status`, avance real del reloj y control desde disco) y deja el resultado en
pantalla para copiarlo: es la única forma de depurar en un dispositivo al que no se puede enchufar un
depurador.

## El bloqueo real: «Sign in to confirm you're not a bot» (2026-12-09)

Con el cargador ya funcionando, el error que quedaba en el teléfono era otro, y no venía del
reproductor: `ANDROID`, `ANDROID_VR` e `IOS` contestaban `Sign in to confirm you're not a bot` a la
petición `player`. Es un control sobre la IP (redes compartidas, muchas peticiones seguidas), así que
la app:

- Lo detecta y **no lo confunde con un fallo de reproducción**: el mensaje del reproductor explica qué
  es y qué hacer (otra red, cookies, esperar).
- **Deja de pedir durante dos minutos** (`StreamResolver.refusalUntil`), porque reintentar alarga el
  bloqueo. Antes, un reintento por canción multiplicaba las peticiones por nueve.
- Envía las cookies a **todos** los clientes, no solo a los de música, y acepta un `cookies.txt` de
  navegador además de la cabecera `Cookie` (`AppSettings.cookieHeader`). Las líneas `#HttpOnly_` se
  conservan: ahí están `SAPISID` y `__Secure-3PSID`, sin las que no hay sesión.
- Con `SAPISID` calcula `Authorization: SAPISIDHASH <ts>_<sha1>` (`InnerTube.sapisidAuthorization`,
  `Insecure.SHA1` de CryptoKit). Una cabecera `Cookie` sola no autentica `youtubei`: sin el hash
  YouTube sigue tratando la petición como anónima.
- Añade `WEB_REMIX` al final de la lista de clientes, solo cuando hay cookies: es el que usa el cliente
  oficial con sesión. Va al final porque el reproductor web suele devolver URLs cifradas
  (`signatureCipher`), que aquí no se pueden descifrar.
- El diagnóstico imprime si el `cookies.txt` pegado contiene `SAPISID` y si el hash se pudo construir,
  para no confundir «cookies mal exportadas» con «YouTube las rechaza».

## El bloqueo sigue al cambiar de red (0.1.6)

Que el aviso sobreviva a un cambio de Wi-Fi a datos móviles descarta la IP como única causa y deja el
perfil del cliente. Medido el 2026-12-09 desde esta red con `youtubei/v1/player`:

| Cliente | Respuesta |
|---|---|
| `IOS`, `ANDROID`, `ANDROID_VR` | `OK`, AAC `itag 139/140` con `url` directa |
| `TVHTML5` | `UNPLAYABLE` — «The page needs to be reloaded» |
| `TVHTML5_SIMPLY_EMBEDDED_PLAYER` | `ERROR` — «YouTube is no longer supported in this application or device» |
| `WEB_EMBEDDED_PLAYER` | `ERROR` — «This video is unavailable» |
| `WEB_REMIX` | `UNPLAYABLE` — «The page needs to be reloaded» (necesita `signatureTimestamp`) |

Los clientes de TV ya no son una salida, así que la app usa otra ruta cuando los móviles se niegan:
`RelayResolver` pregunta a una instancia de **Invidious** (`/api/v1/videos/{id}`), que extrae la URL
desde su dirección. Comprobado con `yt.chocolatemoo53.com`: `itag 139`, `audio/mp4`, `GET` con `Range`
→ `206`, y el `googlevideo` devuelto responde desde otra IP, así que el teléfono puede pedir los bytes
directamente. Si una URL estuviera atada a la IP de la instancia, se usa su
`/latest_version?id=…&itag=…&local=true`, que sí proxya.

Detalles de la implementación:

- Cuatro instancias se preguntan a la vez y gana la primera que responde con audio reproducible; cada
  una tiene 12 s. Antes de aceptar una URL se pide un byte con `Range`, igual que hace el reproductor.
- El relay es un **ajuste** (`relayEnabled`, activado por defecto) y acepta instancias propias
  (`relayInstances`). La instancia conoce el id del vídeo: queda dicho en la pantalla y en el README.
- Solo se usa cuando YouTube se niega; con YouTube respondiendo, la ruta es la directa de siempre.
- Sigue siendo streaming: no se descarga la canción, se piden rangos como antes.
- `AppSettings` ahora se decodifica campo a campo (`decodeIfPresent`): con el `Codable` sintetizado,
  añadir un ajuste hacía fallar la decodificación y se perdían las cookies pegadas al actualizar.

## 0.1.8: el rango que no se servía y el botón que parpadeaba

El diagnóstico de un iPad con una pista que no arrancaba («Dentro del cocotero», Mario Kart Wii) dio
tres líneas que, juntas, explican el fallo:

```
route: youtube
GET: HTTP 206 · 2048 B · audio/mp4 · bytes 0-2047/2284183
loader item: still status 0 after 6 s
loader: 3 range request(s), 0 KB served · last problem: … (NSURLErrorDomain error -1011.)
```

El `GET` del diagnóstico usa `URLSession.data(for:)` con `Range: bytes=0-2047` y recibe `206`. El
cargador usaba `URLSession.bytes(for:)` y consumía **byte a byte**; con esa lectura las tres peticiones
del reproductor terminaban en `NSURLErrorBadServerResponse` (-1011) sin entregar un solo byte, así que
el `AVPlayerItem` se quedaba en `status 0` y el reloj en cero.

Medido con Python contra un `googlevideo` real, **todas** las variantes de `Range` (`bytes=0-`,
`bytes=0-2047`, `bytes=0-1048575`, `bytes=1000000-`) responden `206`: el rango no era el problema, el
modo de lectura sí. `StreamResourceLoader` ahora pide **ventanas acotadas** con `data(for:)` —64 KB la
primera, 256 KB las siguientes— y responde cada una en cuanto llega. Sigue siendo streaming (el
reproductor pide mientras suena, no hay copia previa) y la memoria queda en una ventana. Si el host
ignora `Range` y contesta `200` con el archivo entero, se recorta al desplazamiento ya servido.

El parpadeo del botón era otra cosa: `isBuffering` e `isPlaying` se ponían a mano alrededor de cada
paso, y el respaldo cargador → directo los borraba y volvía a poner en el mismo instante. Ahora
`PlayerEngine` observa `AVPlayer.timeControlStatus`: el icono enseña la intención (`isPlaying`) y el
spinner es `isBuffering` (aún no hay audio) o `isStalled` (el reproductor espera a mitad de pista).
`isBuffering` solo se apaga cuando el reloj avanza de verdad.

También en 0.1.8:

- **Catalogue**: un selector con 18 idiomas (`hl`/`gl`) para títulos y listas de YouTube Music; los
  códigos a mano siguen disponibles para cualquier otro par.
- **Letras**: el botón «Lyrics» del reproductor abre `next`, toma el `browseId` de `lyrics` y muestra
  el texto que devuelve `browse` (el candidato más largo entre los `description`, porque la forma del
  renderer cambia). Si el tema no tiene letras, lo dice.

## 0.1.12: el seek y la barra

El salto de canción fallaba en dos capas a la vez:

1. **La barra.** El `Slider` de SwiftUI se reconstruía con cada actualización del reloj (cada 0,5 s)
   y eso cortaba el arrastre: el pulgar volvía a donde estaba y al soltar no se aplicaba nada. Ahora
   la barra es un `SeekSlider` (un `UISlider` propio, dentro de un `UIViewRepresentable` en
   `PlayerView.swift`): mientras el dedo está abajo el control es dueño de su valor (`isTracking`),
   `beginTracking` coloca el valor bajo el dedo (así un toque en la pista salta a ese punto, cosa que
   el `Slider` de SwiftUI y el `UISlider` de serie no hacen) y el salto se aplica **una sola vez**, al
   terminar el seguimiento en `endTracking`, no en cada píxel.
2. **El reloj.** `AVPlayer.seek` con un `AVAssetResourceLoader` de por medio puede aceptar la petición
   y no mover el reloj: el `addPeriodicTimeObserver` seguía informando la posición vieja, la barra
   volvía atrás y el vigilante acababa recargando la pista desde el principio. Ahora
   `PlayerEngine.seek` guarda `pendingSeekTarget`, lo muestra en la UI mientras el reloj no llega, y
   un vigilante propio (`startSeekWatchdog`) comprueba que el reloj aterrice de verdad en el destino.
   Si `seek` termina con `finished == false`, o si en 4 s el reloj no se acerca, `reload(at:)`
   reconstruye el ítem y lo abre en el destino: es la vía que siempre funciona, y se intenta una
   sola vez por salto (nada de bucles). El destino pendiente caduca (8 s en un salto, 12 s tras una
   recarga) para que la barra nunca se quede clavada en un punto donde el audio no está.

También se corrigió el `StreamResourceLoader` para **no responder más bytes de los que pide**
`AVAssetResourceLoadingDataRequest`: una respuesta más larga de lo pedido hace que AVFoundation dé la
petición por fallida, y eso dejaba el reproductor sin nada que sonar después de un salto.

## 0.1.12: idioma

La app quedó traducida al castellano en toda la interfaz visible (pestañas, reproductor, cola, letras,
biblioteca, búsqueda, ajustes, cookies, diagnóstico y menús). Además se repararon cadenas que habían
quedado con `?` o `\ufffd` en lugar de tildes por escribir los archivos desde una consola Windows.

## Pendiente

- Login con el flujo de dispositivo de Google (cookies automáticas).
- Descarga offline y AirPlay explícito.
- Tests de parser con respuestas grabadas en `Tests/Fixtures`.

## Cómo probar un cambio de parser

Copia una respuesta real (Ajustes → Streams no la imprime; usa `print` en `InnerTube.post` mientras
desarrollas) y añádela como fixture. `Parser.page(from:endpoint:)` es una función pura: se puede
probar sin red.
