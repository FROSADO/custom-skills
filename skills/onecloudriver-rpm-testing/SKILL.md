---
name: onecloudriver-rpm-testing
description: "Cómo probar el paquete .rpm de onecloudriver (make rpm) y su instalación dentro de un contenedor Docker RPM-based (Fedora/RHEL/Rocky/AlmaLinux): imagen a usar, herramientas (rpm-build, fuse3), Go 1.25.x, clonado/limpieza de artefactos, verificación de la unit dentro del .rpm (rpm2cpio | cpio CON prefijo './'), instalación real (rpm -ivh, no dnf a secas por tsflags=nodocs) y comprobación post-instalación. Incluye los pitfalls reales encontrados (tsflags=nodocs de las imágenes Fedora, el patrón './' obligatorio en cpio, git dubious ownership, Go viejo en dnf, artefactos stale). Usa SIEMPRE que se pida probar/testear el .rpm generado en un contenedor, verificar que el paquete RPM se instala bien, o diagnosticar ficheros que 'faltan' tras instalar."
user-invocable: true
---

# onecloudriver — Testing del paquete `.rpm` en contenedor

> Cómo generar, instalar y verificar el paquete RPM de onecloudriver dentro de
> un contenedor. Condensa los aprendizajes del testing del `.rpm` de la issue
> #44 (unit systemd con `%i`) y aplica los criterios ya aprendidos con el
> `.deb` (skill `onecloudriver-container-testing`).

## 🎯 Regla principal: `tsflags=nodocs` en las imágenes Fedora

**El contenedor `fedora:latest` trae `tsflags=nodocs` en `/etc/dnf/dnf.conf`**,
lo que hace que `dnf install` **omita los ficheros `%doc` (README y man pages)**
al instalar — aunque el paquete sea 100% correcto. Es el equivalente RPM del
`path-exclude` de las imágenes Debian `-slim`.

- Síntoma: binario, unit y `%license` instalados, pero README y man pages "no
  existen en disco" mientras `rpm -ql` los lista.
- Diagnóstico: `cat /etc/dnf/dnf.conf` → `tsflags=nodocs`.
- **Solución**: instalar con `rpm -ivh` (NO aplica `tsflags`) o con
  `dnf install --setopt=tsflags= ...`. Tras eso, README y man pages aparecen.
- Qué se omite: `%doc` (README, man) se salta; `%license` (LICENSE) y los
  ficheros normales (binario, unit) NO se saltan.

## 🖥️ Imagen y herramientas

```bash
# Imagen RPM-based (Fedora es la más cómoda; para RHEL-family usar
# rockylinux:9 / almalinux:9 si se quiere validar el arranque en el9)
docker run -d --name ocr-rpm-test fedora:latest sleep infinity

docker exec ocr-rpm-test bash -c '
  dnf install -y rpm-build fuse3 make git curl ca-certificates
  echo TOOLS_OK'
```

- `fuse3` **ANTES de instalar** el paquete: el `.rpm` declara
  `Requires: fuse3` (igual que `Depends` en el `.deb`). Con `rpm -ivh` sin
  `fuse3` instalado, rpm falla con "Failed dependencies".
- `rpm-build` aporta `rpmbuild` para `make rpm` (si se construye dentro del
  contenedor). Si se construye en el host, basta con tener `rpm`/`rpm2cpio`.

## 📦 Flujo completo de prueba

### 1. Construir el `.rpm` (host o contenedor)

`make rpm` necesita `rpmbuild` + Go. En el host Debian/Zorin:
`sudo apt-get install rpm rpm-build`. Genera
`onecloudriver-<ver>-<rel>.<arch>.rpm` (el release usa `.` en vez de `-`,
p. ej. `onecloudriver-0.1.2-34.gf461bcd.x86_64.rpm`, porque RPM no admite
guiones en la versión).

```bash
rm -f onecloudriver-*.rpm        # SIEMPRE limpiar artefactos stale (gitignored)
make rpm
```

- ⚠️ El apt/dnf de las distros trae **Go viejo** (1.19/1.23) frente al
  `go.mod` (1.25.x). Si se compila dentro del contenedor, descargar el
  toolchain oficial: `curl -fsSL -o go.tgz
  https://go.dev/dl/go1.25.12.linux-amd64.tar.gz && tar -C /usr/local -xzf
  go.tgz` y `export PATH=/usr/local/go/bin:$PATH GOCACHE=/tmp/gocache`.
- **VCS stamping**: si el build falla por git inválido en el contenedor, usar
  `go build -buildvcs=false` solo para la prueba (NO tocar el Makefile).
- **Clone limpio > `docker cp`** (que da `dubious ownership`):
  `git clone -q -b <rama> git@github.com-frosado:FROSADO/onecloudriver.git`
  o `git config --global --add safe.directory /build`.

### 2. Verificar la unit DENTRO del `.rpm` — ⚠️ patrón con `./`

**`rpm2cpio` guarda los paths con prefijo `./`**, y además **el flag `-d` rompe
`--to-stdout`** (con `-d`, cpio 2.15 no emite nada a stdout). La combinación
correcta es `cpio -i --to-stdout` (SIN `-d`) + patrón CON `./`:

