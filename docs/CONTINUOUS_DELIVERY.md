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

## Puesta en marcha en AWS (una sola vez)

La VM de producción está en **AWS EC2**. Los pasos van en orden; cada uno usa algo del anterior. El costo es de unos USD 0.03 por hora con la VM prendida (t3.small, disco y Elastic IP), menos de USD 1 por día.

Esta VM publica **solo MS3**, en modo standalone: es el ciclo CI/CD de este microservicio. Cada microservicio del proyecto tiene su propio ciclo y su propia VM.

### 1. Preparar la cuenta de AWS
1. **Créditos**: **Billing and Cost Management → Credits → Redeem credit**, si tienes un código promocional.
2. **Alerta de gasto**: **Billing and Cost Management → Budgets → Create budget** → plantilla **Monthly cost budget** de USD 5 (o **Zero spend budget**) con tu correo.
3. **Región**: arriba a la derecha, **US East (N. Virginia) us-east-1**. Todo lo que sigue se crea en esa región; si cambias de región, la VM "desaparece" de la lista.

### 2. Generar la clave de GitHub Actions
En tu PC (PowerShell):
```powershell
cd $HOME\.ssh
ssh-keygen -t ed25519 -C "github-actions-ms3" -f ms3-deploy -N '""'
```
Quedan dos archivos: `ms3-deploy` (privada, va a GitHub) y `ms3-deploy.pub` (pública, va a la VM). No subas ninguno al repositorio ni los pegues en un chat.

### 3. Crear la instancia EC2
**EC2 → Instances → Launch instances**:

| Campo | Valor |
|---|---|
| Name | `ms3-cd` |
| Application and OS Images | **Ubuntu** → **Ubuntu Server 24.04 LTS**, arquitectura **64-bit (x86)** |
| Instance type | **t3.small** (2 vCPU, 2 GB). La `t3.micro` de la capa gratuita tiene 1 GB y no alcanza para Postgres, RabbitMQ, la API y el worker |
| Key pair (login) | **Create new key pair** → nombre `ms3-admin`, tipo **ED25519**, formato **.pem**. Se descarga sola; guárdala. Es tu llave de administrador, distinta de la de GitHub Actions |
| Network settings | **Edit** → *Auto-assign public IP*: **Enable** → *Create security group* con nombre `ms3-cd-sg` y estas reglas de entrada (*Add security group rule*): |
| | **SSH**, TCP 22, origen `0.0.0.0/0` (GitHub Actions entra desde IPs que cambian; solo se entra con clave) |
| | **Custom TCP**, puerto **8080**, origen `0.0.0.0/0` (API y Swagger de MS3) |
| | **Custom TCP**, puerto **9999**, origen `0.0.0.0/0` (Dozzle, con usuario y contraseña) |
| Configure storage | **20 GiB**, tipo **gp3** |

**Launch instance** y espera a que *Instance state* diga **Running** y *Status check* **2/2 checks passed**.

### 4. Fijar la IP pública (Elastic IP)
La IP pública normal cambia cada vez que se apaga y prende la VM, y rompería el secreto `SSH_HOST`.
1. **EC2 → Network & Security → Elastic IPs → Allocate Elastic IP address → Allocate**.
2. Seleccionarla → **Actions → Associate Elastic IP address** → *Instance*: `ms3-cd` → **Associate**.

Esa dirección es la `<IP>` del resto de la guía.

### 5. Entrar a la VM
**EC2 → Instances → `ms3-cd` → Connect → EC2 Instance Connect → Connect**. Se abre una terminal en el navegador con el usuario `ubuntu`, que tiene `sudo`.

También se puede entrar desde la PC con la llave de administrador:
```powershell
ssh -i $HOME\Downloads\ms3-admin.pem ubuntu@<IP>
```

### 6. Preparar la VM
En la terminal de la VM, primero 2 GB de swap (dan margen a los 2 GB de RAM):
```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile && echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```
Después el script de preparación:
```bash
curl -fsSLO https://raw.githubusercontent.com/Nur-tricenter/ms3-contract-and-production/main/deploy/setup-server.sh
sudo bash setup-server.sh "ssh-ed25519 AAAA...resto-de-la-clave... github-actions-ms3"
```
Entre comillas va la única línea de `ms3-deploy.pub` (en la PC: `Get-Content $HOME\.ssh\ms3-deploy.pub`). El script instala Docker, crea el usuario `deploy` con esa clave, prepara `/opt/ms3` y al final imprime:
- la contraseña del usuario `admin` de Dozzle (queda guardada en `/opt/ms3/.dozzle-password`);
- la huella del servidor (línea que empieza con `<IP-PUBLICA>`), para el secreto `SSH_KNOWN_HOSTS`.

Comprobar desde la PC que la clave de GitHub Actions entra:
```powershell
ssh -i $HOME\.ssh\ms3-deploy deploy@<IP> "docker --version"
```
Si imprime la versión de Docker, la VM está lista.

### 7. Cargar los secretos en GitHub
Repositorio → **Settings → Secrets and variables → Actions → New repository secret** (hace falta rol Admin en el repositorio):

