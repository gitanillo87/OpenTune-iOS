# OpenTune iOS

Port a iOS, escrito desde cero en **Swift + SwiftUI**, de OpenTune (el cliente de YouTube Music para
Android, cuyo repositorio original ya no está en GitHub: ver *Créditos*). Misma idea, mismas
pantallas, otra plataforma.

> Estado: **0.1.0 — navegación completa y reproducción real de YouTube Music.** La app explora,
> busca y reproduce el catálogo con URLs directas, sin cuenta y sin servidor propio; las cookies y
> el resolvedor son opcionales. Abajo está el detalle y los límites.

---

## Qué hay dentro

| Android (OpenTune) | iOS (este repo) |
|---|---|
| Kotlin + Jetpack Compose | Swift 5 + SwiftUI |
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
- **Reproductor**: pantalla completa, cola reordenable, aleatorio, repetir, like, **letras** y menú de
  canción.
- **Ajustes**: calidad, catálogo por idioma/región (18 idiomas, o códigos a mano), color de acento,
  cookies, resolvedor de streams.

Además: reproducción en segundo plano, controles en la pantalla de bloqueo y en los auriculares
(`Info.plist` → `UIBackgroundModes: audio`), mini reproductor sobre las pestañas, y **universal**:
iPhone e iPad (`TARGETED_DEVICE_FAMILY` 1,2; el iPad rota en las cuatro orientaciones).

## Requisitos

- macOS con **Xcode 15 o superior** (iOS 16+) o, si no tienes Mac, la CI de GitHub Actions de este
  repo. No se compila en Windows ni en Linux.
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

Sin abrir Xcode también puedes sacar un `.ipa` sin firmar (el mismo que produce la CI) con
`scripts/build-unsigned-ipa.sh`.

El proyecto no tiene dependencias externas (ni SPM ni CocoaPods): se abre y compila tal cual.

Sin XcodeGen también vale: crea un proyecto iOS de tipo *App* con SwiftUI, arrastra la carpeta
`OpenTune/` y usa `OpenTune/Info.plist` como Info.plist.

## Compilar sin Mac: GitHub Actions

`.github/workflows/ios.yml` compila el proyecto en un runner `macos-15` con Xcode de verdad, así que
sirve para saber si compila sin tener un Mac. En cada push a `main`, en cada pull request y al
lanzarlo a mano desde la pestaña **Actions**:

1. instala XcodeGen y genera `OpenTune.xcodeproj`;
2. compila para el simulador (aquí se ven los errores de Swift);
3. archiva para dispositivo **sin firmar** y empaqueta `OpenTune-unsigned.ipa`;
4. lo sube como artifact `OpenTune-unsigned-ipa` (30 días).

Para usarlo, sube el repo a GitHub:

```bash
git remote add origin https://github.com/<tu-usuario>/OpenTune-iOS.git
git push -u origin main
```

Luego, en GitHub → **Actions** → *iOS* → abre la ejecución → descarga el artifact. Si etiquetas una
versión (`git tag v0.1.0 && git push --tags`), el `.ipa` se adjunta también como asset del Release.

