# AgentsConfig

App nativa macOS (SwiftUI) para inspeccionar, editar y auditar las configuraciones
globales y de proyecto de Claude Code, Codex, Gemini CLI, Antigravity y OpenCode,
con inventario de solo lectura para Cursor, GitHub Copilot CLI, Windsurf / Devin
Desktop y Claude Desktop (ninguno es destino MCP; ver `docs/MCP-SCHEMAS.md`).

Este es el único archivo de instrucciones para trabajar en este repositorio.

## Build & run

```bash
xcodegen generate            # tras añadir/quitar archivos en Sources/ o Tests/
xcodebuild -project AgentsConfig.xcodeproj -scheme AgentsConfig \
  -configuration Debug -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile build
open ~/Library/Developer/Xcode/DerivedData/AgentsConfig-*/Build/Products/Debug/AgentsConfig.app
```

## Tests

```bash
xcodegen generate
xcodebuild -project AgentsConfig.xcodeproj -scheme AgentsConfig \
  -configuration Debug -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile test
```

El target `AgentsConfigTests` compila `Sources/` (sin el `@main`) dentro del
bundle de tests: la app nunca arranca, no escanea el home real ni pide
notificaciones. Cada test usa `TestEnvironment` (home temporal canonizado +
suite UserDefaults exclusiva + fixtures ficticios de Claude/Codex/Gemini/
OpenCode). Todas las suites cuelgan de `AgentsConfigTestSuite.serialized`: serializar
hermanas por separado no impide solapamientos durante `await`.
`ScanBenchmarkTests` (opt-in, home sintético grande) imprime `BENCH …` con
`TEST_RUNNER_AGENTSCONFIG_BENCH=1` delante del comando de tests; compilar con
`SWIFT_OPTIMIZATION_LEVEL=-O` para cifras comparables (`docs/VERIFICATION.md`).

Para correr la app contra un home alternativo (demos, screenshots) sin tocar
tus configs reales:

```bash
AGENTSCONFIG_HOME=/tmp/demo-home \
  .../Build/Products/Debug/AgentsConfig.app/Contents/MacOS/AgentsConfig
```

Límite: `AGENTSCONFIG_HOME` solo redirige rutas. Para UI aislada, usar
`scripts/run-demo.py --app /ruta/AgentsConfigUITestHost.app --wait`: añade una suite exclusiva
`AGENTSCONFIG_DEFAULTS_SUITE` y desactiva Notifier. No ejecutar fixtures MCP.
`scripts/verify-history-processes.py` verifica storage real entre 4 procesos.

## Arquitectura

- `Sources/Services/AgentRegistry.swift` y `AgentCatalog.swift` — catálogo
  declarativo de fuentes y detección. `AgentCatalog` amplía el catálogo base,
  separa Gemini CLI de Antigravity, añade adaptadores de inventario y fuentes
  administradas, y aplica las raíces seleccionadas en Ajustes.
  `AgentDefinition.localSources` declara las fuentes relativas a la raíz de un
  proyecto (`.claude/settings.json`, `.mcp.json`, `AGENTS.md`, etc.);
  `detectLocal(projectRoot:)` las resuelve en agentes sintéticos
  (`id: "<agentID>::<projectRoot>"`) reutilizando `resolveFiles`.
  También recorre los submódulos git del proyecto (`.gitmodules`, vía
  `submodulePaths`/`directSubmodulePaths`, acotado a 4 niveles/200 entradas
  como `skillTree`): cada submódulo con config propia se resuelve igual,
  con `absRoot = proyecto/submódulo` — el id ya sale único por ruta absoluta,
  sin lógica especial. `Agent.submodulePath` (relativo al proyecto) distingue
  a estos agentes en el sidebar. `SubmoduleDiscovery.swift` valida sintaxis,
  pertenencia canónica, aliases y ciclos sin ejecutar Git.
