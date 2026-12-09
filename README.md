# Nurtricenter MS3 — Contracting & Production

## 1. Descripción del Microservicio

**MS3 — Contracting & Production** es el microservicio encargado de la contratación de planes alimenticios, la facturación/cobranza y la gestión de producción diaria y empaquetado dentro del ecosistema Nurtricenter.

### Propósito

Gestionar el ciclo completo desde que un paciente selecciona un plan hasta que su paquete de alimentos sale validado hacia logística.

### Funcionalidades

| Contexto | Funcionalidad | Endpoint |
|----------|--------------|----------|
| **Contratos** | Crear contrato entre paciente y plan | `POST /api/v1/contracts` |
| | Consultar contrato por ID | `GET /api/v1/contracts/{id}` |
| | Cancelar contrato activo | `PUT /api/v1/contracts/{id}/cancel` |
| **Facturación** | Cobrar plan contratado | `POST /api/v1/billing/charge-plan` |
| | Consultar factura | `GET /api/v1/billing/{invoiceNumber}` |
| | Cobrar control de seguimiento (sin plan) | `POST /api/v1/billing/charge-control` |
| **Producción** | Generar orden de producción diaria | `GET /api/v1/production/daily-order` |
| | Crear paquete de entrega | `POST /api/v1/production/packages` |
| | Registrar armado de paquete | `POST /api/v1/production/packages/assemble` |
| | Generar etiqueta de envío | `POST /api/v1/production/packages/label` |
| | Validar paquete (control de calidad) | `POST /api/v1/production/packages/validate` |
| | List the packages of a production order (gap X-17) | `GET /api/v1/production/orders/{id}/packages` |
| **Simulación** | Endpoints auxiliares para MS1/MS2/MS4/MS5 | `/api/v1/sim/*` |
| **Salud** | Health check | `GET /health` |

### Dependencias Inter-MS (Simuladas)

| Origen | Destino | Propósito | Endpoint Sim |
|--------|---------|-----------|-------------|
| MS3 | MS1 | Validar paciente y obtener nombre | `GET /api/v1/sim/patients/{id}` (platform: projection of the `paciente-published` event) |
| MS3 | MS2 | Validar plan y obtener costo | `GET /api/v1/sim/catalog/plans/{id}` |
| MS3 | MS2 | Obtener estructura de recetas (batch) | `POST /api/v1/sim/catalog/plans/structure` |
| MS3 | MS4 | Obtener calendarios activos (mañana) | `GET /api/v1/sim/calendars/active-tomorrow` (platform: projection of the `production-order-ready` event) |
| MS3 → | MS4 | Evento: crear calendario post-pago | `GET /api/v1/sim/outgoing/CreateSchedule` (platform: published as `contract-activated`) |
| MS3 → | MS5 | Evento: transferir paquetes validados | `GET /api/v1/sim/outgoing/TransferToLogistics` |

On the team platform MS3 makes no REST call to any service: everything goes over RabbitMQ.
It publishes `contract-activated` (MS4 creates the calendar) and `package-validated` (MS5), and
it projects locally MS2's plans and recipes, MS1's `paciente-published` and MS4's
`production-order-ready` (enabled with `Projections__Enabled=true`). The `sim` endpoints keep
serving in standalone mode.
Detalle en [docs/INTEGRACION_PLATAFORMA.md](docs/INTEGRACION_PLATAFORMA.md).

### Tecnologías

- .NET 8, FastEndpoints, MediatR, Entity Framework Core, PostgreSQL
- Arquitectura: Domain-Driven Design + Clean Architecture + CQRS

---

## 2. Diagrama de Clases del Dominio (MS3)

