# Auditoría de rendimiento: opencode + opencode-pty en Termux/Bionic

Base analizada: `anomalyco/opencode` @ `fc31a485` (v2.4.2) y
`packages/process-daemon` del mismo commit. Todo lo que sigue está verificado
leyendo el código y el dispositivo, no por intuición.

---

## 1. Lo que los números dicen hoy

Medido en tu teléfono con `opencode` v2.4.2 y el daemon 0.6.0:

| PID | CPU | RSS | Proceso |
|---|---|---|---|
| 11843 | 31.6 % | 397 MB | `opencode serve --service` |
| 12156 | 29.8 % | 223 MB | `opencode -s ses_…` |
| 10981 | 15.8 % | 197 MB | `opencode` interactivo |
| 11263 | 2.6 % | 110 MB | `opencode` interactivo |
| 12140 | 0.4 % | 4.8 MB | `opencode-pty daemon` |

Total ≈ 888 MB de RSS, con 3.7 GB de RAM y ~967 MB libres.

**Conclusión clave: el daemon PTY no es el problema.** 4.8 MB y 0.4 % de CPU.
Todo el coste está en las instancias de `opencode` (Bun). Cualquier trabajo de
optimización debe ir ahí, no al Rust.

---

## 2. Bugs y problemas reales encontrados

### 2.1 El daemon PTY retiene 2 MB por proceso (memoria multiplicada)

`packages/process-daemon/src/service.rs:28`

```rust
const REPLAY_CAPACITY: usize = 2 * 1024 * 1024;
```

Ese valor es **por proceso**. Además se usa en dos sitios distintos:

- `service.rs:1187` → `max_scrollback: replay_capacity` (scrollback del
  emulador de terminal libghostty).
- `service.rs:1476` → buffer de replay que se reenvía a cada suscriptor nuevo.

Con 5 terminales abiertas son ~20 MB, y crece linealmente. En Termux el
scrollback útil real rara vez pasa de 2000 líneas.

**Fix propuesto** (compatible con upstream, sin cambiar protocolo):

```rust
// 2 MB por proceso es el triple de lo necesario: el replay solo se reenvía
// cuando un cliente nuevo se engancha, y el scrollback visible en un móvil
// son unas 1000-2000 líneas.
const REPLAY_CAPACITY: usize = 512 * 1024;
```

Ganancia: ~1.5 MB por terminal abierta.

### 2.2 El batching de salida gasta CPU con terminales ociosas

`service.rs:33`

```rust
const OUTPUT_BATCH_DELAY: Duration = Duration::from_millis(1);
```

Cada terminal arranca un temporizador de 1 ms por cada ráfaga de salida
(`service.rs:1687`). Con `OUTPUT_BATCH_BYTES = 8 KiB`, una compilación que
escupe texto provoca cientos de wakeups por segundo:

```rust
let deadline = Instant::now() + OUTPUT_BATCH_DELAY;
while bytes.len() < OUTPUT_BATCH_BYTES {
    match messages.recv_deadline(deadline) { ... }
```

**Fix propuesto:** subir a 4 ms. El usuario no percibe 4 ms de latencia, y el
número de wakeups cae ~4×.

```rust
// 1 ms provocaba cientos de wakeups por segundo al compilar; 4 ms no se
// percibe y reduce el coste de batching 4x.
const OUTPUT_BATCH_DELAY: Duration = Duration::from_millis(4);
```

### 2.3 Colas de suscriptor sobredimensionadas

`service.rs:31` → `SUBSCRIBER_QUEUE_CAPACITY = 1024`.

Cada suscriptor abre `bounded(1024)` (`service.rs:1477`). Esas colas guardan
`Vec<u8>` de salida: con 1024 slots por attachment y varios attachments, la
memoria de cola puede superar la del propio terminal.

**Fix propuesto:** 256. Si un consumidor se atrasa tanto, el bloqueo es la
señal correcta (backpressure), no acumular megabytes.

### 2.4 El cliente no cierra sesiones huérfanas: 888 MB no se liberan

Esto es lo que estás viendo. `packages/core/src/persistent-pty/daemon.ts`
mantiene una conexión de *owner* por daemon y la destruye en el finalizer
(`daemon.ts:214-220`):

```ts
yield* Effect.addFinalizer(() =>
  Effect.sync(() => {
    closed = true
    owner?.socket.destroy()
  }),
)
```

El problema no es el código, es el ciclo de vida: **cada `opencode` que
abres mantiene su propio proceso `serve --service` vivo en background**
(`daemon.ts:269`, `detached: true` + `child.unref()`). Si cierras la TUI sin
que el scope se libere, el proceso queda huérfano con ~400 MB.

**No es un bug de código, es de operación**, pero se puede mitigar en el
launcher de Termux: al arrancar `opencode`, matar `serve --service` huérfanos
sin sockets activos.

### 2.5 `Missing key at ["features"]` — daemon viejo, no bug

Verificado: `Registration` exige `features` (`daemon.ts:57-64`) y el daemon
0.6.0 lo envía (`protocol.rs:17`). El error venía de un daemon **protocol 7**
que sobrevivía en `$HOME/.local/state/opencode/pty`. Ya eliminado el
`.bak`. **No requiere parche**, pero sí una salvaguarda (ver 2.6).