| Secreto | Valor |
|---|---|
| `SSH_HOST` | La Elastic IP |
| `SSH_USER` | `deploy` |
| `SSH_PRIVATE_KEY` | Contenido completo de `ms3-deploy`, con las líneas `BEGIN` y `END` (en la PC: `Get-Content $HOME\.ssh\ms3-deploy`) |
| `SSH_KNOWN_HOSTS` | La línea que imprimió `setup-server.sh`, cambiando `<IP-PUBLICA>` por la Elastic IP. Opcional: sin él, el job confía en la huella que lee al conectarse |
| `SSH_PORT` | Opcional; `22` por defecto |

### 8. Poner `develop` al día y proteger las ramas
Primero `develop` tiene que tener lo mismo que `main`, porque después ya no acepta push directo. Desde la PC, en la carpeta del repositorio:
```powershell
git fetch origin
git push origin origin/main:refs/heads/develop
```
Después, en GitHub: **Settings → Rules → Rulesets → New ruleset → New branch ruleset**:
- *Ruleset name*: `ramas-principales`; *Enforcement status*: **Active**.
- *Target branches*: **Add target → Include by pattern** → `main`, y otra vez → `develop`.
- Reglas: **Restrict deletions**, **Require a pull request before merging**, **Require status checks to pass** (*Add checks* → `Build, lint y pruebas` y `SonarCloud`) y **Block force pushes**.

Con esto nadie puede hacer push directo a esas ramas: todo entra por pull request, que es lo que dispara el CI.

### 9. Primer release
**Actions → Release → Run workflow** sobre `main` (o el merge de cualquier PR a `main`). Al terminar:
- `http://<IP>:8080/swagger` muestra la API de MS3;
- `http://<IP>:9999` abre Dozzle (usuario `admin`);
- el resumen del run muestra las URL, el estado de los contenedores y los últimos logs, y el entorno **production** enlaza a Swagger.

### 10. Dar acceso al equipo (opcional)
Para que el resto del grupo administre la misma cuenta de AWS sin compartir tu contraseña:
1. **IAM → Dashboard → AWS Account → Account Alias → Create** (por ejemplo `nurtricenter-g1`). La URL de ingreso queda `https://nurtricenter-g1.signin.aws.amazon.com/console`.
2. **IAM → User groups → Create group** `equipo-nurtricenter` con la política **AdministratorAccess**.
3. **IAM → Users → Create user**, uno por persona: **Provide user access to the AWS Management Console** → **I want to create an IAM user** → *Custom password* → **Users must create a new password at next sign-in** → agregar al grupo `equipo-nurtricenter`. Pasar la URL y la contraseña temporal por privado.
4. Para que vean costos y créditos: con la cuenta root, **Account → IAM user and role access to Billing information → Edit → Activate**.
5. Activar **MFA** en la cuenta root y pedir lo mismo a cada usuario.

Cada usuario entra a la VM con **EC2 Instance Connect** como en el paso 5. Con AdministratorAccess cualquiera puede crear recursos que consumen el crédito: acordar no crear nada fuera de `ms3-cd`.

### 11. Apagar y borrar al terminar
- **Pausar** (se puede retomar): **Instances → `ms3-cd` → Instance state → Stop instance**. Mientras está apagada solo se cobran el disco y la Elastic IP. Al prenderla (*Start instance*) MS3 vuelve solo y la IP es la misma.
- **Borrar todo** (después de grabar y entregar):
  1. **Instances → `ms3-cd` → Instance state → Terminate instance**.
  2. **Elastic IPs** → seleccionarla → **Actions → Release Elastic IP addresses**. Una Elastic IP sin liberar sigue cobrando.
  3. Opcional: **Security Groups** → borrar `ms3-cd-sg`; **Key Pairs** → borrar `ms3-admin`; en GitHub, borrar los secretos `SSH_*`.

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
| `ssh: connect … timed out` | La VM está apagada, o el puerto 22 no está abierto en el security group `ms3-cd-sg` (EC2 → Security Groups → Edit inbound rules) |
| `denied` al publicar o al hacer `pull` | El paquete de GHCR no está vinculado al repositorio. En GitHub → Packages → el paquete → *Package settings*, dar acceso de escritura/lectura a este repositorio |
| `deploy.sh` dice que la API no respondió | Revisar los logs que imprime. El script ya volvió a la versión anterior |
| `/health no responde desde fuera` | MS3 está arriba pero el puerto 8080 no está abierto en el security group `ms3-cd-sg` (EC2 → Security Groups → Edit inbound rules) |
| Dozzle no abre | El puerto 9999 no está abierto en el security group `ms3-cd-sg` (EC2 → Security Groups → Edit inbound rules) |

## Guion del video (1–2 minutos)

1. **(15 s)** Repo en GitHub: `.husky/pre-commit`, `ci.yml` y `cd.yml`. Hacer un commit pequeño y mostrar en la terminal cómo corren el formato y las pruebas unitarias.
2. **(20 s)** Abrir el PR: corre el **CI** (build y pruebas, SonarCloud con cobertura). Mostrar que `main` no acepta push directo.
3. **(30 s)** Merge: arranca **Release** con sus dos jobs. Abrir *Ejecutar deploy.sh en la VM* (`pull`, `up -d`, `MS3 sha-… responde`) y el resumen del run.
4. **(15 s)** Navegador: `http://<IP>:8080/swagger` con el cambio. En la VM: `cat /opt/ms3/.current-tag` muestra el nuevo sha.
5. **(15 s)** Dozzle en `http://<IP>:9999`: logs en vivo de la API y el worker, CPU y memoria.
6. **(5 s)** Cierre: «Hooks, CI con SonarCloud, release por SSH con Docker y monitoreo.»
