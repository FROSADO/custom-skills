---
name: onecloudriver-container-testing
description: "Cómo probar el empaquetado (make deb / make rpm) y la instalación del paquete de onecloudriver dentro de un contenedor Docker: imagen correcta a usar (¡NUNCA -slim si hay que verificar documentación/man!), instalación de herramientas y Go, clonado/limpieza de artefactos, verificación de la unit dentro del .deb/.rpm, instalación real con dpkg -i y comprobación post-instalación. Incluye los pitfalls reales encontrados (path-exclude de las imágenes slim, quirks del snap Docker en Ubuntu Core, git dubious ownership, VCS stamping, Go viejo en apt, artefactos stale). Usa SIEMPRE que se pida probar/testear el .deb o .rpm generado en un contenedor, verificar que el paquete se instala bien, o diagnosticar ficheros que 'faltan' tras instalar."
user-invocable: true
---

# onecloudriver — Testing del paquete (.deb/.rpm) en contenedor Docker

> Cómo generar, instalar y verificar el paquete de onecloudriver dentro de un
> contenedor. Este skill condensa los aprendizajes de la sesión de testing de
> la issue #44 (unit systemd con `%i`) y #40 (tilde en mountpoint), incluyendo
> el falso misterio de los ficheros que "desaparecían" tras `dpkg -i`.

## 🎯 Regla principal: la imagen del contenedor SÍ importa

**NUNCA uses una imagen `-slim` (p. ej. `debian:bookworm-slim`) para probar la
instalación del paquete si quieres verificar que se instalan la documentación
y las man pages.** Las imágenes slim llevan `/etc/dpkg/dpkg.cfg.d/docker` con:

```
path-exclude /usr/share/doc/*
path-exclude /usr/share/man/*
```

Eso hace que `dpkg -i` **lea los datos de esos ficheros y los descarte a
propósito** (característica de diseño para ahorrar espacio), aunque el
paquete sea 100% correcto. Síntoma típico: binario y unit instalados, pero
`README.md` y `man1/*` "no existen en disco" mientras `dpkg -L` los lista y
`dpkg-deb -x` los extrae sin problema.

- ✅ **Para probar la instalación completa (incl. docs y man):**
  `debian:bookworm` (o `ubuntu:24.04`), la imagen **normal**, que sí trae man.
- ⚠️ `-slim` solo sirve si solo se valida el binario + la unit systemd.
- Diagnóstico rápido del síntoma (ficheros de `/usr/share/doc|man` que faltan
  tras `dpkg -i`): `cat /etc/dpkg/dpkg.cfg.d/* | grep path-exclude`.
  Prueba de control para confirmar que es del entorno y no del paquete:
  instalar `man-db` (paquete oficial Debian) → también "pierde" sus man pages
  en slim. En una imagen normal el mismo `dpkg -i` instala todo.

### El equivalente en Fedora/RPM: `tsflags=nodocs`

