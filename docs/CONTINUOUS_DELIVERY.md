# CI/CD — MS3

Ciclo completo de integración y entrega continua de MS3: hooks antes del commit, CI en cada pull request con análisis y cobertura en SonarCloud, y release automático a una VM de la nube en cada push a `main`, llamando por SSH a un script de la máquina. Después del release, el servidor queda monitoreado con Dozzle.

```
git commit
   └─ .husky/pre-commit ── lint-staged (dotnet format sobre los .cs en stage) → pruebas unitarias

pull request hacia main o develop (abrir, actualizar o pedir review)
   └─ CI (ci.yml)
        ├─ build-and-test ── restore → lint → build → unitarias, integración y Pact
        └─ sonarcloud ────── análisis estático + cobertura (OpenCover) en SonarCloud

merge a main (push a main)
   └─ Release (cd.yml)
        ├─ build ──── dotnet build → dotnet test → imágenes de la API y el worker a GHCR (sha-xxxxxxx y latest)
        └─ release ── scp de compose + deploy.sh + topología a /opt/ms3
                      ssh vm "/opt/ms3/deploy.sh sha-xxxxxxx"
                            ├─ docker login ghcr.io (token temporal del job)
                            ├─ docker compose pull + up -d
                            ├─ espera /health
                            └─ si falla: vuelve a la versión anterior y el job queda en rojo
                      curl http://<IP>:8080/health desde fuera
                      resumen del run: contenedores, CPU/RAM y últimos logs

producción
   └─ Dozzle en http://<IP>:9999 ── logs en vivo, CPU y memoria de cada contenedor (con login)
```

## Requisitos de la tarea y dónde se cumplen

| Requisito | Dónde |
|---|---|
| Pre-commit que formatea el código | `.husky/pre-commit` → `lint-staged.config.js` → `dotnet format whitespace` sobre los `.cs` en stage. Si el formato no cumple el `.editorconfig`, el commit se cancela |
| Pre-commit que ejecuta los unit tests | `.husky/pre-commit` → `dotnet test Nurtricenter.MS3.Tests` |
| CI: compilación | `ci.yml`, job `build-and-test` |
| CI: análisis en SonarCloud | `ci.yml`, job `sonarcloud` |
| CI: cobertura en SonarCloud | `ci.yml`, job `sonarcloud` (OpenCover de las pruebas unitarias y de integración) |
| Build solo en PR o al pedir review | `ci.yml`: `pull_request` con `opened`, `synchronize`, `reopened`, `ready_for_review` y `review_requested` |
| Release con 2 jobs: compilación y release | `cd.yml`: job `build` (compila, prueba y publica imágenes) y job `release` (despliegue por SSH) |
| Release solo en push a `main` | `cd.yml`: `on: push: branches: [main]` |
| Release en una VM por SSH y Docker | `deploy/deploy.sh` en la VM, llamado por SSH; el stack es `deploy/docker-compose.prod.yml` |
| Monitoreo después del release | Dozzle en el puerto 9999, y el resumen del run con estado, recursos y logs |
| `main` y `develop` bloqueadas para commit directo | Ruleset del repositorio (ver *Proteger las ramas*) |

## Piezas

| Archivo | Qué hace |
|---|---|
| `.husky/pre-commit`, `lint-staged.config.js` | Hook de git: formato y pruebas unitarias antes de cada commit. `pnpm install` lo activa |
| `.github/workflows/ci.yml` | Integración continua en cada pull request y al pedir review |
| `.github/workflows/cd.yml` | Release en cada push a `main`, o a mano (*Run workflow*) |
| `Dockerfile`, `Nurtricenter.MS3.WorkerService/Dockerfile` | Imágenes multi-etapa de la API y el worker |
| `deploy/docker-compose.prod.yml` | Stack de la VM: Postgres, RabbitMQ, API, worker y Dozzle. Solo se exponen la API (8080) y Dozzle (9999) |
| `deploy/deploy.sh` | Script de la VM que actualiza y relanza MS3, con verificación de salud y rollback |
| `deploy/setup-server.sh` | Prepara una VM Ubuntu nueva: Docker, usuario `deploy`, clave SSH, `/opt/ms3`, su `.env` y el usuario de Dozzle |

Las imágenes quedan en `ghcr.io/nur-tricenter/ms3-contracting-api` y `ghcr.io/nur-tricenter/ms3-contracting-worker`. El job usa el `GITHUB_TOKEN` del propio workflow para publicar y para que la VM descargue, así que no hace falta una cuenta de Docker Hub ni guardar un token en la VM.

MS3 corre en **modo standalone**: sus dependencias (MS1, MS2, MS4, MS5) están simuladas, con los datos de ejemplo sembrados al arrancar.

## Puesta en marcha (una sola vez)

### 1. Crear la VM
Cualquier proveedor sirve (AWS, Azure, GCP, DigitalOcean). Mínimo recomendado:
- Ubuntu Server 22.04 o 24.04 (x86), 2 vCPU, **2 GB de RAM**, 20 GB de disco.
- IP pública fija.
- Reglas de entrada en el firewall del proveedor: **TCP 22** (SSH), **TCP 8080** (API de MS3) y **TCP 9999** (Dozzle).

### 2. Generar la clave de GitHub Actions
En tu PC:
```bash
ssh-keygen -t ed25519 -C "github-actions-ms3" -f ms3-deploy -N ""
```
Quedan dos archivos: `ms3-deploy` (privada, va a GitHub) y `ms3-deploy.pub` (pública, va a la VM). No subas ninguno al repositorio.

