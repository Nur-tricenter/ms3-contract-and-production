# Continuous Delivery — MS3

Ciclo inicial de entrega continua de MS3: cada push a `main` que pasa el CI se compila en GitHub Actions, se publica como imagen Docker y se despliega solo en una VM de la nube, llamando por SSH a un script de la máquina.

```
push a main
   │
   ▼
CI (ci.yml) ── restore → lint → build → pruebas unitarias, integración y Pact → SonarCloud
   │ verde
   ▼
CD (cd.yml)
   ├─ build-and-push ── docker build de la API y el worker → push a GHCR (tag sha-xxxxxxx y latest)
   └─ deploy ────────── scp de compose + deploy.sh + topología a /opt/ms3
                        ssh vm "/opt/ms3/deploy.sh sha-xxxxxxx"
                              ├─ docker login ghcr.io (token temporal del job)
                              ├─ docker compose pull + up -d
                              ├─ espera /health
                              └─ si falla: vuelve a la versión anterior y el job queda en rojo
                        curl http://<IP>:8080/health desde fuera
```

## Piezas

| Archivo | Qué hace |
|---|---|
| `.github/workflows/ci.yml` | Integración continua en cada push y PR (ya existía) |
| `.github/workflows/cd.yml` | Se dispara cuando el CI termina bien sobre `main`, o a mano (*Run workflow*). Publica las imágenes y despliega |
| `Dockerfile`, `Nurtricenter.MS3.WorkerService/Dockerfile` | Imágenes multi-etapa de la API y el worker |
| `deploy/docker-compose.prod.yml` | Stack de la VM: Postgres, RabbitMQ, API y worker. Solo la API se expone (puerto 8080) |
| `deploy/deploy.sh` | Script de la VM que actualiza y relanza MS3, con verificación de salud y rollback |
| `deploy/setup-server.sh` | Prepara una VM Ubuntu nueva: Docker, usuario `deploy`, clave SSH, `/opt/ms3` y su `.env` |

Las imágenes quedan en `ghcr.io/nur-tricenter/ms3-contracting-api` y `ghcr.io/nur-tricenter/ms3-contracting-worker`. El job usa el `GITHUB_TOKEN` del propio workflow para publicar y para que la VM descargue, así que no hace falta una cuenta de Docker Hub ni guardar un token en la VM.

MS3 corre en **modo standalone**: sus dependencias (MS1, MS2, MS4, MS5) están simuladas, con los datos de ejemplo sembrados al arrancar.

## Puesta en marcha (una sola vez)

### 1. Crear la VM
Cualquier proveedor sirve (Azure, AWS, GCP, Oracle Cloud, DigitalOcean). Mínimo recomendado:
- Ubuntu Server 22.04 o 24.04, 2 vCPU, **2 GB de RAM** (4 GB va más holgado), 20 GB de disco.
- IP pública.
- Reglas de entrada en el firewall del proveedor: **TCP 22** (SSH) y **TCP 8080** (API de MS3).

### 2. Generar la clave de GitHub Actions
En tu PC (PowerShell o Git Bash):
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
Entre comillas va la única línea de `ms3-deploy.pub`.
Al final imprime la huella del servidor (línea que empieza con la IP), útil para el secreto opcional `SSH_KNOWN_HOSTS`.

### 4. Cargar los secretos en GitHub
Repositorio → **Settings → Secrets and variables → Actions → New repository secret**:

| Secreto | Valor |
|---|---|
| `SSH_HOST` | IP pública de la VM |
| `SSH_USER` | `deploy` |
| `SSH_PRIVATE_KEY` | Contenido completo de `ms3-deploy` (incluye las líneas `BEGIN` y `END`) |
| `SSH_PORT` | Opcional; `22` por defecto |
| `SSH_KNOWN_HOSTS` | Opcional; la línea que imprimió `setup-server.sh`. Sin él, el job confía en la huella que lee al conectarse |

### 5. Primer despliegue
**Actions → CD → Run workflow** sobre `main`. Al terminar, el resumen del run muestra la URL, y el entorno **production** enlaza a `http://<IP>:8080/swagger`.

## Uso diario
Cualquier merge o push a `main`: CI → CD → VM actualizada, sin pasos manuales. Cada despliegue usa la imagen del commit exacto (`sha-xxxxxxx`), así que se puede volver a una versión anterior en la VM con:
```bash
/opt/ms3/deploy.sh sha-<commit-anterior>
```

## Verificar en la VM
```bash
cd /opt/ms3
cat .current-tag
docker compose -f docker-compose.prod.yml ps
docker compose -f docker-compose.prod.yml logs --tail 50 api
```
RabbitMQ solo escucha dentro de la VM. Para ver su consola desde tu PC: `ssh -L 15672:localhost:15672 deploy@<IP>` y abre `http://localhost:15672` (`guest` / `guest`).

## Si algo falla

| Síntoma en el job | Causa probable |
|---|---|
| `Falta el secreto SSH_…` | No se cargó el secreto en el repositorio |
| `Permission denied (publickey)` | La clave pública no está en la VM, o `SSH_USER` no es `deploy` |
| `ssh: connect … timed out` | El puerto 22 está cerrado en el firewall del proveedor |
| `denied` al hacer `pull` en la VM | El paquete de GHCR no está vinculado al repositorio. En GitHub → Packages → el paquete → *Package settings*, dar acceso de lectura a este repositorio |
| `deploy.sh` dice que la API no respondió | Revisar los logs que imprime. El script ya volvió a la versión anterior |
| `/health no responde desde fuera` | MS3 está arriba pero el puerto 8080 está cerrado en el firewall del proveedor |

## Guion del video (1–2 minutos)

1. **(10 s)** Repo en GitHub: mostrar `cd.yml` y `deploy/deploy.sh`. «Cada push a `main` que pasa el CI se despliega solo.»
2. **(15 s)** Navegador: `http://<IP>:8080/swagger` con la versión actual. En la terminal SSH de la VM: `cat /opt/ms3/.current-tag`.
3. **(15 s)** Hacer un cambio visible y pequeño (por ejemplo, el texto de un endpoint o de la descripción de Swagger), commit y push a `main`.
4. **(30 s)** Actions: el **CI** en verde y luego el **CD** con sus dos jobs; abrir el paso *Ejecutar deploy.sh en la VM* y mostrar el log (`pull`, `up -d`, `MS3 sha-… responde`).
5. **(15 s)** Refrescar Swagger: aparece el cambio. En la VM: `cat .current-tag` muestra el nuevo sha y `docker compose ps` los contenedores recién creados.
6. **(10 s)** Cierre: «Build en GitHub Actions, imagen en GHCR, despliegue por SSH con verificación de salud y rollback.»
