# FORK.md — paperless-ngx + parser nativo anydoc

Versión de upstream validada: ver `UPSTREAM_VERSION` (ahora **v3.6.0**).
**Si eres un LLM, ve directo a [Paso a paso](#paso-a-paso-actualizar-a-una-release-nueva).**

## 1. Qué es esto

Este repo **no contiene el código de paperless-ngx**. Contiene solo nuestro delta (`overlay/`) y un
`Makefile`. `make` descarga una release oficial (tag) en `build/` (desechable), le aplica el delta,
lo verifica y construye la imagen Docker.

**Qué añade el fork**

- `AnydocDocumentParser`: extrae texto en proceso (Rust: `firecrawl-anydoc`, `pdf-inspector`) de Word, Excel,
  PowerPoint, OpenDocument, RTF, EPUB y PDFs con texto nativo (sin OCR). Sin Tika ni JVM.
- Opt-in con `PAPERLESS_ANYDOC_ENABLED=true`. Con `PAPERLESS_ANYDOC_GOTENBERG_ENDPOINT` (opcional) genera además
  la vista previa PDF de ofimática; si Gotenberg no responde, se ingiere sin vista previa.
- Límites: no procesa `.eml` (sigue necesitando Tika), no extrae metadatos de ofimática, y los PDFs
  escaneados o mixtos van al OCR de siempre.
- `deploy/`: tu despliegue personal (MariaDB + Valkey + Gotenberg, OCR `spa`, Tika desactivado).

## 2. Mapa del repo

```text
Makefile  scripts/fork.sh      punto de entrada y toda la lógica (make help)
UPSTREAM_VERSION               release de upstream contra la que se validó el overlay
overlay/files/                 ficheros NUEVOS, se copian tal cual sobre upstream
  src/paperless/parsers/anydoc.py                  el parser
  src/paperless/tests/parsers/anydoc/              sus tests (parser, live, integridad del fork)
overlay/patches/               UN parche por fichero de upstream que modificamos (4 en total, ~110 líneas)
overlay/deps.txt               dependencias propias (se aplican con `uv add`; pyproject/uv.lock se GENERAN)
overlay/watch.txt              rutas de upstream de las que dependemos (las lista `make report`)
deploy/                        docker-compose + env (sin secretos) de tu despliegue
scripts/check-repo.sh          `make lint`: secretos, parches, compose, deps, docs
scripts/smoke_in_container.py  lo que `make smoke` ejecuta dentro de la imagen
.github/workflows/upstream-watch.yml   avisa cada lunes de release nueva / parches rotos
build/  .venv-build/           temporales (ignorados por git; `make clean`)
```

Huella mínima sobre upstream a propósito: 4 parches (`registry.py`, `settings/__init__.py`,
`docs/configuration.md`, `paperless.conf.example`). Todo lo demás son ficheros nuevos o generados.

## Paso a paso: actualizar a una release nueva

```bash
make status          # ¿hay release más nueva que UPSTREAM_VERSION?
make upgrade         # apply + report + verify + save   (VERSION=vX.Y.Z para fijar una)
make image smoke     # imagen Docker + prueba dentro del contenedor
make live            # conversión real con Gotenberg (si cambió Gotenberg o las librerías Rust)
make lint
git add -A && git commit -m "Upgrade to upstream vX.Y.Z"
```

Antes de desplegar lee `make report` (qué cambió en upstream en lo que nos afecta) y las notas de la
release que imprime. Las migraciones de base de datos de upstream se ejecutan solas al arrancar: **haz
backup antes** (§8).

`make upgrade` tarda ~20 s con el entorno ya instalado (la primera vez descarga ~1,7 GB de dependencias: unos minutos). Termina en uno de estos estados:

| Salida | Significado | Qué hacer |
| --- | --- | --- |
| `Upgrade to vX finished` | todo aplicó y los tests pasan | seguir con `make image smoke` |
| `PATCHES THAT DID NOT APPLY` (exit 2) | upstream cambió las líneas que parcheamos | [§4](#4-un-parche-no-aplica) |
| `overlay/files/... now EXISTS upstream` | upstream ya trae un fichero con ese nombre | [§4](#4-un-parche-no-aplica) |
| `ruff` o `pytest` fallan | el código o un hook se rompió | [§5](#5-fallan-tests-o-lint) |
| `uv add` / `uv lock --check` fallan | problema de dependencias | [§6](#6-dependencias-y-bumps) |
| `build/ has edits that are not in overlay/` | tienes ediciones sin guardar en `build/` | `make save` (o `FORCE=1` para descartarlas) |

## 4. Un parche no aplica

`make apply` aplica cada parche con `git apply --3way` (usa la versión anterior de upstream como base,
por eso también la descarga). Si falla, **solo ese fichero** queda con marcadores `<<<<<<<` en `build/`.

```bash
make apply                      # ya lo hizo `make upgrade`; muestra qué parches fallaron
$EDITOR build/<fichero>         # resolver los marcadores, o rehacer a mano lo que describe el parche
make verify                     # comprueba
make save                       # regenera overlay/ desde build/ y actualiza UPSTREAM_VERSION
```

Qué hace cada parche (para rehacerlo a mano si hiciera falta; cada uno cabe en ~20 líneas):

| Parche | Intención |
| --- | --- |
| `src__paperless__parsers__registry.py.patch` | en `ParserRegistry.register_defaults()`: `from paperless.parsers.anydoc import AnydocDocumentParser` y `self.register_builtin(AnydocDocumentParser)` (tras `TikaDocumentParser`) |
| `src__paperless__settings____init__.py.patch` | tras los ajustes de Tika: `ANYDOC_ENABLED = get_bool_from_env("PAPERLESS_ANYDOC_ENABLED", "NO")` y `ANYDOC_GOTENBERG_ENDPOINT` (por defecto hereda `PAPERLESS_TIKA_GOTENBERG_ENDPOINT`, si no, vacío) |
| `docs__configuration.md.patch` | sección «Native document parsing» antes de «Email Parsing» |
| `paperless.conf.example.patch` | bloque `PAPERLESS_ANYDOC_*` tras los ajustes de Tika |

Si `get_bool_from_env` cambió de sitio, importa desde donde lo haga el resto de `settings/__init__.py`.

**Fichero nuestro que ahora existe en upstream:** compara ambos. Si upstream ya hace lo mismo, borra el
nuestro (y su test); si no, renombra el nuestro (p. ej. `anydoc_native.py`) y ajusta el parche de `registry.py`.

## 5. Fallan tests o lint

1. `make report`: ¿cambió algo en `overlay/watch.txt` (contrato del parser, `utils.py`, settings…)?
2. Si cambió el contrato de parsers (`parsers/__init__.py`): toma `src/paperless/parsers/text.py` de upstream como
   referencia (es el parser más simple) y adapta **`overlay/files/src/paperless/parsers/anydoc.py`**.
3. Edita en `overlay/files/…`, luego `make apply verify`. (O edita en `build/…` y termina con `make verify save`.)
4. Los tests de integridad (`test_fork_integrity.py`) dicen exactamente qué hook falta: registro del
   parser, ajustes `ANYDOC_*`, variables documentadas, dependencias declaradas.

`make verify` ejecuta (≈15 s tras la primera instalación): `uv lock --check`, `ruff` (solo lectura) sobre los
ficheros tocados, y pytest sobre los tests del fork + `test_registry.py`, `test_parser_utils.py` y los
parsers text/tika/remote de upstream (sin los que necesitan servicios). `FULL=1 make verify` corre la suite
completa de upstream (lenta; en esta máquina fallarán los tests de OCR porque faltan `qpdf` y `unpaper`, que sí trae la imagen Docker).

`make verify` **no** prueba la conversión real con Gotenberg (tests `live`, necesitan un servidor). Eso lo hace
`make live`: levanta la misma imagen de Gotenberg que figura en `deploy/docker-compose.yml`, ejecuta los tests
marcados `gotenberg` y lo apaga. Úsalo siempre que subas la versión de Gotenberg o de las librerías Rust.

## 6. Dependencias y bumps

- Las dependencias propias viven **solo** en `overlay/deps.txt` (rangos acotados: ambas librerías son jóvenes).
  `pyproject.toml` y `uv.lock` se generan con el `uv` exacto que fija el Dockerfile de upstream (si usas otro más
  viejo reescribe el lockfile entero en otro formato; por eso el script usa `uvx --from uv==<versión>`).
- `make outdated` compara lo fijado con lo último en PyPI y Docker Hub.
- Para subir una dependencia: edita `overlay/deps.txt` → `make apply verify` → commit.
- Si una dependencia no tiene wheel para la arquitectura de la imagen (`cp38-abi3`/`cp310-abi3`, manylinux
  x86_64 y aarch64 hoy), el build Docker fallará al compilar: acota el rango a una versión que sí la tenga.
- Estado actual: `firecrawl-anydoc` 0.2.5 y `pdf-inspector` 1.27.2 (antes 0.2.4 / 1.25.2 en el lock del fork viejo) y
  Gotenberg 8.40 (antes 8.34), validados con `make verify`, `make smoke` y `make live`.
- `valkey:9-alpine` y `mariadb:12` son tags flotantes a propósito: siguen su major solos; `make outdated` no los marca.

## 7. Dockerfile

**El fork no parchea el Dockerfile, y es deliberado.** Cada línea cambiada ahí sería un conflicto en cada release,
y upstream ya lo mantiene al día (3.3 → 3.6: `uv` 0.12 → 0.13 fijado por digest, `jbig2enc` 0.30 → 0.32, se
eliminó `imagemagick`). Del Dockerfile solo **leemos** dos cosas: la versión de `uv` (para que el lockfile no cambie de
formato) y la de Python (para probar con la misma que la imagen).

Seguridad sin tocarlo: `make image` usa `--pull` (refresca tags flotantes); con `NOCACHE=1` repite `apt-get`, que es
lo que trae los parches del SO (una reconstrucción con caché puede arrastrar paquetes viejos); y los parches de
upstream llegan con cada release (`make status`, vigilado cada lunes por `upstream-watch.yml`).

**Medido** en la imagen de v3.6.0 (2,65 GB; build completo ≈ 6 min, la mitad en recoger estáticos):
`site-packages` 1,6 GB (`torch` 744 MB, `scipy` 82 MB, `transformers` 50 MB), frontend 146 MB; los idiomas de
Tesseract que no usas (`deu`, `fra`, `ita`) suman ~5 MB.

Oportunidades, por impacto, **no aplicadas** (todas exigen parchear el Dockerfile):

| Idea | Ahorro | Por qué no se hizo |
| --- | --- | --- |
| Excluir `torch`/`transformers`/`llama_index` si no usas IA (`PAPERLESS_AI_ENABLED`, por defecto `NO`) | ~0,8 GB (≈30 %) | `paperless_ai/vector_store.py` importa `llama_index` a nivel de módulo: hay que comprobar que la app arranca y funciona con IA apagada antes de fiarse. Probar con `make smoke` ampliado + arranque real |
| Cache mounts de BuildKit (`uv`, `pnpm`) | rebuilds locales más rápidos | solo compensa si reconstruyes a menudo; 3 líneas de parche recurrente |
| Quitar idiomas de Tesseract | ~5 MB | irrelevante |

Si algún día aplicas una, hazlo como parche propio (`make save` lo guarda en `overlay/patches/`), añade su
comprobación a `make smoke`, y apunta aquí la razón y la medida.

## 8. Despliegue

```bash
make image NOCACHE=1 smoke      # NOCACHE=1 para la imagen que despliegas (recoge parches de seguridad del SO)
docker push docker.io/ponte124/paperless-ngx:<tag>      # a mano, nunca automático
$EDITOR deploy/.env             # PAPERLESS_TAG=<tag>
cd deploy && cp -n docker-compose.env.example docker-compose.env   # primera vez: pon tu PAPERLESS_SECRET_KEY
docker compose exec webserver document_exporter ../export          # BACKUP antes de actualizar
docker compose up -d
```

- El tag de la imagen sigue tu esquema de fecha (`AA.M.D`, p. ej. `26.12.11`, deducido de tu tag `26.10.11`); `TAG=...` lo cambia.
- `make image` usa `docker buildx build --load`: con un builder `docker-container` (el tuyo, `multi-arch-builder`) sin
  `--load` la imagen queda solo en la caché del builder y no aparece en `docker images`.
- La imagen lleva las etiquetas `fork.upstream.version` y `fork.overlay.revision` (`docker inspect`).
- `make report` muestra la diferencia funcional entre `deploy/` y los compose/env de upstream: solo debe
  quedar lo intencionado (imagen propia, servicio gotenberg, idioma OCR, `ANYDOC_*`, `TIKA_ENABLED=NO`).
  Si upstream cambió algo ahí, cópialo a mano a `deploy/`.
- Entre releases de upstream suele haber migraciones de BD (3.3 → 3.6 las incluye): lee las notas de la release.

### Gotenberg: versiones soportadas

| Gotenberg | `make live` | Nota |
| --- | --- | --- |
| 8.34 | OK | |
| 8.38 | — | la que fija upstream en sus compose de v3.6.0 |
| 8.40 | OK | la fijada en `deploy/` |
| 9.12.0 | **FALLA** (2/2) | Gotenberg 9 renombró el campo `pdfa` → `nativePdfa`; `gotenberg-client` 1.0.0 y 1.2.0 y el parser de Tika de upstream siguen enviando `pdfa`. La conversión simple funciona (200), pero la petición con PDF/A da 400 y el parser **degrada en silencio sin vista previa** |

Para reprobar otra versión sin tocar nada: `make live GOTENBERG_IMAGE=docker.io/gotenberg/gotenberg:<tag>`.
`make outdated` te avisa de un mayor nuevo pero **no es un bump**: pruébalo con `make live` antes.
Si un día `gotenberg-client` o upstream soportan Gotenberg 9, sube la imagen en `deploy/` y en el chart.

### Producción (Kubernetes, namespace `dms`)

Revisado el 2026-12-11 con `kubectl` (solo lectura) y los charts de `k8s-homelab-private/k8slab`:

- Paperless: `ponte124/paperless-ngx:26.10.11` (imagen del fork antiguo, v3.3.0). El tag se define en
  `helm-paperless/values-paperless-celerons.yaml` (`image.tag`) y `helm-paperless/Chart.yaml` (`appVersion`).
  Para desplegar una imagen nueva cambia ambos y haz `helm upgrade`.
- Gotenberg: `gotenberg/gotenberg:9.12.0`, porque `helm-gotenberg/gotenberg/values-gotenberg-paperless-celerons.yaml`
  deja `image.tag: ""` y el chart usa su `appVersion` (9.12.0).
- **Dos problemas encontrados (no corregidos: son tu cluster):**
  1. `PAPERLESS_ANYDOC_GOTENBERG_ENDPOINT=http://gotenberg:3000`, pero el Service `gotenberg` expone el **puerto 80**
     (→ 3000 del contenedor). Comprobado desde el pod: `:3000` da timeout y `http://gotenberg` responde 200.
     Hoy los documentos de oficina se ingieren **sin vista previa**. Corrección: `http://gotenberg`.
  2. Aun corrigiendo el puerto, Gotenberg 9.12.0 no vale (tabla anterior). Fija en el chart `image.tag: "8.40"`
     (Gotenberg no guarda estado, volver a 8.x es seguro).
- Comprobación rápida tras cambiar algo:
  `kubectl exec deploy/paperless -n dms -c main -- curl -sS -m 6 -o /dev/null -w '%{http_code}\n' http://gotenberg/health`
  (debe dar 200) y sube un `.docx` para ver que aparece la vista previa.

## 9. Seguridad: clave secreta expuesta

El fork anterior (`diegosc78/paperless-ngx`, **público**) tiene commiteada una `PAPERLESS_SECRET_KEY` real en
`docker/compose/docker-compose.env` (commit `a9d83b45f`, rama `feature/native-anydoc-parser-v3.3.0`).
El `k8s-paperless-secrets.yaml` de tu repo k8s no contiene esa cadena, así que según ese fichero producción **no** usa
la filtrada; confirma el Secret real sin imprimirlo entero:
`kubectl get secret paperless-secrets -n dms -o jsonpath='{.data.PAPERLESS_SECRET_KEY}' | base64 -d | cut -c1-8`
(si empieza por `VZNYHiDU`, es la filtrada). Si esa clave es o fue la de alguna instancia, **considérala comprometida y rota la clave**
(`python3 -c "import secrets; print(secrets.token_urlsafe(64))"`; invalida las sesiones activas).
Borrar el commit no basta: el contenido sigue accesible por hash y en clones/forks.
En este repo el `docker-compose.env` real está en `.gitignore`, solo se versiona `docker-compose.env.example`
con `change-me`, y `make lint` falla si detecta una clave real o una clave privada.

## 10. Por qué este diseño

- **Overlay en vez de fork con merges**: tus cambios son ~1.000 líneas en 12 ficheros y casi todos nuevos.
  Un `git merge` de upstream arrastra cientos de commits y ficheros (v3.3.0 → v3.6.0 son 364 commits y 730
  ficheros) y los conflictos en `uv.lock` y `pyproject.toml` son casi seguros. Aquí cada release es una descarga
  limpia (5 s) y lo único que puede fallar es uno de 4 parches de ~20 líneas.
- **Releases estables, no `dev`**: `make status` solo considera tags `vX.Y.Z` (ni betas ni rc).
- **Deps con `uv add` y tests en subdirectorio propio**: elimina los parches sobre `pyproject.toml`,
  `uv.lock` y `tests/parsers/conftest.py`, que eran los que más conflictos daban.
- **Contrapartida**: este repo ya no es un «fork» de GitHub (no hay botón de sincronizar ni PRs directos a
  upstream; para contribuir algo, trabaja en `build/`, que es un clon real de upstream).
- Alternativa no usada: registrar el parser por *entry point* (`paperless_ngx.parsers`) evitaría el parche de
  `registry.py`, pero exige empaquetar e instalar una distribución en la imagen, es decir, parchear el Dockerfile.

## 11. Problemas frecuentes

| Síntoma | Causa / solución |
| --- | --- |
| `build/ does not exist yet` | `make apply` (o `make upgrade`) primero |
| `uv.lock` enorme en el diff | se usó un `uv` distinto del fijado; usa siempre `make`, no `uv add` a mano |
| `warning: VIRTUAL_ENV ... ignored` | el script ya lo des-exporta; si lo ves, ejecutas `uv` fuera de `make` |
| tests de `tesseract`/OCR fallan en local | faltan `qpdf`/`unpaper` en tu máquina; el build Docker sí los incluye |
| `make status` sin red | necesita acceso a github.com (`git ls-remote`) |

## 12. Referencia de comandos

`VERSION=vX.Y.Z` fija la release de upstream (por defecto, la última estable). `make help` lista todo.

| Comando | Qué hace |
| --- | --- |
| `make status` | compara `UPSTREAM_VERSION` con la última release de upstream |
| `make outdated` | últimas versiones en PyPI/Docker Hub de lo que fija el fork |
| `make fetch` | descarga (shallow) el tag de upstream en `build/` |
| `make apply` | árbol limpio de upstream + overlay (ficheros, parches, deps); se detiene en conflictos |
| `make report` | diff de `deploy/` contra upstream y cambios de upstream en `overlay/watch.txt` |
| `make verify` | `uv lock --check` + ruff + tests rápidos (`FULL=1`: suite completa) |
| `make save` | regenera `overlay/` desde `build/` y escribe `UPSTREAM_VERSION` |
| `make upgrade` | **todo lo anterior en orden** (apply → report → verify → save) |
| `make image` | `docker build` de `build/` (`TAG=…`, `NOCACHE=1`) |
| `make smoke` | ejecuta la imagen y parsea ficheros reales con el parser del fork |
| `make lint` | comprobaciones de este repo (secretos, parches, compose, deps, docs) |
| `make clean` | borra `build/` y el virtualenv |

## 13. Qué se validó en v3.6.0 (primera ejecución del proceso)

| Comprobación | Resultado |
| --- | --- |
| `make upgrade VERSION=v3.6.0` (tres ejecuciones completas) | 4/4 parches aplican; overlay idéntico tras el ciclo apply → save |
| `make verify` | `uv lock --check`, ruff y **189 tests** OK (tests del fork + registry/utils/text/tika/remote de upstream) |
| `make image smoke` | imagen de 2,65 GB; en ella `anydoc` y `pdf-inspector` cargan y el parser del fork extrae texto de ODT, DOCX y PDF digital |
| `make live` con Gotenberg 8.34 y 8.40 | 2/2 conversiones reales ODT/DOCX → PDF |
| Camino de conflicto (parche contra un tag antiguo) | `apply` sale con 2 y nombra el parche; `save` se niega con marcadores; tras resolver, `save` y `apply` funcionan |
| `make lint` con casos rotos (secreto, dep sin cota, parche sin hashes) | detecta los tres y sale con 1 |
| `make live` con Gotenberg **9.12.0** (la de producción) | **FALLA 2/2**: Gotenberg 9 renombró `pdfa` (ver §8); producción además usa un puerto equivocado |

**No validado:** el arranque completo contra MariaDB con tus datos reales y una migración 3.3 → 3.6 (haz backup, §8),
`FULL=1 make verify` (suite entera de upstream) y `.github/workflows/upstream-watch.yml` (no se puede ejecutar en local).