- `Sources/Services/OrcaIntegration.swift` — homes que Orca crea por cuenta
  (`~/Library/Application Support/orca/claude-profiles/<id>/home`,
  `codex-accounts/<id>/home`, `codex-runtime-home/home`) como agentes propios
  (`id: "<claude-code|codex>:orca:<cuenta|runtime>"`), derivados de las
  definiciones base antes de aplicar raíces personalizadas. Omite fuentes
  enlazadas fuera del home (skills/plugins/`AGENTS.md` de Orca apuntan a
  `~/.claude`/`~/.codex`), `auth.json` de Codex, MCP destino y fuentes locales.
  `equivalentPath` mapea cada archivo a su equivalente en `~/.claude`/`~/.codex`
  para docs, `settingsKind` y alcance usuario; `LayerNotes` lo excluye porque el
  resolver no modela esos homes. No infiere qué home usa una terminal.
  `UserDefaults["orcaIntegration"]` (Ajustes → Carpetas de configuración).
  `OrcaMirror.swift` (API pura, verificada contra Orca 1.4.246) modela qué hace
  Orca con cada archivo antes de cada lanzamiento: `relation(for:)`
  (`.mirroredCopy` sobrescrito desde el origen — `settings.json` más los hooks
  de estado de Orca, archivos sueltos compartidos, `AGENTS.md` copiado,
  `rules/_orca-global-*.rules` —; `.importStub` para el `CLAUDE.md` del perfil
  cuando la raíz es `~/.claude`; `.mergedState` para `.claude.json` y el
  `config.toml` de Codex; `.accountOwned` para el resto) y `sourcePath(for:)`
  sobre `AgentCatalog.root(for:)`. `resolveFiles` marca `readOnly` todo archivo
  no propio de la cuenta con una `note` estática. `syncStatus(for:)` compara
  copia y origen: sincronizado, pendiente (origen más reciente), difiere,
  origen ausente, no determinado o no aplicable. `settings.json` ignora los
  hooks que Orca reconoce como suyos (`agent-hooks/claude-hook.{sh,cmd,ps1}` o
  el lanzador nativo, también en `-EncodedCommand`); `.claude.json` compara
  solo claves compartidas; `config.toml` ignora `projects`, `hooks`,
  `features.daemon_auto_start` y MCP solo del home, y cualquier otra diferencia
  sin origen más reciente queda «no determinado» (Orca reescribe rutas y
  promueve claves usando una línea base que no se lee). El inspector muestra el
  estado y «Abrir origen» (`store.openFile`).
  - `OrcaMcp.swift` (Fase 2): `mcpOrigins` clasifica cada MCP de un home Orca
    (`.mirrored`, `.mirrorDiffers`, `.accountOnly`) contra la misma entrada del
    origen en el índice; en `.claude.json` un proyecto del origen sustituye el
    registro del perfil, y en Codex `.orca-config-settings-baseline.json`
    (`mcpServers`/`mcpServerRoot`) marca lo que Orca copió. El índice lee
    `projects.<ruta>.mcpServers` también de los perfiles Orca; el comparador
    agrupa los espejos con su origen y los excluye de divergencias.
    `promoteOrcaMcpServer` lleva un MCP solo-de-cuenta de usuario a
    `~/.claude.json`/`~/.codex/config.toml` por `McpReview` (los homes Orca
    siguen sin ser destino). `parseCodexBaseline` es puro y tolerante
    (versión desconocida → no reconocido) y `Linter` añade al `config.toml`
    del home avisos por clave en conflicto (sin valores) o baseline ilegible.
  - Contrato completo en `docs/ORCA.md`. `OrcaDetection.swift`: carpeta de datos
    (Ajustes `orcaDataPath` → `ORCA_USER_DATA_PATH` solo fuera de ejecuciones
    aisladas → predeterminada), cuenta Claude seleccionada (`selected-host`),
    hooks gestionados de Codex y correo asociado (`Agent.accountEmail`, solo para
    visualización: `oauthAccount.emailAddress` de `.claude.json` en Claude Code y
    solo el claim `email` del JWT `tokens.id_token` en `auth.json` para cuentas
    de Codex, sin listar ni retener `auth.json`). Sin huérfanos ni cuenta Codex
    seleccionada (exigen leer el almacén de ajustes de Orca). `OrcaLayerNotes.swift`: notas por clave
    desde `ConfigStore.layerNotes` (`layerContext` sigue en nil). `HookMap` marca
    cuenta y `OrcaHookRole` (gestionado/heredado/copia obsoleta/propio).
- `Sources/Services/ConfigStore.swift` — `@Observable` store: documentos,
  buffers de edición, cambios externos, historiales, índice MCP, guardado
  atómico con control de conflictos (base de edición explícita + verificación
  del estado real de disco + respaldo previo al reemplazo).
  `projectRoots`/`addProject`/`removeProject`/`pickAndAddProject` gestionan
  proyectos locales registrados (persistidos como `[String]` en
  `UserDefaults["projectRoots"]`, sin normalizar la ruta); `refresh()` los
  añade a `agents`/`definitions` junto a los globales. Sus servidores MCP
  aparecen en el comparador cross-agent en modo solo lectura: no son
  destino válido de copiar/añadir (`mcpDestinationPaths` no se hereda a
  las rutas locales). `skillExpansion` guarda, solo en sesión, qué grupos
  de skills (origen y dueño) están abiertos; `setSkillExpanded` reasigna el
  struct para que `@Observable` publique el cambio.
