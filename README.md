# Limb Extender

A Roblox Luau hitbox/limb-expansion controller with demand-driven dynamic distance scaling, metatable property and physics spoofing, signal suppression, integrated ESP and Chams orchestration, player/NPC lifecycle management, and per-game adapter hooks.

## Table of Contents

- [Executor Requirements](#executor-requirements)
- [Quickstart](#quickstart)
- [Configuration (`SCHEMA`)](#configuration-schema)
- [Public API Reference](#public-api-reference)
- [Remote Modules & Game-Script Contract](#remote-modules--game-script-contract)
- [Architecture & Internals Deep-Dive](#architecture--internals-deep-dive)

---

## Executor Requirements

Limb Extender probes executor capabilities at load time and degrades gracefully when optional primitives are unavailable.

| Capability | Status | Purpose / Fallback When Missing |
|---|---|---|
| `loadstring` | **Required** | Compiles remote modules (`MANAGER`, `ESP`, `CHAMS`, game scripts) and the `--!native` hook factory. Without it, remote modules cannot load and `.new()` returns `false`. |
| `game:HttpGet` | **Required** | Fetches remote modules and per-game adapters. Without it, `MANAGER` cannot be fetched and `.new()` returns `false`. |
| `cloneref` | Optional | Isolates `Players`, `RunService`, and `Workspace` service references. Falls back to an identity pass-through `function(obj) return obj end`. |
| `getgenv` | Optional | Persists shared state (`limbExtenderData`) across reloads for module caching and singleton teardown. Falls back to `_G`. |
| `checkcaller` | Optional | Required to arm `__index` / `__newindex` property spoofing so internal/executor reads bypass spoofed values. If absent, hooks are not armed. |
| `hookmetamethod` | Optional | Primary backend for hooking `game`'s `__index` and `__newindex` metamethods. Falls back to `getrawmetatable` + `setreadonly`. |
| `getrawmetatable` + `setreadonly` | Optional | Fallback metatable hook backend (`rawmt`) when `hookmetamethod` is unavailable or fails. |
| `getconnections` + `GetPropertyChangedSignal` | Optional | Suppresses external Lua listeners on `Changed` and property-changed signals during internal writes, and replays them on spoofed game writes. If absent, writes proceed without signal suppression. |
| `setstackhidden` | Optional | Hides hook and spoof closures from Luau stack inspection (`hideStackFn`). Skipped silently if absent. |
| `getthreadidentity` + `setthreadidentity` | Optional | Temporarily elevates thread identity (`beginElevated` / `endElevated`) during privileged operations and callbacks. Probes a direct fast path (`fastIdentity`) at load time and falls back to `pcall`. |
| Luau `--!native` / `--!optimize 2` | Optional | Compiles the hot `__index` / `__newindex` hook closures with native codegen via `loadstring`. Falls back to an equivalent pure-Luau `fallbackHookFactory`. |

---

## Quickstart

### Loading & Starting

The returned module table supports both `LimbExtender.new(settings)` and direct invocation via `__call`:

```lua
local LimbExtender = loadstring(game:HttpGet(
	"https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/LimbExtender.lua"
))()

-- Using .new()
local extender = LimbExtender.new({
	TARGET_LIMB           = "Head",
	LIMB_SIZE             = 15,            -- number or Vector3.new(x, y, z)
	LIMB_TRANSPARENCY     = 0.7,
	DYNAMIC_SCALE_ENABLED = true,
	ESP                   = true,
	CHAMS                 = false,
})

if not extender then
	warn("LimbExtender failed to initialize (manager load failed or superseded)")
	return
end

extender:Start()
```

Using the `__call` shorthand:

```lua
local extender = LimbExtender({
	TARGET_LIMB = "HumanoidRootPart",
	LIMB_SIZE   = Vector3.new(10, 10, 10),
	TEAM_MODE   = "enemies",
	ESP         = true,
	CHAMS       = true,
})

if extender then
	extender:Start()
end
```

### Runtime Reconfiguration & Cleanup

```lua
-- Update settings live (batched/coalesced where appropriate)
extender:Set("LIMB_SIZE", 20)
extender:Set("LIMB_TRANSPARENCY", 0.5)
extender:Set("ESP_COLOR", Color3.fromRGB(0, 200, 255))
extender:Set("ESP_NEAR_FLAGS", { Skeleton = false }) -- partial merge

-- Toggle dynamic scaling with optional range multiplier
extender:SetDynamicScale(true, 2.0)

-- Pause / resume / toggle
extender:Stop()
extender:Start()
extender:Toggle()        -- flips running state
extender:Toggle(false)   -- explicit stop

-- Full teardown (restores all limbs, disarms hooks, destroys ESP/Chams/Manager)
extender:Destroy()
```

> **Reload safety:** Creating a new instance via `LimbExtender.new()` automatically terminates any previously active instance stored in `getgenv().limbExtenderData.terminate`, restores all modified limbs, and disarms metatable hooks before initializing the new instance.

---

## Configuration (`SCHEMA`)

All configuration keys are validated against `SCHEMA` during `LimbExtender.new(userSettings)` and `LimbExtender:Set(key, value)`:

- **Unknown keys** are silently ignored.
- **Table values** are deep-cloned on read (`:Get`) and write (`:Set` / `.new`).
- **Partial merge keys** (`ESP_NEAR_FLAGS`, `ESP_MEDIUM_FLAGS`, `ESP_FAR_FLAGS`) patch only the fields supplied in the table rather than replacing the whole sub-table.
- **Unit-clamped keys** (`LIMB_TRANSPARENCY`, `CHAMS_FILL_TRANSPARENCY`, `CHAMS_OUTLINE_TRANSPARENCY`) are clamped to `[0, 1]`.
- **`LIMB_SIZE`** accepts either a scalar `number` (expanded to `Vector3.new(n, n, n)`) or a `Vector3`; every axis is clamped to at least `0.05` (`MIN_LIMB_AXIS`).

<details>
<summary><strong>Limb &amp; Hitbox (4 keys)</strong></summary>

| Key | Type | Default | Routing | Description |
|---|---|---|---|---|
| `TARGET_LIMB` | `string` | `"Head"` | `manager` | Target `BasePart` name to expand. Changing it live restores all currently cached limbs and updates `limbData.targetLimbName` (and triggers `_customHitboxSync` if in custom hitbox mode). |
| `LIMB_SIZE` | `number \| Vector3` | `15` | `cosmetic` | Expanded hitbox dimensions. Scalar values become uniform `Vector3.new(n, n, n)`; each axis is clamped `>= 0.05`. |
| `LIMB_TRANSPARENCY` | `number` | `0.7` | `cosmetic` | Applied `Transparency` for expanded limbs. Clamped to `[0, 1]`. |
| `LIMB_CAN_TOUCH` | `boolean` | `false` | `cosmetic` | Applied `CanTouch` property for expanded limbs. |

</details>

<details>
<summary><strong>Target Tracking, Death &amp; NPCs (13 keys)</strong></summary>

All keys in this group forward directly to the underlying `Manager` instance.

| Key | Type | Default | Description |
|---|---|---|---|
| `PLAYER_ENABLED` | `boolean` | `true` | Enables tracking player characters. Disabling it live immediately removes all tracked player targets. |
| `NPC_ENABLED` | `boolean` | `false` | Enables tracking NPC models. Disabling it live immediately removes all tracked NPC targets. |
| `FORCEFIELD_CHECK` | `boolean` | `false` | Skips targets that currently have a `ForceField`. |
| `STOP_TRACKING_ON_DEATH` | `boolean` | `true` | Untracks and restores limbs when a target dies. |
| `DEATH_DETECT_METHOD` | `string` | `"Health"` | Death detection strategy used by `Manager` (e.g., `"Health"`, `"State"`, `"Custom"`). |
| `NPC_DETECTION_MODE` | `string` | `"Humanoid"` | Strategy `Manager` uses to detect NPC models in `NPC_DIRECTORIES`. |
| `CUSTOM_HEALTH_CHECK` | `function?` | `nil` | Optional custom health/alive predicate forwarded to `Manager`. |
| `CUSTOM_DEATH_EVENTS` | `boolean` | `false` | Delegates death/revive transitions to explicit `:SetTargetDead(model, isDead)` calls. |
| `NPC_SPAWN_WAIT_TIMEOUT` | `number` | `5` | Maximum seconds `Manager` waits for an NPC's required parts to spawn. |
| `NPC_FILTER` | `function?` | `nil` | Optional predicate `function(model) -> boolean` to filter NPC candidates. |
| `NPC_DIRECTORIES` | `table` | `{}` | List of `Instance` containers or path strings scanned for NPCs. Synced with `:AddDirectory()` / `:RemoveDirectory()`. |
| `CUSTOM_CHARACTER_SYSTEM` | `boolean` | `false` | Disables default `Player.Character` tracking in favor of manual `:RegisterPlayerCharacter()` / `:UnregisterPlayerCharacter()`. |
| `GET_PLAYER_FROM_CHARACTER` | `function?` | `nil` | Optional resolver `function(model) -> Player?` used by `Manager` and default ESP label resolution. |

</details>

<details>
<summary><strong>Teams &amp; Whitelist / Blacklist (6 keys)</strong></summary>

All keys in this group forward directly to `Manager`.

| Key | Type | Default | Description |
|---|---|---|---|
| `TEAM_MODE` | `string` | `"none"` | Team filtering mode (e.g., `"none"`, `"enemies"`, `"allies"`, etc. as supported by `Manager`). |
| `CUSTOM_TEAM_RESOLVER` | `function?` | `nil` | Optional custom team resolver forwarded to `Manager` (used by games with non-standard team systems). |
| `TEAM_WHITELIST` | `table?` | `nil` | Allowlist of teams to track. |
| `TEAM_BLACKLIST` | `table?` | `nil` | Denylist of teams to ignore. |
| `PLAYER_WHITELIST` | `table?` | `nil` | Allowlist of players to track. |
| `PLAYER_BLACKLIST` | `table?` | `nil` | Denylist of players to ignore. |

</details>

<details>
<summary><strong>Dynamic Distance Scaling (3 keys)</strong></summary>

| Key | Type | Default | Description |
|---|---|---|---|
| `DYNAMIC_SCALE_ENABLED` | `boolean` | `true` | Scales expanded limbs smoothly between `OriginalSize` (close) and `BaseTargetSize` (far) to prevent oversized hitboxes from obstructing close-quarters play. |
| `DYNAMIC_SCALE_RANGE_MULT` | `number` | `1.5` | Multiplier applied to `LimbRadius` when computing the outer full-size distance (`radius * rangeMult + 5`). Recalculates cached bounds immediately on change. |
| `DYNAMIC_SCALE_UPDATE_RATE` | `number` | `8` | Target evaluation rate in Hz (`interval = 1 / rate`; defaults to `0.125s` if `<= 0`). |

</details>

<details>
<summary><strong>ESP &amp; LOD (32 keys)</strong></summary>

Keys marked **Direct** update the active ESP instance immediately via `self._ESP:Set(espKey, value)` (`ESP_DIRECT_KEY_MAP`) without triggering a full `SetOptions` rebuild. All other ESP keys coalesce via `_dirtyESP`. Limb Extender always sets `AutoUntrackMissing = false` on the ESP instance and manages tracking explicitly.

| Key | Type | Default | Update Path | Description |
|---|---|---|---|---|
| `ESP` | `boolean` | `true` | Coalesced | Master toggle for the remote ESP module. Lazily fetches `SIXSEVENESP.lua` when enabled; destroys the ESP instance when disabled. |
| `ESP_COLOR` | `Color3` | `RGB(255, 50, 50)` | Direct (`Color`) | Primary 2D box / tracer color. |
| `ESP_BOX3D_COLOR` | `Color3` | `RGB(255, 50, 50)` | Direct (`Box3DColor`) | 3D bounding box color. |
| `ESP_HEALTH_COLOR` | `Color3` | `RGB(9, 255, 0)` | Direct (`HealthColor`) | Full-health bar color. |
| `ESP_EMPTY_COLOR` | `Color3` | `RGB(255, 0, 0)` | Direct (`EmptyColor`) | Empty-health bar color. |
| `ESP_SKELETON_COLOR` | `Color3` | `RGB(255, 157, 0)` | Direct (`SkeletonColor`) | Skeleton line color. |
| `ESP_TEXT_COLOR` | `Color3` | `RGB(255, 255, 255)` | Direct (`TextColor`) | Label text color. |
| `ESP_TEXT_SIZE` | `number` | `16` | Direct (`TextSize`) | Label font size. |
| `ESP_OFFSCREEN_POINT` | `boolean` | `true` | Direct (`UseOffscreenPoint`) | Draws offscreen indicator arrows/points. |
| `ESP_OFFSCREEN_MAX_DISTANCE` | `number` | `500` | Direct (`OffscreenMaxDistance`) | Maximum distance for offscreen indicators. |
| `ESP_FILTER_LOCAL` | `boolean` | `true` | Direct (`FilterLocalCharacter`) | Prevents rendering ESP on the local character. |
| `ESP_MAX_DISTANCE` | `number` | `500` | Coalesced (`LOD.MaxDistance`) | Hard distance cutoff for ESP rendering. |
| `ESP_NEAR_DISTANCE` | `number` | `100` | Coalesced (`LOD.NearDistance`) | Distance threshold for the `Near` LOD tier. |
| `ESP_MEDIUM_DISTANCE` | `number` | `250` | Coalesced (`LOD.MediumDistance`) | Distance threshold for the `Medium` LOD tier (beyond this uses `Far`). |
| `ESP_OCCLUSION` | `boolean` | `false` | Coalesced (`LOD.OcclusionEnabled`) | Enables line-of-sight occlusion checks in ESP. |
| `ESP_OCCLUSION_FREQUENCY` | `number` | `4` | Coalesced (`LOD.OcclusionFrequency`) | Occlusion check cadence. |
| `ESP_BOX` | `boolean` | `true` | Coalesced | Master toggle for 2D boxes (ANDed with per-tier `Box`). |
| `ESP_BOX3D` | `boolean` | `false` | Coalesced | Master toggle for 3D boxes (ANDed with per-tier `Box3D`). |
| `ESP_TRACER` | `boolean` | `true` | Coalesced | Master toggle for tracers (ANDed with per-tier `Tracer`). |
| `ESP_SKELETON` | `boolean` | `true` | Coalesced | Master toggle for skeletons (ANDed with per-tier `Skeleton`). |
| `ESP_HEALTH` | `boolean` | `true` | Coalesced | Master toggle for health bars (ANDed with per-tier `Health`). |
| `ESP_LABEL` | `boolean` | `true` | Coalesced | Master toggle for name/distance labels (ANDed with per-tier `Label`). |
| `ESP_DISTANCE` | `boolean` | `false` | Direct (`ShowDistance`) | Appends distance to labels. |
| `ESP_NEAR_FLAGS` | `table` *(merge)* | `{ Box=true, Tracer=true, Skeleton=true, Health=true, Label=true, Box3D=false }` | Coalesced | Per-feature flags for targets within `ESP_NEAR_DISTANCE`. |
| `ESP_MEDIUM_FLAGS` | `table` *(merge)* | `{ Box=true, Tracer=true, Skeleton=false, Health=true, Label=true, Box3D=false }` | Coalesced | Per-feature flags for targets between `Near` and `Medium`. |
| `ESP_FAR_FLAGS` | `table` *(merge)* | `{ Box=true, Tracer=true, Skeleton=false, Health=false, Label=false, Box3D=false }` | Coalesced | Per-feature flags for targets beyond `ESP_MEDIUM_DISTANCE`. |
| `ESP_TEXT_RESOLVER` | `function?` | `nil` | Coalesced (`TextResolver`) | Custom label resolver `function(model) -> string`. Falls back to `_resolveTargetLabel` (tracked player name, `Manager:GetPlayerFromCharacter`, or `model.Name`). |
| `ESP_CAN_DRAW` | `function?` | `nil` | Direct (`CanDraw`) | Optional visibility/draw gate predicate forwarded to ESP. |
| `ESP_HEALTH_RESOLVER` | `function?` | `nil` | Direct (`HealthResolver`) | Custom health resolver forwarded to ESP. |
| `ESP_SKELETON_RESOLVER` | `function?` | `nil` | Direct (`SkeletonResolver`) | Custom bone/skeleton resolver forwarded to ESP. |
| `ESP_BBOX_RESOLVER` | `function?` | `nil` | Direct (`BBoxResolver`) | Custom bounding-box resolver forwarded to ESP. |
| `ESP_TRACER_ORIGIN` | `any` | `nil` | Direct (`TracerOrigin`) | Custom tracer origin mode/value forwarded to ESP. |

</details>

<details>
<summary><strong>Chams (6 keys)</strong></summary>

| Key | Type | Default | Description |
|---|---|---|---|
| `CHAMS` | `boolean` | `false` | Master toggle for the remote Chams (`Highlight`) module. Lazily fetches `chams.lua` when enabled. |
| `CHAMS_FILL_COLOR` | `Color3` | `RGB(255, 255, 0)` | Highlight `FillColor`. |
| `CHAMS_OUTLINE_COLOR` | `Color3` | `RGB(255, 255, 255)` | Highlight `OutlineColor`. |
| `CHAMS_FILL_TRANSPARENCY` | `number` | `0.5` | Highlight `FillTransparency`. Clamped to `[0, 1]`. |
| `CHAMS_OUTLINE_TRANSPARENCY` | `number` | `0.5` | Highlight `OutlineTransparency`. Clamped to `[0, 1]`. |
| `CHAMS_ALWAYS_ON_TOP` | `boolean` | `false` | Maps to `DepthMode`: `"AlwaysOnTop"` when `true`, `"Occluded"` when `false`. |

</details>

---

## Public API Reference

### Construction & Lifecycle

| Method / Signature | Returns | Description |
|---|---|---|
| `LimbExtender.new(userSettings?)` / `LimbExtender(userSettings?)` | `LimbExtender \| false` | Terminates any previous instance, merges `userSettings` with `SCHEMA`, prefetches `MANAGER` (plus `ESP`, `CHAMS`, and matching game script in parallel), constructs the internal `Manager`, syncs visuals, and returns the instance. Returns `false` if `MANAGER` fails to load or a newer `.new()` call supersedes the current `_createEpoch`. |
| `extender:Start()` | `nil` | Starts target tracking, ESP, Chams origin/ticker hooks, dynamic scaling, and any loaded game script's `_customSetup`. No-op if already running or destroyed. |
| `extender:Stop()` | `nil` | Stops tracking, runs `_customCleanup`, suppresses `ON_LIMB_LOST` while stopping `Manager`, stops ESP, restores all cached limbs, disarms metatable hooks, detaches Chams, and disconnects Heartbeat once pending connection re-enables drain. |
| `extender:Toggle(state?)` | `nil` | If `state` is a `boolean`, calls `:Start()` (`true`) or `:Stop()` (`false`). Otherwise toggles the current running state. |
| `extender:IsRunning()` | `boolean` | Returns `true` iff the instance is currently running and not destroyed. |
| `extender:Destroy()` | `nil` | Calls `:Stop()`, invokes `_customDestroy`, destroys internal connection managers, flushes remaining connection re-enables (`0.05s` delay), destroys ESP and `Manager`, detaches Chams, and clears global references in `limbExtenderData`. |

### Runtime Configuration

| Method / Signature | Returns | Description |
|---|---|---|
| `extender:Set(key, value)` | `nil` | Updates a `SCHEMA` key. Routes immediately to `Manager`, `SetDynamicScale`, `ESP:Set` (direct fast path), or schedules coalesced dirty work (`_dirtyESP`, `_dirtyCHAMS`, `_dirtyCosmetic`). No-op if destroyed, unknown key, or unchanged value. |
| `extender:Get(key)` | `any` | Returns the current value of `key` from `_settings` (deep-cloned if it is a table). |
| `extender:SetDynamicScale(enabled, rangeMult?)` | `nil` | Enables or disables dynamic distance scaling and optionally updates `DYNAMIC_SCALE_RANGE_MULT`. When disabled, immediately expands all cached limbs to `BaseTargetSize` and re-enables per-limb `Size` watchdogs. |

### Local & Reference Character

| Member / Signature | Returns | Description |
|---|---|---|
| `extender:SetLocalCharacter(model)` | `nil` | Overrides the local character (useful in games with custom character systems). Forwards to `Manager:SetLocalCharacter`, syncs ESP local filtering, and removes the model if it was being tracked as a target. |
| `extender:GetLocalCharacter()` | `Model?` | Returns the active local character (refreshing from `Manager` / `LocalPlayer.Character` if stale). |
| `extender:SetSampleCharacter(model)` | `nil` | Sets a fallback sample character used when the local character is unavailable (e.g., for UI limb lists). |
| `extender:GetReferenceCharacter()` | `Model?` | Resolves the best available character model in priority order: `Manager:GetReferenceCharacter()`, `:GetLocalCharacter()`, `_sampleChar`, or the first live model in `_trackedTargets`. |
| `extender:OnReferenceCharacterChanged(callback)` | `RBXScriptConnection?` | Subscribes to reference character changes via `Manager` or the internal fallback `BindableEvent`. |
| `extender.ReferenceCharacterChanged` | `RBXScriptSignal?` | Direct signal exposed from `Manager.ReferenceCharacterChanged` (or fallback `BindableEvent.Event`). |

### Manager & Target Controls

All methods below elevate thread identity when invoking the underlying `Manager`.

| Method / Signature | Returns | Description |
|---|---|---|
| `extender:AddDirectory(dir)` | `nil` | Adds an NPC directory (`Instance` or path) to `Manager` and syncs `_settings.NPC_DIRECTORIES`. |
| `extender:RemoveDirectory(dir)` | `nil` | Removes an NPC directory from `Manager` and syncs `_settings.NPC_DIRECTORIES`. |
| `extender:GetDirectories()` | `{ any }` | Returns a shallow clone of active NPC directories from `Manager`. |
| `extender:RegisterPlayerCharacter(player, model)` | `nil` | Manually registers a player's character model (used with `CUSTOM_CHARACTER_SYSTEM = true`). |
| `extender:UnregisterPlayerCharacter(player, model)` | `nil` | Manually unregisters a player's character model. |
| `extender:SetTargetDead(model, isDead)` | `nil` | Manually marks a target dead or alive (used with `CUSTOM_DEATH_EVENTS = true`). |
| `extender:ReevaluateNPC(model)` | `nil` | Re-runs `Manager`'s NPC eligibility checks for `model`. |
| `extender:ReevaluatePlayerFilters()` | `nil` | Re-runs `Manager`'s team/whitelist/blacklist filters across all players. |

### Utilities

| Method / Signature | Returns | Description |
|---|---|---|
| `extender:NewConnectionManager()` | `ConnectionManager?` | Creates a new `ConnectionManager` from the loaded `MANAGER` module. |
| `extender:NormalizeDirectoryPath(path)` | `string` | Normalizes a directory path string via `MANAGER.NormalizeDirectoryPath`. |
| `extender:IsLiveInstance(inst)` | `boolean` | Checks whether `inst` is a live `Instance` parented inside `game`. |

---

## Remote Modules & Game-Script Contract

### Built-In Remote Endpoints

Modules are fetched once, cached on `getgenv().limbExtenderData`, and deduplicated via `runSingleFlight` so concurrent callers yield instead of issuing duplicate HTTP requests. During `LimbExtender.new()`, all needed modules are fetched in parallel by `prefetchRemoteModules`.

| Key / `game.GameId` | URL | Role |
|---|---|---|
| `MANAGER` | `https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/manager/manager.lua` | Target discovery, player/NPC tracking, team/filter evaluation, `ConnectionManager`. |
| `ESP` | `https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/esp/SIXSEVENESP.lua` | 2D/3D boxes, tracers, skeletons, health bars, labels, offscreen indicators, LOD. |
| `CHAMS` | `https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/esp/chams.lua` | Highlight-based chams with source keys (`LimbExtender_<id>`) and budgeted updates. |
| `1054526971` | `https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/games/brm5.lua` | Built-in game adapter for Blackhawk Rescue Mission 5 (BRM5). |
| `113491250` | `https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/games/pf.lua` | Built-in game adapter for Phantom Forces (PF). |

### Module Integration Interfaces

- **`MANAGER`**: Expected to export `Manager.new(config)`, `ConnectionManager.new()`, `NormalizeDirectoryPath`, and `IsLiveInstance`. Receives lifecycle callbacks (`ON_CHARACTER_ADDED`, `ON_CHARACTER_REMOVING`, `ON_NPC_ADDED`, `ON_NPC_REMOVING`, `ON_LIMB_READY`, `ON_LIMB_LOST`, `ON_TARGET_REVIVED`) plus all `kind = "manager"` schema keys. Supports optional external polling via `SetExternalPoller(true, wakeFn)`, `HasPendingTickWork()`, and `Step(now)` (ticked at `0.25s` cadence by Limb Extender's Heartbeat).
- **`ESP`**: Expected to export `.new(config)` returning an object with `:Start()`, `:Stop()`, `:Destroy()`, `:Track(char, anchor, hum) -> boolean`, `:Untrack(char)`, `:Set(key, value)`, `:SetOptions(cfg)`, and optional `:SetLocalCharacter(char)` / `:ClearCharacters()`. If `:Track()` returns `false`, Limb Extender attaches a one-shot `AncestryChanged` retry (`_enqueueESPRetry`).
- **`CHAMS`**: Expected to export `AddHighlight(char, sourceKey, cfg, priority, immediate, anchor)`, `UpdateHighlight(char, sourceKey, cfg) -> boolean`, `RemoveHighlight(char, sourceKey)`, and optional `RemoveSource(sourceKey)`, `SetOriginProvider(fn)`, `SetExternalTicker(bool, wakeFn)`, `NeedsBudgetStep() -> boolean`, and `StepBudget(originPos, force)` (ticked at `0.15s` cadence).

### Game-Script Authoring Contract

When `game.GameId` matches an entry in `GAME_SCRIPT_URLS`, Limb Extender fetches and compiles the script once (cached in `limbExtenderData._gameScriptFns[gameId]`) and calls `fn(extender)` under elevated thread identity. A game script can attach the following fields on `extender`:

| Field on `extender` | Signature / Type | When Invoked |
|---|---|---|
| `_customSetup` | `function(extender)` | Invoked when the game script loads while running, and on every subsequent `:Start()`. |
| `_customCleanup` | `function(extender)` | Invoked at the start of `:Stop()` to tear down game-specific hooks/connections and restore overridden settings. |
| `_customDestroy` | `function(extender)` | Invoked during `:Destroy()` (or if destroyed while the game script was still fetching). |
| `_customHitboxMode` | `boolean` | When `true`, bypasses Limb Extender's default `BasePart` resizing in `_applyLimbs` and delegates hitbox management to `_customHitboxSync`. |
| `_customHitboxSync` | `function(extender)` | Called whenever `_applyLimbs` fires or when `LIMB_SIZE`, `TARGET_LIMB`, or `PLAYER_ENABLED` changes while `_customHitboxMode == true`. |

### Shared Global State (`getgenv().limbExtenderData`)

Limb Extender exposes reusable helpers and live state on `limbExtenderData`:

- `limbData.terminate`: function to destroy the active instance.
- `limbData.playerCache`: active `[Model] -> entry` map for currently modified limbs.
- `limbData.targetLimbName`: current `TARGET_LIMB` string.
- `limbData.util`:
  - `HideStackFn(fn)` — wraps `setstackhidden(fn, true)` when supported.
  - `CloneDeep(src, seen?)` — cycle-safe deep table clone.
  - `IsEmptyList(t)` — returns `true` for `nil` or empty tables.
  - `DisconnectList(conns)` — safely disconnects an array of `RBXScriptConnection`s.
  - `ResolveCharacterRoot(char, allowFallbackSearch?)` — resolves `PrimaryPart`, then `HumanoidRootPart` / `Root` / `UpperTorso` / `Torso` / `Head`, then optional recursive `BasePart` fallback.
  - `ComputeFocalLength(vpX, vpY, fov, fovMode)` — computes camera focal length accounting for `Diagonal` and `MaxAxis` `FieldOfViewMode`.

---

## Architecture & Internals Deep-Dive

<details>
<summary><strong>1. High-Level Architecture &amp; Lifecycle</strong></summary>

```mermaid
flowchart TD
    New["LimbExtender.new(userSettings)"] --> Term["terminateExisting() + _createEpoch guard"]
    Term --> Prefetch["prefetchRemoteModules() (parallel single-flight)"]
    Prefetch --> Mgr["Manager.new(config) + SetExternalPoller"]
    Mgr --> Start["extender:Start()"]
    Start --> GS["_runGameScriptIfNeeded() -> _customSetup"]
    Mgr -- "ON_CHARACTER_ADDED / ON_NPC_ADDED" --> Track["_markTargetActive -> ESP:Track + CHAMS.AddHighlight"]
    Mgr -- "ON_LIMB_READY" --> Apply["_applyLimbs -> _saveEntryData -> ensureHooksArmed()"]
    Apply --> Sync["_syncLimbProperties -> suppressed multi-write + setupLimbWatchdog"]
    Sync --> HB["Demand-Driven RunService.Heartbeat"]
    HB --> Reen["Drain _pendingReenables (0.05s)"]
    HB --> Dirty["Flush _dirtyESP / _dirtyCHAMS / _dirtyCosmetic (0.03s)"]
    HB --> Dyn["_stepDynamicScale (sliced, hysteresis)"]
    HB --> Aux["CHAMS.StepBudget (0.15s) / Manager:Step (0.25s)"]
    Mgr -- "ON_LIMB_LOST / ON_CHARACTER_REMOVING" --> Restore["_restoreLimb -> restoreEntryRawProps -> disarmHooks() when count == 0"]
```

</details>

<details>
<summary><strong>2. Metatable Property &amp; Physics Spoofing</strong></summary>

#### Lazy Arming & Backends
- Hooks are **not** installed at script load time. `ensureHooksArmed()` arms `__index` and `__newindex` lazily when the first limb is cached (`_saveEntryData`), and `disarmHooks()` restores the original metamethods automatically as soon as `_cacheCount` drops to `0` or on teardown.
- Backend priority:
  1. `hookmetamethod(game, "__index" / "__newindex", closure)` (atomic rollback if `__newindex` fails after `__index` succeeds).
  2. `getrawmetatable(game)` + `setreadonly(mt, false/true)` (`rawmt` fallback).
- Hook closures are compiled from `NATIVE_HOOK_FACTORY_SRC` (`--!native`, `--!optimize 2`) via `loadstring` when available, falling back to `fallbackHookFactory`, and wrapped with `setstackhidden`.

#### Spoofed Properties & Aliases
Both PascalCase and camelCase aliases (`PROP_ALIASES`) are intercepted for any limb present in `limbBlocked`:

| Property | CamelCase Alias | Writable | Watchdogged | Spoof Behavior |
|---|---|---|---|---|
| `Size` | `size` | Yes | When dynamic scale is off | Reads return `OriginalSize`. Writes validated as `Vector3` (`>= 0.001` per axis), update `OriginalSize`, and proportionally scale `OriginalMass` by `newVol / oldVol`. |
| `Transparency` | `transparency` | Yes | Yes | Reads return `OriginalTransparency`. Writes validated as non-NaN `number`. |
| `CanTouch` | `canTouch` | Yes | Yes | Reads return `OriginalCanTouch`. Writes validated as `boolean`. |
| `CastShadow` | `castShadow` | Yes | Yes | Reads return `OriginalCastShadow`. Writes validated as `boolean`. |
| `Massless` | `massless` | Yes | Yes | Non-HRP limbs only (`TargetMassless = true`). If `TargetMassless == nil` (HRP), game writes update `OriginalMassless` and pass through unblocked. |
| `RootPriority` | `rootPriority` | Yes | Yes | Non-HRP limbs only (`TargetRootPriority = -127`). Validated as `int8` `[-127, 127]` truncated toward zero. Passes through on HRP. |
| `Mass` | `mass` | No | No | Returns captured `OriginalMass` (dynamically adjusted if the game writes `Size`). |
| `AssemblyMass` | `assemblyMass` | No | No | Returns captured `OriginalAssemblyMass`. |
| `CenterOfMass` | `centerOfMass` | No | No | Returns captured `OriginalCenterOfMass`. |
| `AssemblyCenterOfMass` | `assemblyCenterOfMass` | No | No | Dynamically computed via `limb.CFrame:PointToWorldSpace(entry.OriginalCOMOffset)` (`READ_SPECIAL_COM`) so the spoofed center of mass tracks live movement. |

#### Hot-Path Optimizations & Evasion Handling
- **Bypass checks:** Internal reads/writes set `entry._internalWrite = true`, and executor calls are bypassed via `checkcaller()`.
- **Pre-seeded negative cache:** 22 high-frequency non-spoofed keys (`HOT_NON_SPOOF_KEYS`: `CFrame`, `Position`, `Parent`, `Name`, `ClassName`, `AssemblyLinearVelocity`, `IsA`, `FindFirstChild`, etc.) are pre-populated with `false` in `spoofReadKeys` and `spoofWriteKeys`. Unknown non-spoof keys are negatively cached up to `MAX_NEG_CACHE = 256` entries to avoid repeated slow-path calls.
- **NUL-byte key normalization:** If a game script indexes with a NUL-padded property string (e.g. `"Size\0..."`), `spoofFirstByte` gates a fast `string.find(key, "\0", 1, true)` check and strips the suffix before table lookup (`normalizeSpoofKey`).
- **HRP vs. non-HRP physics:** Non-`HumanoidRootPart` limbs receive `Massless = true`, `RootPriority = -127`, and `CastShadow = false` so enlarging a limb does not hijack assembly root ownership or physics inertia. `HumanoidRootPart` leaves `Massless` and `RootPriority` untouched.

</details>

<details>
<summary><strong>3. Signal Suppression, Event Replay &amp; Property Watchdogs</strong></summary>

#### Suppressing External Listeners
- Before writing modified properties (`setLimbPropSuppressed` / `runSuppressedMultiWrite`), `beginSuppressedWrite` inspects `limb.Changed` and the target property's `GetPropertyChangedSignal` via `getconnections`.
- External Lua connections (skipping `ForeignState == true`, `LuaConnection == false`, and Limb Extender's own `ownWatchCallbacks`) are disabled via `conn:Disable()` (falling back to `conn:Disconnect()` if `Disable` leaves it enabled) and recorded in `entry._disabledConns`.
- Signals with no external connections are cached in `entry._connEmptyAt` for `CONN_RECHECK_INTERVAL = 1.0s` to avoid repeated `getconnections` scans.
- When a limb is restored (`detachEntrySignals`), disabled connections are queued into `_pendingReenables` and re-enabled after `0.05s` so deferred engine signals from the restore write do not trip game listeners.

#### Spoofed Write Event Replay
- When a game script writes a spoofed property (e.g. `limb.Transparency = 0.5`), `_writeSpoof` updates `entry.OriginalTransparency` and calls `applySpoofedWriteSignals`, which fires external connections on both `GetPropertyChangedSignal(prop)` and `Changed` via `conn:Fire(...)` or `task.spawn(fn, ...)`, preserving normal game script behavior.

#### Property Watchdogs
- `setupLimbWatchdog` attaches a single `limb.Changed` listener per cached limb (registered in `ownWatchCallbacks` so suppression ignores it).
- If an external change alters `Transparency`, `CanTouch`, `CastShadow`, `Massless`, `RootPriority`, or `Size` (only while `_watchSize == true`, i.e., when `DYNAMIC_SCALE_ENABLED == false`), the watchdog re-applies the target value.
- Rapid external overwrites occurring within `0.1s` of the previous correction fall back to a direct raw write (`rawWriteProp`) to avoid re-running full `getconnections` sweeps on every frame.

</details>

<details>
<summary><strong>4. Dynamic Distance Scaling</strong></summary>

When `DYNAMIC_SCALE_ENABLED = true`, `_stepDynamicScale` adjusts each cached limb's `Size` based on its squared distance to the local anchor (`Manager:GetLocalAnchor()` -> `resolveCharacterRoot(localChar)` -> `Workspace.CurrentCamera.CFrame.Position`):

- **Distance bounds** (precomputed per entry in `recalcEntryDistFields`):
  - `radius = max(BaseTargetSize.X, BaseTargetSize.Y, BaseTargetSize.Z) * 0.5`
  - `minDist = radius * 0.1` (`DIST_MIN_FACTOR`) — at or below this distance, step `= 0` (`OriginalSize`).
  - `maxDist = radius * DYNAMIC_SCALE_RANGE_MULT + 5` (`DIST_MAX_PAD`) — at or above this distance, step `= 10` (`BaseTargetSize`).
- **Quantized interpolation & hysteresis:**
  - Between `minDist` and `maxDist`, `factor = sqrt(clamp((sqDist - minDistSq) / (maxDistSq - minDistSq), 0, 1))`, mapped to `10` discrete steps (`DYNAMIC_SCALE_STEPS = 10`).
  - Interior steps require `|continuous - prevStep| >= 0.65` (`DYNAMIC_HYSTERESIS`) before transitioning, preventing rapid size jitter at step boundaries.
- **Frame budgeting:**
  - Evaluations run on a round-robin cursor (`_scaleCursor`) at `DYNAMIC_SCALE_UPDATE_RATE` Hz (default `8` Hz), scanning at most `DYNAMIC_SLICE_SIZE = 16` entries and performing at most `MAX_SIZE_WRITES_PER_FRAME = 4` size writes per Heartbeat frame.

</details>

<details>
<summary><strong>5. Demand-Driven Heartbeat Scheduler &amp; Dirty Coalescing</strong></summary>

Limb Extender does not keep an idle `RunService.Heartbeat` loop running. `_syncHeartbeat()` connects `MainHeartbeat` only when `_needsHeartbeat()` returns `true`:

1. `#_pendingReenables > 0` (even when stopped, until queued connection re-enables drain).
2. Running and any dirty flag (`_dirtyESP`, `_dirtyCHAMS`, `_dirtyCosmetic`) or active `_cosmeticCursor > 0`.
3. Running with `DYNAMIC_SCALE_ENABLED` and `_cacheCount > 0`.
4. Running with active Chams where `CHAMS.NeedsBudgetStep()` is `true`.
5. Running with `Manager:HasPendingTickWork() == true`.

Within `_onHeartbeat(dt)`:
- **Dirty coalescing:** Rapid `:Set()` calls wait `DIRTY_COALESCE_INTERVAL = 0.03s` before flushing. Lazy remote loads for `ESP` or `CHAMS` spawn asynchronously via `task.spawn` so Heartbeat never yields.
- **Cosmetic slicing:** `_dirtyCosmetic` sets `_cosmeticCursor = 1` and updates `COSMETIC_BATCH_SIZE = 16` cached limbs per frame.
- **Auxiliary throttles:** `CHAMS.StepBudget` runs at most once every `0.15s`; `Manager:Step(now)` runs at most once every `0.25s`.

</details>

<details>
<summary><strong>6. Memory Layout, Reload Safety &amp; Thread Identity</strong></summary>

- **O(1) Dense Cache:** Active limb entries are stored in `_playerCache[char]`, mirrored into a dense array `_cacheList[1.._cacheCount]` with `_cacheIndex[char]` for O(1) swap-and-pop removal in `_restoreLimb` (adjusting `_cosmeticCursor` and `_scaleCursor` when swapped elements cross cursor boundaries).
- **Dead-entry sweep:** `sweepDeadLimbBlocked()` prunes orphaned `limb.Parent == nil` keys from `limbBlocked` at most once every `10s`.
- **Async constructor race guard:** `limbData._createEpoch` increments on every `LimbExtender.new()` call. If another reload occurs while `prefetchRemoteModules()` is yielding, the stale constructor aborts and returns `false`.
- **Deferred `LocalPlayer` init:** If `Players.LocalPlayer` is `nil` at load time, a one-shot `GetPropertyChangedSignal("LocalPlayer")` listener (tracked in `limbData._lpWaitConn` and disconnected on reload) populates it automatically.
- **Thread identity elevation:** At load time, `executorIdentity` is set to `curId >= 6 and curId or 8`, and a one-time probe checks whether `setthreadidentity` can run without `pcall` (`fastIdentity`). `beginElevated()` / `endElevated()` only elevate when the current thread identity is below `executorIdentity`, restoring the prior identity immediately afterward.

</details>

<details>
<summary><strong>7. Internal Tuning Constants</strong></summary>

| Constant | Value | Purpose |
|---|---|---|
| `COSMETIC_BATCH_SIZE` | `16` | Max cached limbs synced per frame during cosmetic updates. |
| `DYNAMIC_SLICE_SIZE` | `16` | Max cached limbs scanned per frame during dynamic scaling. |
| `MAX_SIZE_WRITES_PER_FRAME` | `4` | Max `Size` property writes per frame during dynamic scaling. |
| `DYNAMIC_SCALE_STEPS` | `10` | Number of discrete lerp steps between `OriginalSize` and `BaseTargetSize`. |
| `DYNAMIC_HYSTERESIS` | `0.65` | Minimum step delta required to transition between interior dynamic scale steps. |
| `DIRTY_COALESCE_INTERVAL` | `0.03` | Seconds to coalesce rapid `:Set()` updates before flushing. |
| `NON_HRP_ROOT_PRIORITY` | `-127` | `RootPriority` applied to non-`HumanoidRootPart` limbs. |
| `DIST_MAX_PAD` | `5` | Extra studs added to `radius * rangeMult` for outer dynamic-scale bound. |
| `DIST_MIN_FACTOR` | `0.1` | Radius multiplier for inner dynamic-scale bound (`OriginalSize`). |
| `MIN_LIMB_AXIS` | `0.05` | Minimum allowed axis length when resolving `LIMB_SIZE`. |
| `CONN_RECHECK_INTERVAL` | `1.0` | Seconds before re-scanning a signal that had no external connections. |
| `MAX_NEG_CACHE` | `256` | Cap on dynamically added negative-cache keys in `spoofReadKeys` / `spoofWriteKeys`. |

</details>