### 3. Preparar la VM
Entra a la VM con el usuario que te dio el proveedor y corre:
```bash
curl -fsSLO https://raw.githubusercontent.com/Nur-tricenter/ms3-contract-and-production/main/deploy/setup-server.sh
sudo bash setup-server.sh "ssh-ed25519 AAAA...resto-de-la-clave... github-actions-ms3"
```
Entre comillas va la única línea de `ms3-deploy.pub`. Al final imprime:
- la contraseña del usuario `admin` de Dozzle (queda guardada en `/opt/ms3/.dozzle-password`);
- la huella del servidor (línea que empieza con `<IP-PUBLICA>`), para el secreto opcional `SSH_KNOWN_HOSTS`.

### 4. Cargar los secretos en GitHub
Repositorio → **Settings → Secrets and variables → Actions → New repository secret**:

| Secreto | Valor |
|---|---|
| `SSH_HOST` | IP pública de la VM |
| `SSH_USER` | `deploy` |
| `SSH_PRIVATE_KEY` | Contenido completo de `ms3-deploy` (incluye las líneas `BEGIN` y `END`) |
| `SSH_PORT` | Opcional; `22` por defecto |
| `SSH_KNOWN_HOSTS` | Opcional; la línea que imprimió `setup-server.sh`, con la IP real. Sin él, el job confía en la huella que lee al conectarse |

### 5. Proteger las ramas
Repositorio → **Settings → Rules → Rulesets → New branch ruleset**:
- *Enforcement status*: **Active**.
- *Target branches*: **Add target → Include by pattern** → `main` y `develop`.
- Reglas: **Restrict deletions**, **Require a pull request before merging**, **Require status checks to pass** (agregar `Build, lint y pruebas` y `SonarCloud`) y **Block force pushes**.

Con esto nadie puede hacer push directo a esas ramas: todo entra por pull request, que es lo que dispara el CI.

### 6. Primer release
Merge de un PR a `main`, o **Actions → Release → Run workflow** sobre `main`. Al terminar, el resumen del run muestra las URL, el estado de los contenedores y los últimos logs; el entorno **production** enlaza a `http://<IP>:8080/swagger`.

## Uso diario
Rama → PR (corre el CI) → review y merge → Release → VM actualizada, sin pasos manuales. Cada release usa la imagen del commit exacto (`sha-xxxxxxx`), así que se puede volver a una versión anterior en la VM con:
```bash
/opt/ms3/deploy.sh sha-<commit-anterior>
```

## Monitoreo
- **Dozzle**: `http://<IP>:9999`, usuario `admin` y la contraseña de `/opt/ms3/.dozzle-password`. Muestra en vivo los logs de cada contenedor (API, worker, Postgres, RabbitMQ), con búsqueda, y su consumo de CPU y memoria.
- **Resumen del run de Release**: después de cada despliegue deja el estado de los contenedores, el uso de recursos y los últimos 40 logs de la API y el worker.
- **En la VM**:
```bash
cd /opt/ms3
cat .current-tag
MS3_TAG=$(cat .current-tag) docker compose -f docker-compose.prod.yml ps
MS3_TAG=$(cat .current-tag) docker compose -f docker-compose.prod.yml logs --tail 50 api
```
RabbitMQ solo escucha dentro de la VM. Para ver su consola desde tu PC: `ssh -L 15672:localhost:15672 deploy@<IP>` y abre `http://localhost:15672` (`guest` / `guest`).

## Si algo falla

| Síntoma en el job | Causa probable |
|---|---|
| `Falta el secreto SSH_…` | No se cargó el secreto en el repositorio |
| `Permission denied (publickey)` | La clave pública no está en la VM, o `SSH_USER` no es `deploy` |
| `ssh: connect … timed out` | El puerto 22 está cerrado en el firewall del proveedor |
| `denied` al publicar o al hacer `pull` | El paquete de GHCR no está vinculado al repositorio. En GitHub → Packages → el paquete → *Package settings*, dar acceso de escritura/lectura a este repositorio |
| `deploy.sh` dice que la API no respondió | Revisar los logs que imprime. El script ya volvió a la versión anterior |
| `/health no responde desde fuera` | MS3 está arriba pero el puerto 8080 está cerrado en el firewall del proveedor |
| Dozzle no abre | El puerto 9999 está cerrado en el firewall del proveedor |

## Guion del video (1–2 minutos)

1. **(15 s)** Repo en GitHub: `.husky/pre-commit`, `ci.yml` y `cd.yml`. Hacer un commit pequeño y mostrar en la terminal cómo corren el formato y las pruebas unitarias.
2. **(20 s)** Abrir el PR: corre el **CI** (build y pruebas, SonarCloud con cobertura). Mostrar que `main` no acepta push directo.
3. **(30 s)** Merge: arranca **Release** con sus dos jobs. Abrir *Ejecutar deploy.sh en la VM* (`pull`, `up -d`, `MS3 sha-… responde`) y el resumen del run.
4. **(15 s)** Navegador: `http://<IP>:8080/swagger` con el cambio. En la VM: `cat /opt/ms3/.current-tag` muestra el nuevo sha.
5. **(15 s)** Dozzle en `http://<IP>:9999`: logs en vivo de la API y el worker, CPU y memoria.
6. **(5 s)** Cierre: «Hooks, CI con SonarCloud, release por SSH con Docker y monitoreo.»