```mermaid
classDiagram
    %% ── CONTRACTING CONTEXT ──
    class Contract {
        <<Aggregate Root>>
        +Guid id
        +Guid patientId
        +Guid catalogPlanId
        +DateTime createdAt
        +ContractStatus status
        +Invoice? invoice
        +Create(patientId, planId) Contract
        +ProcessPayment(amount, invoiceNumber) Invoice
        +CancelContract(reason) void
    }

    class Invoice {
        <<Entity>>
        +Guid id
        +string invoiceNumber
        +decimal totalAmount
        +bool isPaid
        +MarkAsPaid() void
    }

    class ControlCharge {
        <<Aggregate Root>>
        +Guid id
        +Guid patientId
        +Guid controlPolicyId
        +decimal amount
        +DateTime chargedAt
        +string invoiceNumber
        +ProcessControlCharge(patientId, policyId, amount, invoiceNumber) ControlCharge
    }

    %% ── PRODUCTION CONTEXT ──
    class DailyProductionOrder {
        <<Aggregate Root>>
        +Guid id
        +DateTime productionDate
        +ProductionStatus status
        +IReadOnlyCollection~ProductionItem~ items
        +ConsolidateOrder(date, items) DailyProductionOrder
        +StartPreparation() void
        +MarkCompleted() void
    }

    class ProductionItem {
        <<Value Object>>
        +Guid recipeId
        +string recipeName
        +int totalQuantity
    }

    class Package {
        <<Aggregate Root>>
        +Guid id
        +Guid productionOrderId
        +Guid patientId
        +Guid catalogPlanId
        +PackageStatus status
        +Label? label
        +QualityValidation? validation
        +Create(productionOrderId, patientId, planId) Package
        +RegisterAssembly(staffId) void
        +GenerateLabel(patientName, address) void
        +ApproveQualityControl(supervisorId) void
    }

    class Label {
        <<Value Object>>
        +string trackingNumber
        +string patientName
        +string deliveryAddress
    }

    class QualityValidation {
        <<Value Object>>
        +DateTime validatedAt
        +string supervisorId
        +bool isApproved
        +Approve(supervisorId) QualityValidation
        +Reject(supervisorId) QualityValidation
    }

    %% ── ENUMERATIONS ──
    class ContractStatus {
        <<Enumeration>>
        PendingPayment
        Active
        Canceled
    }

    class ProductionStatus {
        <<Enumeration>>
        Consolidated
        InPreparation
        Completed
    }

    class PackageStatus {
        <<Enumeration>>
        Pending
        Assembled
        Labeled
        Validated
    }

    %% ── RELATIONSHIPS ──
    Contract "1" *-- "0..1" Invoice : owns
    Contract ..> ContractStatus : uses

    DailyProductionOrder "1" *-- "many" ProductionItem : contains
    DailyProductionOrder ..> ProductionStatus : uses

    Package "1" *-- "0..1" Label : possesses
    Package "1" *-- "0..1" QualityValidation : requires
    Package ..> PackageStatus : uses

    DailyProductionOrder "1" ..> "many" Package : originates
```

### Leyenda

| Color/Símbolo | Significado |
|--------------|-------------|
| `<<Aggregate Root>>` | Raíz de agregado — entrada única al cluster de objetos |
| `<<Entity>>` | Entidad con identidad propia |
| `<<Value Object>>` | Objeto sin identidad, comparado por valor |
| `<<Enumeration>>` | Tipo enumerado con estados fijos |
| `*--` | Composición (owned) |
| `..>` | Dependencia / uso |

### Estructura del Proyecto

```
ms3-contract-and-production/
├── Nurtricenter.MS3.Core/           # Capa de Dominio
│   ├── Aggregates/                   # Contract, ControlCharge, DailyProductionOrder, Package
│   ├── Entities/                     # Invoice
│   ├── ValueObjects/                 # ProductionItem, Label, QualityValidation
│   ├── Enums/                        # ContractStatus, ProductionStatus, PackageStatus
│   ├── DomainEvents/                 # ContractCreated, ContractActivated, ContractCanceled
│   ├── Common/                       # ValueObject base class
│   └── Simulations/                  # OutgoingIntegrationEvent
│
├── Nurtricenter.MS3.Application/    # Capa de Aplicación
│   ├── Commands/                     # CQRS Commands
│   ├── Handlers/                     # Command/Query Handlers (MediatR)
│   ├── Queries/                      # CQRS Queries
│   ├── Interfaces/                   # Repository + UnitOfWork interfaces
│   ├── Dtos/                         # Request/Response DTOs
│   └── Simulations/                  # ISimulationService + mock data
│
├── Nurtricenter.MS3.Infrastructure/ # Capa de Infraestructura
│   ├── Data/
│   │   ├── ApplicationDbContext.cs
│   │   ├── Configurations/           # EF Core IEntityTypeConfiguration
│   │   ├── Migrations/
│   │   └── DatabaseSeeder.cs
│   └── Repositories/                 # Implementaciones de repositorios + UnitOfWork
│
├── Nurtricenter.Api/                # Capa de Presentación
│   ├── Endpoints/                    # FastEndpoints por contexto
│   │   ├── Contracts/
│   │   ├── Billing/
│   │   ├── Production/
│   │   └── Simulations/
│   ├── Program.cs
│   └── appsettings.json
│
└── docs/
    └── HAPPY_PATH.md                 # Guía de flujo happy path
```

---

## 3. Calidad de código

| Pieza | Qué hace |
|---|---|
| SonarQube for IDE (SonarLint) | Extensión de Visual Studio que marca problemas mientras se edita. Se instala desde *Extensiones → Administrar extensiones*. |
| `SonarAnalyzer.CSharp` | Las mismas reglas de Sonar, pero en cada `dotnet build` (en `Directory.Build.props`). Salen como advertencias, no como errores. |
| `.editorconfig` | Estilo del repositorio. Los `.cs` se indentan con **tabs**; YAML, JSON, `.csproj` y Markdown siguen con espacios porque YAML no admite tabs. `EnforceCodeStyleInBuild` hace que el build reporte `IDE0055` si hay espacios. |
| Husky + lint-staged | Hooks de git versionados en `.husky/` (paquetes de pnpm en `package.json`). Se instalan solos en el primer `dotnet build` o a mano con `pnpm install`. Requiere Node 20 o superior y pnpm 9 o superior. |