```bash
# ✅ CORRECTO: sin '-d' y con './'
rpm2cpio onecloudriver-*.rpm \
  | cpio -i --to-stdout './usr/lib/systemd/user/onecloudriver@.service'
# ❌ INCORRECTO (falta './'): devuelve 0 bytes
rpm2cpio onecloudriver-*.rpm \
  | cpio -i --to-stdout 'usr/lib/systemd/user/onecloudriver@.service'
# ❌ INCORRECTO (con '-d'): devuelve 0 bytes aunque lleve './'
rpm2cpio onecloudriver-*.rpm \
  | cpio -id --to-stdout './usr/lib/systemd/user/onecloudriver@.service'
# Alternativa robusta: extraer todo y cat
rm -rf /tmp/rpmx && mkdir /tmp/rpmx && cd /tmp/rpmx
rpm2cpio /abs/path/onecloudriver-*.rpm | cpio -id
cat /tmp/rpmx/usr/lib/systemd/user/onecloudriver@.service
```

Sanity checks del specifier `%i` (regresión de la issue #44):

```bash
UNIT=$(rpm2cpio onecloudriver-*.rpm | cpio -i --to-stdout './usr/lib/systemd/user/onecloudriver@.service')
echo "$UNIT" | grep -c '%%i'          # debe ser 0 (secuencia escapada rota)
echo "$UNIT" | grep -c '[^%]%i'       # debe ser 2 (ExecStart + ExecStop)
echo "$UNIT" | grep -c '%h'           # debe ser 2 (mountpoint con home)
```

> ⚠️ Este pitfall (`./`) es un **bug real en `.github/workflows/release.yml`**:
> el paso "Verify packaged systemd unit" usa el patrón SIN `./` para el `.rpm`,
> por lo que `/tmp/unit.rpm` quedaría vacío y el `grep -q '[^%]%i'` haría
> fallar el release en el primer tag `v*`. Ver skill
> `onecloudriver-iteration-review` para el flujo de corregirlo.

### 3. Instalar (rpm -ivh, no dnf a secas)

```bash
# 0) Dependencia (obligatoria, o rpm falla con "Failed dependencies")
docker exec ocr-rpm-test dnf install -y fuse3

# 1) Instalar. ⚠️ NO 'dnf install' a secas (aplica tsflags=nodocs y se salta
#    README/man). Usar rpm directamente, o dnf con --setopt=tsflags=
docker cp onecloudriver-*.rpm ocr-rpm-test:/tmp/onecloudriver.rpm
docker exec ocr-rpm-test rpm -ivh /tmp/onecloudriver.rpm
# alternativa equivalente:
# docker exec ocr-rpm-test dnf install -y --setopt=tsflags= /tmp/onecloudriver.rpm
```

### 4. Verificación post-instalación

```bash
rpm -q onecloudriver                                    # paquete instalado
rpm -ql onecloudriver                                   # lista de ficheros
rpm -qd onecloudriver                                   # solo los %doc (README + man)
rpm -qR onecloudriver | grep fuse3                      # dependencia declarada

/usr/local/bin/onecloudriver --version                  # binario ejecutable
cat /usr/lib/systemd/user/onecloudriver@.service        # unit con %h/OneDrive/%i
grep -c '%%i' /usr/lib/systemd/user/onecloudriver@.service      # debe ser 0
grep -c '[^%]%i' /usr/lib/systemd/user/onecloudriver@.service   # debe ser 2

ls -la /usr/share/doc/onecloudriver/README.md           # doc (¿falta? → tsflags=nodocs)
ls -la /usr/share/man/man1/onecloudriver.1.gz           # man EN
ls -la /usr/share/man/es/man1/onecloudriver.1.gz        # man ES
ls -la /usr/share/licenses/onecloudriver/LICENSE        # license
zcat /usr/share/man/man1/onecloudriver.1.gz | head -5   # gzip válido
```

## 🧩 Diagnóstico diferencial de "ficheros que faltan tras instalar"

| Instalador | ¿Aplica `tsflags=nodocs`? | Resultado |
|---|---|---|
| `dnf install` (a secas) | **SÍ** (lee `/etc/dnf/dnf.conf`) | README/man NO se escriben |
| `rpm -ivh` | NO | Escribe TODO |
| `dnf install --setopt=tsflags=` | NO (flag vaciado) | Escribe TODO |
| `rpm2cpio \| cpio` | NO (lee el paquete) | Lee TODO |

La discrepancia entre `rpm -ql` (lista los ficheros) y `ls` en disco (faltan)
es la **firma característica** de `tsflags=nodocs` — no es un bug del paquete.
Verificar también el patrón `./` de `cpio` (sección 2): si la extracción da
0 bytes, no es que la unit falte, es el patrón.

## 🔁 Frecuencia / actualización

- El skill es una fotografía del flujo: si cambia el daemon docker, la imagen
  base o `rpmbuild`, actualízalo.
- Los directorios `.agents/skills/` y `.claude/skills/` están gitignored
  (tooling personal): este skill **no** se commitea ni necesita issue.
- Mantener sincronizadas ambas copias: `cp .agents/skills/<nombre>/SKILL.md
  .claude/skills/<nombre>/SKILL.md` y verificar `diff -q`.

## 🔗 Referencias

- Skill `onecloudriver-container-testing`: el flujo equivalente para `.deb`
  (imagen slim + `path-exclude`, `dpkg-deb --fsys-tarfile | tar`).
- Skill `onecloudriver-iteration-review`: revisión del proyecto y estado del
  CI/releases (donde vive el bug del patrón `./` en `release.yml`).
- `Makefile`: target `rpm` y el sanity check integrado de la unit.
- `.github/workflows/release.yml`: paso "Verify packaged systemd unit".