- `Sources/Models/SkillOrigin.swift` — clasificación pura de skills por
  origen (personal/proyecto/plugins/sistema) y dueño (carpeta o paquete),
  a partir de ruta + `readOnly` + raíz de proyecto opcional. La lista de
  archivos y Configuración → Skills usan la misma regla; los tests no
  necesitan home, watchers ni UI. Orden: plugins (`/plugins/`,
  `/extensions/`, `/.copilot/installed-plugins/`, con el paquete como dueño)
  → proyecto (bajo la raíz registrada, aunque sea
  `readOnly`) → personal (marcadores `/.agents|.claude|.codex|.gemini|
  .opencode|.cursor|.copilot/skills/`) → sistema (resto `readOnly`) →
  personal. Cursor y Copilot CLI son inventario `readOnly`, pero sus skills
  globales son del usuario: el marcador gana a `readOnly` (issue #10);
  Windsurf/Devin no tiene marcador y sigue en sistema. Un origen
  con un solo dueño se aplana en la vista. Las filas se ordenan por nombre
  de carpeta (`localizedStandardCompare`).
- `Sources/Services/FileWatcher.swift` — DispatchSource vnode por archivo/dir,
  debounce configurable, reconexión con backoff (150 ms → 15 s) tras
  rename/delete o fichero ausente; `onAttachedCount` reporta watchers reales.
  Solo vigila **archivos** (y directorios fuente aún inexistentes). Presupuesto
  de fds (`maxSources`, ¾ del `RLIMIT_NOFILE` blando que la app sube a 10 240
  al arrancar), en el orden dado; agotar fds aborta `NSApplication.init`.
- `Sources/Services/TreeWatcher.swift` — un único stream FSEvents para los
  árboles (carpetas de proyecto, skills/plugins) sobre `minimalRoots`.
  `ConfigStore.handleTreeEvents` solo reacciona a cambios estructurales:
  carpeta nueva no excluida (`DiscoveryTree.projectSkipNames`) o marcador de
  config (`projectMarkerNames`: primeros componentes de `localSources` +
  `.gitmodules`) → `scheduleRefresh()`; entradas en un dir fuente → rescan
  del agente, salvo que el nombre no case con el glob de ninguna de sus
  fuentes ni con un archivo declarado en esa carpeta (`sourceDirectoryGlobs`;
  skills y fuentes recursivas = "*"): así los temporales que los clientes
  escriben en `~/.codex` no re-escanean. Editar
  código, builds y `node_modules` no re-escanean. `rescan(agentID:)` es
  síncrono, comparte una caché de `DiscoveryTree` y solo recalcula las
  carpetas vigiladas de ese agente (`agentWatchDirectories`).
- Escaneo: `refresh()` = `apply(scan(input))`. `scan` es `nonisolated` (detección,
  proyectos, watch plan, lectura+parse+hash+historial de precargas, MCP
  volátil); `apply` solo muta estado en MainActor. `refresh()` sigue síncrono
  (tests/modelo); UI, arranque (`ConfigStore(backgroundScan: true)`) y
  eventos usan `scheduleRefresh()` (coalesce + descarte por generación;
  `waitForRefresh()` para tests). Añadir proyecto es síncrono a propósito.
  `scheduleRefresh` lanza la primera pasada al instante (si esperara al
  MainActor, el layout inicial la retrasaba ~300 ms). `scan` lee el catálogo
  una vez por pasada y paraleliza con `ConfigStore.parallelMap` (agentes
  globales, proyectos, carpetas de submódulos, lectura+parseo+hash, lint);
  `parallelMap` re-enlaza la caché de `DiscoveryTree`, que como task-local no
  pasa a los hilos de `concurrentPerform`. También lintea todos los documentos
  (`ScanResult.lint`), lee los historiales con `SnapshotStore.loadHistories`
  bajo un solo root lock y graba las baselines de archivos nuevos con
  `recordBaselines` (lotes de 32, solo si el índice sigue vacío) con la misma
  regla que `keepsHistory`. `apply` y `rescan` reutilizan `lintMemo` mientras
  coincidan hash, reglas silenciadas e idioma; un lint que consultó el disco
  (`Linter.dependsOnDisk`: destinos de hooks, `~/.orca`, baseline de Orca)
  solo se reutiliza al publicar el escaneo que lo calculó. La auditoría de permisos del
  historial corre después del primer escaneo (sostiene el root lock).
  `DiscoveryTree` usa `readdir`/`d_type`, rutas `String` nativas (no
  `NSString`: forzaba copias en cada comparación), orden por bytes y caché
  por pasada (`withCache`). Tiempos: `log stream --info --predicate
  'subsystem == "com.tavodev.agentsconfig"'` o Points of Interest.
- `Sources/Services/Parsers.swift` — JSON/JSONC via JSONSerialization,
  TOML via TOMLKit (`TOMLTable.convert(to: .json)` → árbol Foundation).
- `Sources/Services/TOMLScalarEditor.swift` — edición de escalares TOML
  existentes por rangos UTF-8, tipos nativos y validación del árbol completo.
  Conserva todo byte ajeno al token editado; strings, booleanos, Int64 y floats
  finitos. Arrays, tablas inline, fechas, no finitos y claves nuevas usan Fuente.
  `TOMLScalarEditingView` muestra hasta 200 controles, máscara también por valor,
  base de texto comprobada y Aplicar al buffer; guardado siempre con review.
- `Sources/Models/WorkspaceAnalysis.swift` y `KnowledgeAnalysis.swift` — contexto,
  fuentes observadas, procedencia y estados del análisis.
  `ConfigurationResolver.swift` selecciona capas por agente, proyecto, CWD,
  perfil, versión y confianza; `SettingMerger.swift` combina key-paths y conserva
  contribuciones sustituidas, mezcladas, restringidas o excluidas. Las reglas no
  cubiertas quedan sin resolver. El análisis describe archivos observados;
  CLI, entorno de otra terminal, políticas remotas y activación de sesión no
  se infieren. Los controles de versión/confianza no modifican clientes.
- `docs/PRECEDENCE.md` — precedencia y reglas de combinación por agente con
  enlaces oficiales, distinguiendo lo que el resolver modela de lo que no
  observa (CLI, entorno, políticas remotas/MDM, sesión). Actualizarlo junto con
  `ConfigurationResolver`/`SettingMerger`/`KnowledgeInspector`.
- `Sources/Services/KnowledgeInspector.swift` y `Frontmatter.swift` — cadenas
  de instrucciones, overrides, imports acotados, YAML, skills compartidas,
  recursos y colisiones. Una fuente candidata no certifica carga en una sesión.
  Previews de solo lectura y redactadas; recursos y scripts nunca se ejecutan.
  Límites: frontmatter de 64 KiB, previews de 20 000 caracteres, 100 instrucciones
  e imports a 4 saltos en Claude Code (5 niveles en Gemini CLI, Copilot CLI y
  Antigravity). Claude Code lee `AGENTS.md` según "Project instructions"
  (`claudeInstructionFiles`). Su `CLAUDE.md` gestionado se lista antes de usuario
  y proyecto, también bajo `managed-only`, y no admite `claudeMdExcludes`;
  `AppPaths.systemPath` lo redirige a fixtures en aislamiento. `claudeMd` inline
  se obtiene del árbol de fuentes Managed observadas del mismo contexto, con
  ruta real y `keyPath`; nunca se lee el JSON como Markdown ni se expanden
  imports inline sin regla documentada. Coexistencia con el archivo gestionado
  queda Conditional (también sus imports) y composición ambigua Unresolved.
  La clasificación de plugins reutiliza `SkillGrouping.isPlugin`, como el
  índice MCP; los plugins no participan en precedencia mientras su activación
  no esté verificada. Los globs no
  soportados quedan condicionados.
- `Sources/Models/Divergence.swift` — `DivergenceDetector` (puro) compara
  instrucciones raíz por familia (normaliza espacios; un archivo solo de
  `@imports` a otro miembro cuenta como alineado), skills escribibles por
  nombre de carpeta (ausentes o con contenido distinto) y definiciones MCP por
  familia ignorando `clientOptions:*`. El igualado reutiliza `McpReview`
  (`title`, `createsFile`): `alignText` modifica solo el buffer tras revisión;
  `copySkill` crea un SKILL.md nuevo con `AtomicWriter.createNew` (enlace duro,
  nunca sobrescribe) y rechaza paquetes con recursos. MCP usa `copyMcpServer`.
- `Sources/Models/ContextBudget.swift` — presupuesto de contexto puro a partir
  de `KnowledgeAnalysis` (bytes incluidos de instrucciones e imports;
  nombre+descripción de skills) y de `McpComparison.sources` (solo recuento de
  servidores). Estimación bytes ÷ 4 rotulada como aproximada; umbral en
  `AppSettings.contextBudgetThreshold`. Pestaña Análisis → Contexto.
- `Sources/Models/HookMap.swift` — mapa de hooks por evento × matcher que
  combina capas (gestionada, usuario, proyecto, local) y agentes; marca
  huérfanos con `Linter.referencedPaths`. El orden listado es de lectura, no
  de ejecución. Se muestra en Análisis → Hooks (`HookMapView`).
- `Sources/Services/McpComparison.swift` — alcance/perfil, fuentes sustituidas,
  deshabilitadas y ambiguas, y diff semántico con argumentos ordenados y secretos
  redactados. No comprueba conectividad ni autenticación.
  `ConfigStore.comparedMcpSources` se memoiza por revisión de `mcpIndex` y
  filtros; `mcpMatrixSummary` (entradas por nombre, estados por familia y
  divergencias) y `divergences(projectRoot:)` se memoizan por
  `workspaceRevision`, que sube con cualquier cambio de `agents`, `documents`,
  `mcpIndex` u `orcaMcpOrigins`: las vistas los leen en cada render. `AgentRegistry.definitions` reconstruye
  el catálogo (con E/S de Orca) en cada acceso: no leerlo en bucles ni por fila.
- `Sources/Services/McpStaticCheck.swift` — comprobación estática por
  servidor MCP (comando en PATH/ejecutable, `${VAR}`, env vacías, `cwd`,
  rutas de args, `${file:}`, URL) sin lanzar procesos MCP. `ConfigStore`
  cachea por entrada; `mcpCheckEnvironment` es inyectable en tests. La
  lectura opcional de la shell de login (`AppSettings.mcpLoginShellEnvironment`)
  nunca corre en ejecuciones aisladas ni con `AppPaths.overrideHome`.
- `Sources/Services/SetupBundle.swift` — export del setup a carpeta nueva
  (`manifest.json` + `files/global|projects/<nombre>/…`, 0600) con
  `Secrets.maskText`; sin archivos `readOnly`, de sistema, >2 MB ni (por
  defecto) `volatile`/`excludeFromHistory`. Import: rutas del manifiesto no
  confiables (sin `/` inicial ni `..`), proyectos por nombre de carpeta único,
  `restoringRedactions` recupera el valor local o lo omite. Cada archivo pasa por
  `McpReview` (`stageReplacement`/`stageCreation`); la UI está en Diagnóstico.
- `Sources/Services/DiagnosticReportBuilder.swift` — informes JSON/Markdown sobre
  una instantánea revisada y fija. Por defecto anonimiza rutas y omite valores y
  detalles libres; valores opcionales también redactados. `WorkspaceAnalysisView`
  integra estos análisis; `DiagnosticsView` presenta diagnóstico y exportación.
  La búsqueda opera sobre documentos cargados y redactados: 2 MB/archivo,
  100 resultados y cancelación entre archivos.
- `Sources/Services/DiffEngine.swift` — diff semántico por key-path;
  fallback a diff de líneas; los valores bajo claves secretas se emiten
  enmascarados en todos los consumidores.
- `Sources/Services/SnapshotStore.swift` — historial en
  `~/Library/Application Support/AgentsConfig/History/<sha256(path)>/`
  (`index.json` formato 2 + `objects/<sha256(content)>` content-addressed,
  lock de índice `.index.lock`, migración perezosa no destructiva de
  directorios legado `a__b`). Dirs `0700`, archivos `0600`.
- `HistoryEncryption.swift` / `HistoryKeychain.swift` — cifrado opcional del
  historial completo (AES-256-GCM por archivo, HMAC de modo con HKDF), clave en
  Keychain separada por bundle. Modo en `.encryption.json`, no en preferencias;
  lock estable `.History.history.lock` junto a History antes de cada lock de
  índice. Conversión reversible y reanudable fuera de MainActor; fases parciales
  bloquean escrituras. Recupera temporales exactos AtomicWriter no publicados.
  Claves/HMAC se verifican siempre; preflight de representación cacheado por
  identidad/timestamps de raíz y marcador. Alteraciones manuales en otros nodos
  se detectan al acceder, no mediante vigilancia global inmediata. Clientes
  antiguos no deben coexistir contra ese historial. Pruebas con proveedor de
  claves inyectado; Keychain real se rechaza con home alternativo o XCTest.
- `scripts/export-legacy-history.py` — exportación explícita de historial a
  carpeta NUEVA compatible con el lector legado; origen solo lectura, locks,
  no symlinks ni sobrescrituras, hashes validados y colisiones rechazadas.
  Respaldos `.migrated` aparte. Cifrado/transición requiere descifrar/reanudar
  en la app antes. Uso y límites en `docs/HISTORY-RECOVERY.md`.
- `Sources/Services/AtomicWriter.swift` — escritura atómica con preservación
  de permisos POSIX, escritura a través de symlinks, temporales `0600`
  exclusivos limpiados en éxito y en fallo.
- `Sources/Services/Linter.swift` — issues (hooks huérfanos, parse errors) y
  bloques gestionados por terceros (orca-managed, hooks.state, etc.). Además,
  auditoría de seguridad (`LintRule`): permisos Bash/`permission.bash`
  sin acotar (`Bash`, `Bash(*)`, `Bash(:*)`, `permission.bash: allow` o `"*":
  allow`); modos que saltan la aprobación (`bypassPermissions`,
  `approval_policy = "never"` / `sandbox_mode = "danger-full-access"` —
  también dentro de `profiles.*` —, `permission: allow`, `autoAccept`);
  servidores MCP (`mcpServers`/`mcp_servers`/`mcp`) lanzados con `npx`/`uvx`
  sin versión fija (incluye `@latest`); hooks que descargan y ejecutan en un
  paso (`curl … | sh`, comando enmascarado y truncado en el mensaje) o apuntan
  fuera del repo/home de config (solo `hooks`, no comandos MCP); secretos
  literales en claves que `Secrets.isSecretKey` marca (excepto referencias
  `${VAR}`/`env://…` y la clave `apiKeyHelper`, que no es un secreto). Cada
  regla lleva un `FileIssue.ruleID` (`LintRule`) silenciable por archivo vía
  `ConfigStore.setLintRuleMuted` (persistido en `UserDefaults["mutedLintRules"]`,
  igual que `excludedHistoryPaths`); los diagnósticos base (parse errors,
  claves sin catalogar, tipos) no tienen `ruleID` y no son silenciables.
  `Linter` no está aislado al MainActor (el escaneo lo ejecuta en paralelo):
  regex precompiladas y prefiltros por bytes (`containsBytes`; el
  `String.contains` de la stdlib compara `Character`s y dominaba el lint).
  `L(...)` funciona en cualquier hilo: en el principal lee `Loc.shared.lang`
  (observable); fuera, el espejo `Loc.backgroundLanguage`.
- `Sources/Services/DocsCatalog.swift` — doc por archivo (ⓘ junto al nombre)
  y por clave (ⓘ junto a cada fila en "Todas las claves"/tarjetas). Ambas
  búsquedas emparejan por **sufijo relativo** (`pathSuffixDocs`/
  `keySources`), no por ruta absoluta exacta: así una copia local de
  proyecto (`.codex/config.toml`, `.claude/settings.json`, etc.) obtiene la
  misma documentación que la global sin duplicar entradas. Las claves de
  Claude Code y Codex salen de las referencias oficiales
  (`settings-reference`, `config-reference`) en
  `scripts/docs-reference/{claude,codex}.json` (EN + ES); tras editarlas,
  `python3 scripts/generate-docs-reference.py` regenera
  `DocsCatalogReference.swift`. Orden: referencia exacta (conserva valores y
  default curados) → curada exacta o con `<placeholder>` → patrón `<id>` de
  la referencia → curada por último segmento. Toda clave enlaza a su
  documentación (ancla por clave en Claude; el ancla del padre documentado
  para subcampos). Cada entrada generada trae `SettingSpec`
  (`Sources/Services/SettingSpec.swift`: tipo, opciones, si admite valores
  propios, default, alcances, tema, obsoleta, rango);
  `scripts/refresh-docs-reference.py` la actualiza desde las fuentes
  oficiales sin perder el español y lista las claves que faltan traducir.
  `DocsCatalog.settingsCatalog(filePath:)` filtra por alcance del archivo
  (usuario/proyecto/local) para la hoja **Agregar ajuste**
  (`Sources/Views/SettingEditingViews.swift`). En TOML,
  `TOMLScalarEditor.inserting`/`removing`/`replacingStringList` editan el
  texto y validan re-parseando: el árbol resultante debe diferir solo en esa
  clave. Gemini y OpenCode salen de sus JSON Schema (`from_schema` en el
  script; los mapas usan el segmento `<name>`). Los subcampos curados con
  `spec:` (statusLine, voice, autoMode, modelSettings) entran al catálogo con
  el alcance de su clave padre. `ConfigStore.layerNotes(for:)`
  (`LayerNotes.swift`) reutiliza `ConfigurationResolver` para avisar, por
  clave, cuando otra capa la sustituye, excluye o restringe; llega a las
  filas por el entorno `\.layerNotes`.
- `Sources/Views/` — navegación nativa por destino: tres columnas para
  archivos/Actividad y dos para Ajustes/MCP. En ventanas menores de 1180 pt
  la navegación de archivos inicia con sidebar oculta y permite recuperarla.
  `WorkspaceStyle.swift` presenta inspectores como panel con espacio suficiente
  o como sheet compacto; nunca reduce el editor para forzar cuatro columnas.
  Las revisiones raíz esperan al `onDismiss` del inspector compacto antes de
  presentarse; no se cancelan ni se sustituyen sus datos pendientes.
  El Sidebar conserva Global/Proyectos y menús nativos de proyecto y
  alcance, persistidos en `AppSettings.defaults`. La identidad del editor se
  obtiene del propietario del archivo, no del filtro del sidebar. Modos en
  fila separada; metadatos completos en inspector; guardado mediante revisión.
  `StructuredView.GenericInspector` excluye las claves cubiertas por tarjetas;
  `NodeRow` muestra ayuda legible y controles con nombres accesibles.
  `McpMatrixView` compara familias de agentes en una tabla amplia y abre
  fuentes concretas en detalle opcional. Historial usa selector de versión
  compacto o lista lateral según el ancho disponible.
  `MarkdownPreview` parsea bloques `PresentationIntent` completos y distingue
  archivos ausentes de archivos vacíos. `MarkdownTableWidening` ensancha
  encabezado y delimitador de las tablas GFM con celdas sobrantes (columnas
  con encabezado vacío); la versión ensanchada solo se usa si todo lo que
  no es tabla parsea idéntico. La continuación perezosa de listas es CommonMark.
  Las skills de la lista de archivos y de Configuración → Skills se agrupan
  por origen y, si hay más de un dueño, por carpeta o paquete; la fila de
  skill no repite el path largo (el dueño ya lo nombra).
- `Sources/Models/SidebarGrouping.swift` — agrupación pura de agentes globales en el
  sidebar (producto con cuentas Orca anidadas, tipo o lista), orden de arrastre y
  ocultos. Persistencia en `AppSettings.defaults` (`sidebarGrouping`,
  `sidebarAgentOrder`, `sidebarHiddenAgents`, `sidebarCollapsedAgents`; listas
  separadas por saltos de línea). Ocultar solo afecta al sidebar, no al escaneo.
- `Sources/Views/SettingsView.swift` — `AppSettingsView`, en archivo propio
  (no en `AgentsConfigApp.swift`) porque el target de tests excluye ese
  archivo por el `@main`; se reusa tal cual desde la escena `Settings`
  nativa (Cmd+,, con ventana de 620 × 620 pt) y como destino de
  sidebar (`ConfigStore.settingsID`, sin frame fijo — se adapta al panel).
- `Sources/Services/Notifier.swift` — notificaciones macOS de cambios
  externos con app en background; click → selecciona el archivo.
  Inyectable (`ConfigStore(notifier:)`).
- `Sources/Services/Secrets.swift` — detección/enmascaramiento de
  apiKeys/tokens: una sola lista de tokens alimenta `isSecretKey`,
  `maskText` (JSON/TOML/shell) y `maskLine` (diffs por líneas).
  `isSecretKey`/`isSensitive`/`displayText`/`maskLine` son `nonisolated`.
- `Sources/Services/AppSettings.swift` — preferencias (UserDefaults) usadas
  por watcher/snapshots/notifier; `AppSettings.defaults` es el seam de tests.
- `Sources/Services/AppUpdates.swift` — actualización automática con Sparkle 2
  (issue #7). `UpdaterPolicy.shouldStart` (pura, con tests) solo acepta el
  bundle id de Release `com.tavodev.agentsconfig`, sin `AGENTSCONFIG_HOME`,
  `AGENTSCONFIG_DEFAULTS_SUITE` ni variables de XCTest (cada una basta para
  bloquear) y con `SUFeedURL` https + `SUPublicEDKey`. `AppUpdater`
  (`@Observable`) expone toggles y «Buscar actualizaciones…» sobre el protocolo
  `UpdaterBackend`; la única implementación con `import Sparkle`
  (`SparkleUpdaterBackend`, que crea el `SPUStandardUpdaterController`) vive en
  `AgentsConfigApp.swift`, así que el target de tests no enlaza Sparkle. El host
  de UI lo enlaza (compila ese archivo) pero nunca lo arranca. Sin updater,
  `AppSettingsView` (Ajustes → Actualizaciones) lo explica y el menú no muestra
  el ítem. Configuración en `project.yml` → `Info.plist` (`SUFeedURL` =
  `releases/latest/download/appcast.xml`, clave pública EdDSA, chequeo diario,
  descarga e instalación automáticas, `SUVerifyUpdateBeforeExtraction`,
  `SURequireSignedFeed`). Appcast: `scripts/make-appcast.py` y
  `docs/RELEASING.md`.

## Convenciones

- Debug usa bundle id `com.tavodev.agentsconfig.debug`; Release usa
  `com.tavodev.agentsconfig`. No deben compartir permisos TCC ni UserDefaults.
- Red: la app no hace peticiones salvo Sparkle (appcast diario en GitHub
  Releases y descarga de la actualización), solo en el build distribuido y
  desactivable en Ajustes. No añadir otras peticiones sin actualizar la sección
  de privacidad del README y `SECURITY.md`. Sparkle está fijado con
  `exactVersion`; subirlo es una decisión revisada. La clave privada EdDSA vive
  solo en el llavero del propietario: nunca en el repo, en archivos ni en logs.

- Toda resolución de `~` y de Application Support pasa por
  `AppPaths` (Models.swift); `AGENTSCONFIG_HOME` los redirige.
- `volatile: true` en un `ConfigSource` = se vigila en vivo pero sin historial
  ni badges (para `~/.claude.json` y otros archivos de estado ruidosos).
- `excludeFromHistory: true` = nunca se hace snapshot (ficheros con secretos).
- Escritura estructurada genérica para JSON/JSONC. TOML permite parches de
  escalares existentes mediante `TOMLScalarEditor`, nunca serialización JSON
  del documento; los demás tipos y claves nuevas usan Fuente.
  Alta/copia MCP hacia Codex modifica el árbol TOML nativo y conserva
  tipos ajenos a MCP. Normaliza comentarios/formato, con revisión explícita
  de diff antes de modificar el buffer y guardado posterior por el usuario.
- Guardado atómico preservando permisos POSIX originales; symlinks escriben
  a su destino; enlaces colgantes/ciclos se rechazan; nuevos nacen en `0600`.
  La comprobación previa + rename no es CAS: cambios externos posteriores al
  respaldo pueden perderse y no quedan recuperados por dicho respaldo.
- `McpAdapter.swift` comparte esquemas entre alta/copia; destinos explícitos en
  el catálogo y contrato en `docs/MCP-SCHEMAS.md`. No se asumen
  equivalencias de auth/timeouts/opciones desconocidas. Review invalidado si
  cambia buffer o disco; arguments son lista, nunca split por espacios.
- Hasta 2 MB: inspección estructurada. Entre 2 y 16 MB: `LargeFileWorker`
  lee/valida/guarda fuera de MainActor; `LargeSourceEditor` pagina Fuente sin
  cortar caracteres. Deshacer/Buscar por página; límite de pegado visible.
  Fuera del índice MCP, diff detallado omitido con aviso. Más de 16 MB se rechaza.
  Diff de líneas máximo
  2,000 por lado; salida semántica máxima 500. Skills hasta 8 niveles/1,000
  directorios, sin symlinks de directorio ni `.git`.
- Diffs siempre redactados; vistas reactivas a máscara, reveal reinicia al
  cambiar de archivo. Source editable advierte que contiene valores reales.
- Un archivo declarado que no existe en disco o está vacío nunca se muestra
  como una tarjeta en blanco sin explicación: `StructuredView`/`MarkdownPreview`
  distinguen "no existe todavía" de "vacío" y muestran una etiqueta acorde.
- `historyEnabled` desactiva nuevos snapshots/respaldos sin purgar existentes.
  HistoryView permite exclusión por archivo y eliminación confirmada de versiones;
  ID set revisado bajo lock, publicación antes de GC, errores de limpieza reintentables.
  La purga global es una acción aparte (Ajustes → Privacidad, junto al toggle):
  `SnapshotStore.purgeSummary`/`purgeAll` y `ConfigStore.requestHistoryPurge`/
  `confirmHistoryPurge`/`retryHistoryPurge`. Borra todo bajo `History/` (formato 2,
  legado `a__b`, `*.migrated`, restos) sin seguir symlinks (se desenlazan; una raíz
  `History` que sea symlink se rechaza). Cada dir formato 2 se vacía bajo su
  `.index.lock` y el lock se desenlaza al final aún tomado; `withIndexLock` usa
  `O_NOFOLLOW` y comprueba tras el `flock` que el inodo sigue en la ruta (si no,
  los escritores recrean y reintentan; los lectores ven historial vacío). Se
  bloquea con guardados en curso, vacía `histories`, `historyErrors`,
  `historyRemovalErrors` y la actividad, y los fallos quedan en
  `historyPurgeError` con Reintentar. El cifrado es opt-in en Ajustes → Privacidad:
  incluye índices, blobs y backups legados, sin ocultar nombres de carpeta.
  La purga conserva el modo y la clave; metadata dañada queda intacta y bloquea
  nuevas escrituras, aunque se haya eliminado todo el contenido. No recupera
  claves ni repara ciphertext. Ver `docs/HISTORY-ENCRYPTION.md`.
- Guardados UI usan `requestSave` + review/confirmación (incluye Retry/Keep mine).
  `save(path:)` es primitiva para tests del modelo, no para controles UI.
  Restauración también muestra diff y fija el contenido/estado revisado.
  Guardado conserva al menos 2 versiones durante la operación; restore con
  draft conserva 3, después aplica retención configurada.
- `selfWriteHashes` distingue escrituras propias de cambios externos.
- Restaurar/revertir pasa siempre por `pendingRestore` + confirmación única
  en `ContentView`; un buffer sucio se archiva en el historial antes de
  descartarse; si falla el archivo se aborta, y si el historial está
  deshabilitado/excluido se bloquea la restauración de buffers dirty.
- Errores de guardado en `saveErrors[path]` (visibles con Retry/Dismiss en
  el footer, independientes del flag dirty); errores de historial en
  `historyErrors[path]` (nunca se sobrescribe un índice corrupto).
- Al salir con buffers dirty, `AppDelegate.applicationShouldTerminate`
  pide confirmación: los edits sin guardar no persisten en disco.

## Tracking de trabajo: GitHub Issues

La fuente de verdad de pendientes, decisiones y limitaciones es **GitHub Issues**
de `tavodev/agentsconfig`. En las sesiones del mantenedor, usar `gh` con la
cuenta `tavodev` (`gh auth status`; si no es la activa:
`gh auth switch -u tavodev`). Los contribuidores externos usan su propia cuenta;
no deben intentar acceder a credenciales del mantenedor.

- **Al empezar:** `gh issue list -R tavodev/agentsconfig` y leer el issue que se
  vaya a trabajar. Usar su estado actual y la documentación vigente del repo.
- **Levantar issue nuevo** (sin pedir permiso) cuando aparezca un bug, una
  limitación, una deuda o una decisión pendiente que no se resuelva en la tarea
  actual. Antes, buscar duplicados: `gh issue list -R tavodev/agentsconfig --search "<términos>" --state all`.
  Etiquetas:
  - `bug`: comportamiento incorrecto reproducible.
  - `enhancement`: mejora o función nueva.
  - `known-limitation`: límite deliberado o de una dependencia, documentado.
  - `release`: publicación, firma, distribución y decisiones del propietario.
  - `chore`: mantenimiento del repo.
- **Contenido:** en español; problema, reproducción o evidencia con rutas del
  repo, y criterio de cierre (checklist). Nunca pegar configuraciones reales,
  credenciales, historial ni rutas personales fuera del repo; usar datos ficticios.
  Referenciar archivos del repo con rutas relativas, sin la ruta absoluta del
  checkout ni identificadores de sesiones locales. Los archivos de estado local
  de los agentes deben quedar excluidos del control de versiones.
- **Durante el trabajo:** comentar en el issue los hallazgos relevantes y la
  evidencia (tests ejecutados con su recuento; UI solo si se ejecutó de verdad).
- **Cerrar:** con `Closes #N` en el commit que lo resuelve, o con
  `gh issue close N -c "<commit + evidencia>"`. No cerrar sin evidencia.
  Decisiones `release` solo las cierra el propietario.
- Si se descubre que una limitación documentada en `docs/` ya no aplica, cerrar
  su issue y actualizar el doc en el mismo commit.

## Verificación y documentación

- `docs/VERIFICATION.md` resume resultados fechados y comandos reproducibles.
  Registrar revisión exacta, entorno y resultados reales en el issue trabajado;
  actualizar el resumen cuando se ejecuten nuevas verificaciones completas.
  Las bitácoras internas y rutas temporales de sesiones no se incorporan a docs.
- `AgentsConfigUI` compila `UITests/` con host propio `AgentsConfigUITestHost`
  (`com.tavodev.agentsconfig.ui-fixture`), separado de la app real y del esquema hostless.
  El host exige home+defaults aislados para arrancar. Compilar con
  build-for-testing; ejecutar solo con sesión gráfica desbloqueada. Nunca afirmar
  ejecución UI por el hecho de que compile.
- `docs/RELEASING.md` contiene el procedimiento de publicación; CHANGELOG recoge
  cambios del producto. Las decisiones de release se llevan en GitHub Issues.
  Publicación, tags y cambios de visibilidad requieren autorización del propietario.
  Actions permanece desactivado; la verificación es local.