El `.ipa` sale **sin firmar**: iOS no instala apps sin firma. Se firma al instalarlo con
[Sideloadly](https://sideloadly.io), [AltStore](https://altstore.io), SideStore o TrollStore usando tu
Apple ID (gratis, caduca a los 7 días; con cuenta de desarrollador, un año). Si prefieres que CI firme
el binario, hay que guardar el certificado `.p12` y el perfil de aprovisionamiento como *secrets* e
importarlos al keychain en el workflow; no viene configurado porque necesita tus credenciales.

Los repos públicos gastan minutos gratis; en uno privado, macOS multiplica por 10 el consumo.

## Reproducción: cómo funciona

El audio sale del endpoint `player` de YouTube. El cliente importa mucho: `WEB_REMIX`, `IOS_MUSIC`
y `ANDROID_MUSIC` contestan `LOGIN_REQUIRED` ("Please sign in") de forma anónima, pero los clientes
móviles **IOS** (`X-YouTube-Client-Name: 5`), **ANDROID** (`3`) y **ANDROID_VR** (`28`) devuelven
las URLs directas del audio, sin `signatureCipher` y sin el parámetro `n` de limitación.
Medido en diciembre de 2026: 27–30 formatos por petición, con AAC `itag 140` (~130 kbps), que es
el formato que AVFoundation decodifica.

`StreamResolver` prueba esos clientes en orden (y los de música solo si hay cookies) y se queda con
la mejor pista **AAC en MP4**: AVFoundation no decodifica Opus en WebM, así que las pistas `251`,
`250` y `249` se descartan a propósito. Fuentes, en orden:

1. **Archivos locales** — Librería → **+ → Import audio file** copia el m4a/mp3 que elijas al
   contenedor de la app y lo reproduce con `file://`, sin red.
2. **Resolvedor propio** — en Ajustes → Streams, una plantilla como `https://mi-servidor/audio/{id}`.
   `{id}` se sustituye por el id del vídeo. Útil si quieres pasar el audio por tu servidor.
3. **YouTube Music** — lo de arriba, sin cuenta. Si pegas cookies en Ajustes → Streams se añaden
   los clientes de música con tu sesión, por si una canción se resiste.

Las URLs de YouTube van firmadas: la firma incluye la IP que las pidió y caducan. Por eso
`StreamResolver` **comprueba la URL antes de dársela al reproductor** (un `GET` de un byte con
`Range`) y, si esa red la rechaza, pide el stream al siguiente cliente en vez de fallar con un error
que culpe al archivo.

Y el reproductor **no habla con Google directamente**. `AVPlayer` con una URL de `googlevideo` abre
el archivo, lee la duración y en muchas redes se queda ahí: el reloj no avanza y no registra nada.
Por eso `StreamResourceLoader` le da un esquema propio (`opentune-stream://`) y atiende él cada
rango que el reproductor pide, descargándolo con `URLSession` y entregándolo según llega: sigue
siendo streaming (no se baja la canción antes de sonar), pero el transporte lo hace el cliente que
Google sí acepta, con su `User-Agent` y su `Referer`.

Si una canción falla igualmente, `PlayerEngine` limpia la caché, cambia de cliente y lo intenta una
vez más antes de mostrar el error. No hay descargas ni caché de audio: solo la URL durante veinte
minutos.

Un aviso que ahorra diagnósticos: si el audio no arranca, el reproductor lo dice a los ~12 s y
menciona el interruptor de silencio. Y en **Ajustes → Diagnostics** hay un **Test streaming** que
enseña, línea a línea, qué contestó el `player`, qué devolvió la URL, si `AVFoundation` abrió el
archivo y si el reloj avanza —con el estado del buffer y, si no arranca, la misma canción desde
disco como control—; es lo que hay que copiar cuando algo no suena.

Límites honestos: los ids que no son música (o vídeos con restricción de edad/región) pueden
contestar `UNPLAYABLE` o `LOGIN_REQUIRED`; ahí la app dice qué cliente falló y por qué, y queda el
resolvedor o las cookies.

### «Sign in to confirm you're not a bot»

Si los tres clientes móviles contestan eso, YouTube está pidiendo iniciar sesión **desde tu dirección
IP**, no por la canción. Suele aparecer en redes compartidas (CGNAT), tras muchas peticiones
seguidas, o con VPN. Cambiar de red no siempre lo arregla, porque el control sigue a la conexión.

Desde la 0.1.6 la app no se queda ahí: si YouTube se niega, pide la misma canción a una instancia
pública de **Invidious**. La instancia habla con YouTube desde su propia dirección y devuelve una URL
de audio firmada; el teléfono sigue haciendo streaming de los bytes. Es un ajuste (Ajustes →
Streams → **Relay**) y viene activado. La instancia ve qué vídeo se reproduce, así que se puede
desactivar o sustituir por una propia. Medido en diciembre de 2026: los clientes de TV
(`TVHTML5`, `TVHTML5_SIMPLY_EMBEDDED_PLAYER`) ya están retirados por YouTube y no sirven como salida.

Salidas, en orden:

1. **Relay** (activado por defecto): la extracción la hace una instancia, no tu IP.
2. **Tus cookies**: Ajustes → Streams acepta tanto el valor de la cabecera `Cookie` como un
   `cookies.txt` exportado del navegador. Del `cookies.txt` se conservan los pares `name=value` de
   `youtube.com`/`google.com`, **incluidas las líneas `#HttpOnly_`**, que son justo donde vienen
   `SAPISID` y `__Secure-3PSID`. Con esas cookies la app calcula además la cabecera
   `Authorization: SAPISIDHASH …` para el cliente web (sin ella YouTube ignora la sesión), y añade
   `WEB_REMIX` como último cliente, que es el que usa el cliente oficial de Android cuando hay sesión.
3. **Otra red**: datos móviles en lugar del Wi-Fi (o al contrario).
4. **Esperar**: el bloqueo se levanta solo en unas horas. La app deja de reintentar dos minutos, porque
   insistir lo alarga.

## Cómo está montado

```
OpenTune/
  App/        OpenTuneApp, AppState
  Core/       JSONValue, InnerTube (cliente), RelayResolver (Invidious), Parser (renderers → modelos)
  Models/     Song, MediaRef, Shelf, Page, SearchFilter
  Player/     PlayerEngine (AVPlayer, cola, now playing), StreamResolver
  Store/      SettingsStore, LibraryStore
  Views/      RootView, Home/Explore, Search, Library, Player, Queue, Settings, Components
scripts/      build-unsigned-ipa.sh (mismo .ipa que produce la CI)
.github/      workflows/ios.yml (build en macOS, artifact y Release)
```

- `JSONValue` evita atar la app a cientos de `Codable` que YouTube cambia cada mes.
- `Parser` busca renderers por nombre (`musicCarouselShelfRenderer`, `musicShelfRenderer`,
  `musicResponsiveListItemRenderer`, `musicTwoRowItemRenderer`) y los convierte en `MediaRef`, así
  que la misma pantalla sirve para home, búsqueda, artista, álbum y playlist.
- Las miniaturas se reescriben a `=w544-h544` para que se vean nítidas.
- El audio elige siempre AAC en MP4 antes que Opus/WebM, que AVPlayer no reproduce bien.
- Si YouTube se niega por IP (`Sign in to confirm you're not a bot`, también al cambiar de red), el
  resolver pide la canción a una instancia de Invidious y hace streaming de la URL que devuelve.

## Limitaciones conocidas

- Sin login OAuth: solo cookies pegadas a mano (el flujo de dispositivo de Google se puede añadir
  después).
- Las letras dependen de que YouTube Music las tenga para esa pista; si no, la pantalla lo dice.
- Sin descargas, sin Chromecast/AirPlay explícito (el botón de AirPlay del sistema sí aparece si lo
  activas en `PlayerView`).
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