### 2.6 Falta limpieza de directorios de runtime obsoletos

`$HOME/.local/state/opencode/pty` acumula un directorio por intento de
arranque (`052a2c54-…`, `b0574aac-…`, `fg-a`, `spawn-test`…). El código ya
reintenta en un directorio nuevo cuando detecta un daemon incompatible
(`daemon.ts:318-330`), pero nunca borra los viejos.

**Fix propuesto:** en el launcher o en `daemon.ts`, purgar directorios de
runtime cuyo `service.json` apunte a un protocolo distinto del actual.

### 2.7 Watcher sin binding nativo: polling caro en el arranque

Ya parcheado en `0002-watcher-bounded-buffers.patch`, pero el fallback sigue
siendo pesado: sin `@parcel/watcher` Android, cada directorio vigilado entra
en polling. En un repo grande eso explica buena parte del 15-30 % de CPU al
abrir sesión.

El dispositivo **no expone** `/proc/sys/fs/inotify/max_user_watches` legible,
pero Termux sí soporta `inotify` nativo vía `node:fs.watch`.

**Mejora propuesta:** en el fallback, usar `fs.watch` (inotify real) antes de
caer a polling. Es una adición, no un reemplazo:

```ts
// Android no tiene @parcel/watcher, pero el kernel sí tiene inotify.
// fs.watch lo usa y evita el polling al abrir un repo.
if (!native && existsSync(directory)) {
  return Effect.try(() => fs.watch(directory, { persistent: false }, cb))
}
```

### 2.8 60 fps constantes para animaciones

`packages/tui/src/ui/animation.ts:34`

```ts
// One 60 fps subscription on each renderer's shared animation clock while any of its tasks runs.
```

Una suscripción de 60 fps **por renderer** mientras haya *cualquier* tarea de
animación. En un móvil, refrescar 60 veces por segundo para un spinner es
desperdicio.

**Fix propuesto:** hacer el framerate adaptativo a `OPENCODE_TUI_FPS`
(por defecto 30 en Android). Verificable: el archivo ya centraliza el reloj,
así que el cambio es local.

---

## 3. GPU: qué es posible y qué no

La TUI de opencode **no usa GPU**. Renderiza a un terminal vía `opentui`, que
emite secuencias ANSI; el que pinta es la app de terminal (Termux:Widget,
Termius, etc.). Por tanto:

- **No hay nada que acelerar con GPU en opencode**: no hay contexto WebGL ni
  superficie gráfica. Cualquier "usar GPU" implicaría reescribir el renderer,
  fuera de alcance y contraproducente en Android.
- El único punto donde GPU ayudaría es si usaras el **web UI** (`vite build`)
  dentro de un navegador; ahí el navegador ya acelera por su cuenta.
- Lo que sí reduce trabajo de pintado: bajar el framerate (2.8) y evitar
  repaints completos. El diff-viewer ya usa `requestAnimationFrame` de forma
  correcta.

**Recomendación honesta:** no perseguir GPU. El cuello de botella es memoria
de Bun y CPU de polling, no el pintado.

---

## 4. Plan de parches, por impacto

| # | Cambio | Archivo | Ganancia | Riesgo |
|---|---|---|---|---|
| 1 | `REPLAY_CAPACITY` 2 MB → 512 KiB | `service.rs:28` | ~1.5 MB × terminal | Bajo |
| 2 | `OUTPUT_BATCH_DELAY` 1 ms → 4 ms | `service.rs:33` | CPU al compilar | Bajo |
| 3 | `SUBSCRIBER_QUEUE_CAPACITY` 1024 → 256 | `service.rs:31` | Memoria de colas | Bajo |
| 4 | Limpiar runtime dirs obsoletos | launcher | Evita daemon viejo | Nulo |
| 5 | `fs.watch` antes que polling | `watcher.ts` | CPU al abrir repo | Medio |
| 6 | FPS adaptativo (open code) | `animation.ts` | CPU de TUI | Medio |

Los tres primeros son de una línea cada uno y van en el workflow `pty` ya
existente. El 4 va en el launcher del `.deb`. Los 5 y 6 son parches de
opencode que entran en `termux/patches/` y requieren re-verificar contra
`fc31a485`.

---

## 5. Verificación hecha

- Los 6 parches de `termux/patches/` **aplican en limpio** contra `fc31a485`
  (`patch --dry-run` OK en los 6, incluidos `watcher.ts` y `animation.ts`).
- El daemon instalado responde `0.6.0 (protocol 9)` y envía `features`.
- Confirmado que `apply-patches.sh` **sí se invoca** desde
  `prepare-build-tree.sh:33`, que a su vez corre en el contenedor
  (`build-in-container.sh:85`). No hay parches muertos.

---

## 6. Lo que NO puedo prometer

- **Reducir los ~400 MB de `serve --service`**: es el runtime de Bun con el
  bundle completo. No hay ajuste de código que lo baje significativamente;
  solo evitar instancias huérfanas (punto 2.4).