**El contenedor `fedora:latest` tiene el MISMO problema que Debian slim, con
otro mecanismo.** Su `/etc/dnf/dnf.conf` trae `tsflags=nodocs`, que hace que
`dnf install` **omita `%doc` (README, man pages)** al instalar — aunque el
paquete sea 100% correcto (aprendido el 2026-08-13, testing del `.rpm` de la
#44). Síntoma idéntico: binario, unit y `%license` instalados, pero README y
man pages "no existen en disco" aunque `rpm -ql` los lista.

- Diagnóstico: `cat /etc/dnf/dnf.conf` → `tsflags=nodocs`.
- **Solución**: instalar con `rpm -ivh` (que NO aplica `tsflags`) o con
  `dnf install --setopt=tsflags= ...`. Tras eso, README y man pages aparecen.
- El criterio de qué se omite: `%doc` (README, man) se salta; `%license`
  (LICENSE) y los ficheros normales (binario, unit) NO se saltan.

## 🖥️ Entorno: quirks del snap Docker en Ubuntu Core (este host)

- **No se pueden parar/borrar contenedores**: `docker stop`/`rm` fallan con
  `permission denied` (el confinement del snap impide señalizar el PID 1).
  **No bloquea nada**: se pueden crear contenedores nuevos sin problema.
- **`sudo` falla** con `a terminal is required to read the password` (mi shell
  no tiene terminal interactiva). No lo necesito: el usuario está en el grupo
  `docker` y puede operar sin sudo.
- **No pelearse con stop/rm**: para "reiniciar" la prueba, crear un contenedor
  nuevo con nombre distinto (`ocr-test-1`, `ocr-test-2`, ...).
- **Los bind mounts muestran vistas inconsistentes** con este daemon (el
  contenedor ve menos entradas que el host) → evitarlos para verificar.
- **`--tmpfs /usr/share` rompe apt** (los índices de apt viven en
  `/usr/share`) → no usar tmpfs en /usr/share.
- Los contenedores huérfanos se acumulan (no se pueden borrar); son inofensivos.

## 📦 Flujo completo de prueba (recomendado)

### 1. Contenedor correcto + herramientas

```bash
docker run -d --name ocr-pkg-test debian:bookworm sleep infinity
docker exec ocr-pkg-test bash -c '
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    make git curl ca-certificates dpkg-dev fuse3 systemd
  echo TOOLS_OK'
```

- `fuse3` se instala de paso para satisfacer `Depends: fuse3` del paquete
  (si no, `dpkg -i` deja el paquete en estado `unpacked` sin configurar).
- `systemd` trae `systemd-analyze` para verificar la unit.
- ⚠️ El apt de Debian trae **Go 1.19**, demasiado viejo para el `go.mod`
  (pide 1.25.x). Descargar el toolchain oficial:

```bash
docker exec ocr-pkg-test bash -c '
  cd /tmp && curl -fsSL -o go.tgz https://go.dev/dl/go1.25.12.linux-amd64.tar.gz
  tar -C /usr/local -xzf go.tgz && /usr/local/go/bin/go version'
# usar con: export PATH=/usr/local/go/bin:$PATH GOCACHE=/tmp/gocache
```

### 2. Traer el código (clone limpio > docker cp)

`docker cp .` **no trae el repo git completo** y además provoca
**`dubious ownership`** (los ficheros copiados son de otro UID → git se
niega). Opciones:

```bash
# Opción A (limpia): clone directo de la rama
git clone -q -b <rama> git@github.com-frosado:FROSADO/onecloudriver.git /build
# Opción B (tras docker cp): marcar el dir como seguro
git config --global --add safe.directory /build
```

- **VCS stamping**: el build de `make` puede fallar por stamping git inválido
  dentro del contenedor. Para pruebas rápidas del empaquetado:
  `go build -buildvcs=false -o onecloudriver ./cmd/onecloudriver` (solo para
  la prueba; NO tocar el Makefile).

### 3. Limpiar artefactos stale (¡crítico!)

`make deb`/`make rpm` escriben los paquetes en la **raíz del repo**, y están
**gitignored** (no salen en `git status`). Un `ls onecloudriver_*.deb | head -1`
puede elegir un paquete **viejo** de una prueba anterior (orden alfabético)
y hacer que instales el artefacto equivocado.

```bash
rm -f onecloudriver_*.deb onecloudriver-*.rpm   # SIEMPRE antes de regenerar
make deb
```

### 4. Verificar la unit DENTRO del paquete (no afectado por path-exclude)

```bash
# .deb: lee directamente el tar del paquete
dpkg-deb --fsys-tarfile onecloudriver_*.deb \
  | tar -xO ./usr/lib/systemd/user/onecloudriver@.service
# .rpm
rpm2cpio onecloudriver-*.rpm \
  | cpio -id --to-stdout 'usr/lib/systemd/user/onecloudriver@.service' 2>/dev/null
```

Sanity checks del specifier `%i` (regresión de la issue #44):

```bash
UNIT=$(dpkg-deb --fsys-tarfile onecloudriver_*.deb \
  | tar -xO ./usr/lib/systemd/user/onecloudriver@.service)
echo "$UNIT" | grep -c '%%i'          # debe ser 0 (secuencia escapada rota)
echo "$UNIT" | grep -c '[^%]%i'       # debe ser >= 1 (specifier real)
echo "$UNIT" | grep -c '%h'           # mountpoint con home del usuario
```

Verificación semántica con systemd:
`systemd-analyze verify <unit>` (exit 0 = ok).

### 5. Instalación real y verificación post-instalación

**⚠️ Instalar `fuse3` ANTES de `dpkg -i`** para que el paquete se **configure**
y quede en estado `install ok installed`. El paquete declara `Depends: fuse3`:
si falta, `dpkg -i` deja el paquete en `install ok unpacked` (desempaquetado
pero **sin configurar**, con "dependency problems - leaving unconfigured") —
los ficheros sí se copian, pero el estado no es el de una instalación limpia.

```bash
# 0) Satisfacer la dependencia (si no se hizo al crear el contenedor)
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends fuse3

# 1) Instalar
dpkg -i onecloudriver_*.deb

# 2) Estado: debe ser "install ok installed" (NO "unpacked")
dpkg -s onecloudriver | grep -E 'Status|Version'
dpkg -L onecloudriver                      # lista de ficheros instalados
```

Comprobaciones en disco (¡con la imagen **normal**, no slim, deben estar TODAS):

```bash
/usr/local/bin/onecloudriver --version                          # binario ejecutable
ls -la /usr/lib/systemd/user/onecloudriver@.service             # unit con %h/OneDrive/%i
grep ExecStart /usr/lib/systemd/user/onecloudriver@.service
ls -la /usr/share/doc/onecloudriver/README.md                   # doc
ls -la /usr/share/man/man1/onecloudriver.1.gz                   # man EN
ls -la /usr/share/man/es/man1/onecloudriver.1.gz                # man ES
zcat /usr/share/man/man1/onecloudriver.1.gz | head -5           # gzip válido
```

> 💡 Criterio de éxito: `dpkg -s onecloudriver` debe mostrar
> `Status: install ok installed` (no `unpacked`) y `dpkg -L` debe listar los
> 8 ficheros (binario, unit, README y 2 man pages). Eso confirma que la
> dependencia estaba satisfecha y el paquete quedó configurado.

### 5b. Instalación del `.rpm` en Fedora (ojo con `tsflags=nodocs`)

El `make rpm` necesita `rpmbuild` (en el host Debian/Zorin no suele estar:
`sudo apt-get install rpm rpm-build`; en Fedora: `dnf install rpm-build`).
Se genera con `make rpm` → `onecloudriver-<ver>-<rel>.<arch>.rpm` y declara
`Requires: fuse3`.

```bash
# 0) Contenedor Fedora + dependencia (fuse3)
docker run -d --name ocr-rpm-test fedora:latest sleep infinity
docker exec ocr-rpm-test dnf install -y fuse3

# 1) Instalar. ⚠️ NO usar 'dnf install' a secas: aplica tsflags=nodocs y
#    se saltan README/man. Usar rpm directamente (o dnf --setopt=tsflags=)
rpm -ivh onecloudriver-*.rpm
# alternativa: dnf install -y --setopt=tsflags= ./onecloudriver-*.rpm

# 2) Estado
rpm -q onecloudriver
rpm -ql onecloudriver                     # lista de ficheros instalados
```

Comprobaciones en disco (con `rpm -ivh` deben estar TODAS):

```bash
/usr/local/bin/onecloudriver --version                          # binario ejecutable
cat /usr/lib/systemd/user/onecloudriver@.service                # unit con %h/OneDrive/%i
ls -la /usr/share/doc/onecloudriver/README.md                   # doc (¿se salto? → tsflags=nodocs)
ls -la /usr/share/man/man1/onecloudriver.1.gz                   # man EN
ls -la /usr/share/man/es/man1/onecloudriver.1.gz                # man ES
ls -la /usr/share/licenses/onecloudriver/LICENSE                # license
zcat /usr/share/man/man1/onecloudriver.1.gz | head -5           # gzip válido
```

## 🧩 Diagnóstico diferencial de "ficheros que faltan tras dpkg -i"

| Herramienta | ¿Aplica `path-exclude`? | Resultado en slim |
|---|---|---|
| `dpkg -i` / `dpkg --unpack` | **SÍ** | Docs/man de `/usr/share` NO se escriben |
| `dpkg -x` (= `dpkg-deb -x`) | NO | Extrae TODO |
| `dpkg-deb --fsys-tarfile \| tar` | NO | Lee TODO del paquete |

La discrepancia entre `dpkg -x` (todo OK) y `dpkg -i` (faltan ficheros) es la
**firma característica** de `path-exclude`. Confirmación con strace:
dpkg lee el header de la entrada y **nunca hace `openat(.dpkg-new)`** — decide
no escribir antes de abrir (lee los datos y los descarta). No es un bug del
paquete, del Makefile ni del filesystem (reproduce igual en overlayfs, tmpfs
y ext4 real).

## 🛠️ Higiene de scripts en contenedores

- Escribir el script en el host y copiarlo:
  `docker cp /tmp/test.sh <c>:/tmp/test.sh && docker exec <c> bash /tmp/test.sh`
  → evita la locura de comillas anidadas en `docker exec bash -c '...'`.
- `docker cp` de un **symlink copia el symlink, no el target** (si falta el
  target, el binario copiado no arranca: "error while loading shared
  libraries"). Copiar los ficheros reales o `cp -L`.
- Los checks de la cadena `&&` fallan silenciosamente si el paso anterior no
  llegó a ejecutarse → separar pasos críticos y verificar con `which`.

## 🧪 Suite de integración FUSE en la imagen del CI (no empaquetado)

Para correr la suite de integración FUSE (`make test-integration-short`,
`internal/fs` con `-tags integration`) en un contenedor **aislado** (sus
mounts FUSE viven en el namespace del contenedor, no ensucian el host) se usa
la imagen del propio repo `ghcr.io/frosado/onecloudriver-ci:latest-ci`
(aplicado el 2026-09-06, validación del canal de control #147):

```bash
docker run --rm --privileged \
  -v "$PWD":/workspace \
  -v "$HOME/go/pkg/mod":/go/pkg/mod:ro \
  -w /workspace \
  -e GOCACHE=/tmp/gocache -e GOPATH=/go \
  ghcr.io/frosado/onecloudriver-ci:latest-ci \
  bash -c 'export PATH=/usr/local/go/bin:/go/bin:$PATH; \
    git config --global --add safe.directory "*"; \
    go build ./... && make test-integration-short'
```

Pitfalls reales encontrados:
- **`go` no está en el PATH de la imagen** (el binario está en
  `/usr/local/go/bin`, pero ese dir no está en `PATH`). Exportar el PATH
  dentro del comando.
- **Usar `bash -c`, NO `bash -lc`**: el `-l` (login) relee los perfiles y
  resetea el PATH que acabes de pasar con `-e PATH=...` → `go: command not
  found` aunque exista.
- **`git dubious ownership`** al compilar sobre el repo montado (owner del
  host ≠ root del contenedor): `git config --global --add safe.directory "*"`.
- El warning `writing stat cache: ... read-only file system` por montar
  `/go/pkg/mod` como `:ro` es **inofensivo** (usa el cache local igualmente).
- La imagen deja un `covprofile` con **owner root** en el repo montado (lo
  crea el target de integración) → borrarlo después:
  `rm -f covprofile` (el dir es del host, así que `rm` funciona igual).
- La `go version` de la imagen puede ser más nueva que la de `go.mod`
  (p. ej. 1.26.8 vs 1.26.7): correcto, `go.mod` fija un mínimo.

## 🔁 Frecuencia / actualización

- El skill es una fotografía del flujo: si el entorno cambia (daemon docker
  distinto, dpkg nuevo, imagen base nueva), actualízalo.
- Los directorios `.agents/skills/` y `.claude/skills/` están gitignored
  (tooling personal): este skill **no** se commitea ni necesita issue.
- Mantener sincronizadas ambas copias: `cp .agents/skills/<nombre>/SKILL.md
  .claude/skills/<nombre>/SKILL.md` y verificar `diff -q`.

## 🔗 Referencias

- Skill `onecloudriver-iteration-review`: flujo de revisión del proyecto
  (donde se decidieron las issues #40 y #44).
- Skill `onecloudriver-contributing`: convenciones del repo.
- `Makefile`: targets `deb`/`rpm` y el sanity check integrado de la unit.
- `.github/workflows/release.yml`: paso "Verify packaged systemd unit".