Hooks:

- **pre-commit**, en dos pasos:
  1. lint-staged toma solo los `.cs` en stage y corre `dotnet format whitespace --verify-no-changes` sobre ellos (`lint-staged.config.js`). Si un archivo tiene espacios, el commit se rechaza; se corrige con `pnpm lint:fix` (o `dotnet format whitespace Nurtricenter.MS3.sln`).
  2. Las pruebas unitarias (`Nurtricenter.MS3.Tests`). Si alguna falla, el commit se rechaza. Las de integración y Pact quedan para el CI.

Para saltarlo en un caso puntual: `git commit --no-verify`.

La conversión de espacios a tabs está en un solo commit, registrado en `.git-blame-ignore-revs`. Para que `git blame` lo ignore: `git config blame.ignoreRevsFile .git-blame-ignore-revs`.

## 4. Continuous Integration

El pipeline está en [.github/workflows/ci.yml](.github/workflows/ci.yml) y corre cuando se abre o actualiza un pull request hacia `main` o `develop`, o cuando se pide un review. El push directo no lo dispara: esas ramas están protegidas y todo entra por PR.

| Job | Pasos |
|---|---|
| **Build, lint y pruebas** | `dotnet restore` → `dotnet format whitespace --verify-no-changes` → `dotnet build -c Release` → pruebas unitarias → integración → Pact consumer → Pact provider. Los `.trx` quedan como artefacto `test-results`. |
| **SonarCloud** | `dotnet sonarscanner begin` → `dotnet build` → pruebas unitarias e integración con cobertura OpenCover → `dotnet sonarscanner end`. |

Comandos equivalentes en local (o todo junto con `pnpm ci:local`):

```bash
dotnet restore Nurtricenter.MS3.sln
dotnet format whitespace Nurtricenter.MS3.sln --verify-no-changes
dotnet build Nurtricenter.MS3.sln -c Release --no-restore
dotnet test Nurtricenter.MS3.sln -c Release --no-build
```

### Configuración de SonarCloud (una sola vez)

1. En [sonarcloud.io](https://sonarcloud.io) entrar con GitHub, importar la organización `Nur-tricenter` y analizar el repositorio `ms3-contract-and-production`.
2. En el proyecto: *Administration → Analysis Method* → desactivar **Automatic Analysis** (el análisis lo hace el pipeline; con los dos activos el job falla).
3. *My Account → Security* → generar un token.
4. En GitHub: *Settings → Secrets and variables → Actions* → secreto `SONAR_TOKEN_TEST` con ese token.
5. Si la clave del proyecto o la organización no son las de por defecto (`Nur-tricenter_ms3-contract-and-production` / `nur-tricenter`), crear las variables `SONAR_PROJECT_KEY` y `SONAR_ORGANIZATION` en la misma pantalla (pestaña *Variables*).

### Uso de IA

La configuración se hizo con Claude Code. Las instrucciones que usa están versionadas:

- [CLAUDE.md](CLAUDE.md): contexto del repositorio y reglas de trabajo.
- [.claude/skills/continuous-integration/SKILL.md](.claude/skills/continuous-integration/SKILL.md): contrato de Husky, lint-staged, GitHub Actions y SonarCloud.
- [.claude/agents/ci-verifier.md](.claude/agents/ci-verifier.md): agente que revisa una ejecución del pipeline o un cambio a la configuración de CI.

## 5. Release (Continuous Delivery)

El pipeline está en [.github/workflows/cd.yml](.github/workflows/cd.yml) y corre en cada push a `main` (o a mano desde Actions). Tiene dos jobs:

1. **build**: compila la solución, corre todas las pruebas y publica las imágenes de la API y el worker en GHCR (`ghcr.io/nur-tricenter/ms3-contracting-api` y `-worker`, con el tag `sha-<commit>`).
2. **release**: copia los archivos de [deploy/](deploy/) a la VM y llama por SSH a `deploy.sh`, que baja las imágenes, relanza el stack con Docker Compose, verifica `/health` y vuelve a la versión anterior si falla. Al final deja en el resumen del run el estado de los contenedores, su consumo y los últimos logs.

El servidor de producción se monitorea con Dozzle (`http://<IP>:9999`): logs en vivo, CPU y memoria de cada contenedor.

Preparación de la VM, secretos, protección de ramas y guion del video: [docs/CONTINUOUS_DELIVERY.md](docs/CONTINUOUS_DELIVERY.md).