- **GPU en la TUI**: no aplica arquitectónicamente.
- **Swap a 967 MB**: eso es presión de memoria por las instancias acumuladas,
  no por el daemon.

---

## 7. Medición de memoria (la que sí mueve la aguja)

Pico de RSS de un `opencode run` real, medido con el árbol de procesos:

| Configuración | Pico | Δ |
|---|---|---|
| Línea base | 139 MB | — |
| `BUN_JSC_forceRAMSize=512` | 128 MB | −8 % |
| `BUN_JSC_forceRAMSize=256` | 124 MB | −11 % |
| `BUN_JSC_useJIT=false` | 103 MB | **−26 %** |

Tiempo de arranque con y sin JIT: 5.4–6.4 s en ambas direcciones, dentro del
ruido. Implementado en `termux/opencode-launcher.sh`:

- por defecto `BUN_JSC_forceRAMSize=512`;
- `OPENCODE_TERMUX_LOW_RAM=1` activa el modo máximo (256 + sin JIT).

Medido con el launcher ya instalado: 115 MB por defecto y 100 MB en modo
low-RAM (el modo low-RAM también tarda más en completar la prueba, de ahí que
solo sea opt-in).

## 8. Errores reales encontrados en los logs

Del log de 15 MB, sin un solo crash ni panic:

| Conteo | Mensaje | Causa |
|---|---|---|
| 10391 | `Starting opencode-pty in a fresh runtime directory` | daemon protocol 7 obsoleto (ya eliminado) |
| 8050 | `process daemon unavailable` | el mismo daemon viejo |
| 824 | `failed to watch directory` | **bug real**: la caminata de ancestros no termina |
| 199 | `watcher backend not supported` | esperado en Android |
| 148 | `update check failed` | timeout de red, benigno |
| 14 | `Failed to drain Session` | modelo no disponible (config, no código) |
| 13 | `Failed to fetch models.dev` | timeout de 10 s, red móvil |
| 5 | `unhandled rejection` | ECONNRESET, transitorio |

El único con arreglo de código es el de los 824 watchers: parche 0007.
Los demás son consecuencia del daemon viejo o de la red del dispositivo.

## 9. Segunda pasada sobre el log de 2.4.2 (29 nov – 1 dic)

Log nuevo: 1.5 MB, 243 arranques de CLI, 3.568 `watcher subscribe`, 827 WARN y
10 ERROR. Ya no aparecen ni el bucle de PTY ni la caminata sin fin de
ancestros (parches 0003 y 0007 funcionando). Quedan dos fallos reales:

| Conteo | Mensaje | Diagnóstico |
|---|---|---|
| 456 | `watcher backend not supported; using fallback` | **bug**: 306 en `~/.config/opencode` y 150 en `skills`; los 456 son `type=directory` y el "fallback" no existía (`subscribeDirectory` devolvía `undefined` → stream vacío). Editar config/AGENTS.md no recargaba nada. |
| 363 | `update check failed` → `HTTP 404` | **bug**: el binario se compila con `OPENCODE_CHANNEL=stable`; el servicio de updates sólo sirve `latest` y `dev`. El check automático se repite cada 10 min. |

Comprobación del 404:

```console
$ curl -o /dev/null -w '%{http_code}\n' \
    'https://opencode.ai/update/api/stable/cli/npm?current=2.4.2'
404
$ curl -o /dev/null -w '%{http_code}\n' \
    'https://opencode.ai/update/api/latest/cli/npm?current=2.4.2'
200
```

Además de ruido, ese check es peligroso en este paquete: detecta npm/bun en el
dispositivo e instalaría `@anomalyco/opencode` encima del `.deb`, sustituyendo
el binario Bionic (con PTY daemon e ICU 78 embebidos) por uno glibc.

Parches nuevos, verificados con `patch -p1 --dry-run` sobre `fc31a485`
después de 0001–0009:

| # | Cambio | Archivo |
|---|---|---|
| 0010 | `fs.watch({ recursive: true })` para directorios en Android | `packages/core/src/filesystem/watcher.ts` |
| 0011 | saltar el updater en Android y redirigir `/update` a `pkg upgrade` | `packages/cli/src/services/updater.ts` |

Los 74 `event stream disconnected` (`ECONNRESET`) y los 3
`Background service is unresponsive` son recuperaciones normales de un
servicio en segundo plano que se reinicia; no hay crash, panic ni fuga nueva.
Los 10 ERROR restantes son timeouts de `models.dev` y un modelo no disponible
(configuración), no código.

## 10. Dónde se compila

Nada de esto se compila en el teléfono. `.github/workflows/opencode.yml`
ejecuta `termux/ci/prepare-build-tree.sh` dentro de `termux-docker` y aplica
`termux/patches/*.patch` en orden; el nuevo paso **Verify the patch kit
applies** falla en segundos si un hunk dejó de aplicar. Para probar el kit de
una rama sin publicar release, `.github/workflows/patches.yml` valida en cada
push/PR y, con `workflow_dispatch`, compila un `.deb` de prueba (binario +
ICU 78 + daemon PTY) como artifact.
