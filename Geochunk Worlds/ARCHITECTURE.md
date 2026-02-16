# Geochunk Worlds: Persistent Worldcraft MMO for Megapad-64

## Design Notes (Application-Level)

A persistent worldcraft MMO application that runs **on top of KDOS**
as a Forth application.  It uses existing KDOS words (buffers, kernels,
pipelines, scheduler, crypto, multicore, micro-cluster dispatch) and
the HBW memory allocator.

---

## 1. What It Is

A persistent, player-authored living world where:

- The world is composed of bounded **geometry chunks** generated from
  constrained **recipes** (tilings, growth rules, fields, surface/volume
  primitives)
- Each chunk must pass **deterministic geometric and simulation validity
  checks** before it can be published
- Chunk generation, preprocessing, and world services run across the
  platform's **16-core heterogeneous compute** to support high-throughput
  creation, background compilation (canonicalization, LOD/nav data,
  packing), and continuous world updates without blocking interactive play
- A **math-heavy validation layer** enforces local constraints and
  interfaces — boundary compatibility, manifold/topology sanity,
  traversal/pathability, collision correctness, flow/stability
  invariants, and budget limits
- Each published chunk receives a **cryptographic identity** derived from
  its content and parameters, committed into a tamper-evident world
  history with periodic checkpoints
- **Signed certificates** bind recipe identity, chunk identity, validation
  ruleset identity, and boundary contract
- **Ownership and governance** via signed capabilities for building,
  editing, and delegation
- A **geo-economy** based on interfaces and adoption: value accrues to
  geometry that is connected, used, and performs under load
- **Gameplay** combines exploration and combat within player-authored
  spaces, live events tied to world topology, and dispute resolution
  through deterministic replay and verification

The device is a continuously operating **world compiler** that scales
creation, enforces geometric correctness, and preserves provenance.

---

## 2. Hardware Model (16-Core Heterogeneous SoC)

Same platform as Codefuse Arena — Megapad-64 with MP64 full cores and
MP64µ micro-cores.

### Core Types

| Type | Count | Features | GCW Role |
|------|-------|----------|----------|
| **Full (MP64)** | 4 | Tile engine, I-cache, HW multiplier, FP16 | Simulation, validation, LOD, TUI |
| **Micro (MP64µ)** | 12 (3×4) | Scalar-only, no tile/cache, shift-add mul | Recipe execution, constraint checks |

### Memory Banks

| Bank | Size | Bandwidth | Arena Use |
|------|------|-----------|-----------|
| Bank 0 | 1 MiB | Regular (single CPU port) | BIOS, KDOS, stacks, world ledger, certificates |
| Bank 1 | 1 MiB | High (dual-port: CPU + Tile) | Active chunk geometry, working buffers |
| Bank 2 | 1 MiB | High (dual-port) | Chunk compilation workspace, LOD/nav data |
| Bank 3 | 1 MiB | High (dual-port) | World map index, neighbor cache, render buffers |

### Concurrency Model

```
┌──────────────────────────────────────────────────────────┐
│  Full Cores (0–3)           │  Micro-Clusters (3×4=12)   │
│                             │                            │
│  Core 0: Main loop          │  Cluster 0 (cores 4–7):   │
│    - World tick              │    Recipe execution        │
│    - Player interaction     │    (4 parallel generators)  │
│    - TUI rendering          │                            │
│                             │  Cluster 1 (cores 8–11):   │
│  Core 1: Chunk compiler     │    Constraint checking     │
│    - Validation pipeline    │    (4 parallel validators)  │
│    - Canonicalization       │                            │
│    - LOD generation         │  Cluster 2 (cores 12–15):  │
│                             │    Background tasks:       │
│  Core 2: World services     │    - Nav mesh generation   │
│    - Chunk registry         │    - Boundary matching     │
│    - Provenance chain       │    - Collision geometry    │
│    - Checkpoint/commit      │    - Flow simulation       │
│                             │                            │
│  Core 3: Network I/O        │                            │
│    - MMO sync               │                            │
│    - Chunk exchange          │                            │
│    - Player broadcast       │                            │
└──────────────────────────────────────────────────────────┘
```

---

## 3. Geometry Chunk Model

### Chunk Structure

A chunk is a bounded region of world geometry.  All chunks are the same
logical dimensions (16×16 cells × 4 layers deep = 4096 cells) but
contain different geometry depending on their recipe.

```
Chunk Header (64 bytes = 1 tile):
  +0   magic        4 B   "GCK\0"
  +4   version      2 B
  +6   chunk_id     32 B  SHA-3 of (recipe_id || params || geometry)
  +38  recipe_id    8 B   identifies the recipe class
  +46  region_x     2 B   world-space column
  +48  region_y     2 B   world-space row
  +50  layer_mask   1 B   active layers bitmask
  +51  flags        1 B   bit 0: published, bit 1: verified, bit 2: locked
  +52  owner        8 B   owner capability hash (lower 64 bits)
  +60  reserved     4 B

Chunk Geometry (4096 bytes = 64 tiles):
  16 × 16 × 4 layers, each cell = 4 bytes:
    +0  material   u8    (0=void, 1=solid, 2=fluid, 3=gas, 4–63=typed)
    +1  height     u8    (0–255 sub-cell height)
    +2  flags      u8    (bit 0: walkable, bit 1: climbable,
                          bit 2: destructible, bit 3: emissive)
    +3  metadata   u8    (recipe-specific)

Chunk Boundary Contract (64 bytes = 1 tile):
  For each of 4 edges (N, E, S, W), 16 interface cells:
    edge_material[16]   — material at boundary
  Total: 4 × 16 = 64 bytes
  Neighbors must match boundary materials for publication.

Chunk Navigation Mesh (256 bytes = 4 tiles):
  Precomputed pathability:
    walkable_bitmap[64]  — 1 bit per cell (16×16×4 / 4)
    nav_links[16]        — inter-chunk traversal points (each 12 B)
    reserved[0]

Chunk Certificate (128 bytes = 2 tiles):
  +0   cert_type    1 B   (0=publish, 1=transfer, 2=revoke)
  +1   chunk_id     32 B
  +33  recipe_id    8 B
  +41  ruleset_id   8 B    validation ruleset that was used
  +49  boundary_hash 32 B  SHA-3 of boundary contract
  +81  owner_cap    8 B    capability hash of publisher
  +89  timestamp    4 B    world-tick at publication
  +93  signature    32 B   SHA-3(cert_fields || owner_secret)
  +125 reserved     3 B
```

### Total Chunk Size

Header (64) + Geometry (4096) + Boundary (64) + Nav (256) +
Certificate (128) = **4608 bytes** (72 tiles).

Active working set: ~4 chunks loaded in HBW at once = ~18 KiB.
Bank 1 (1 MiB) can hold ~227 chunks for the world map cache.

---

## 4. Recipe System

Recipes are deterministic geometry generators.  A recipe is identified
by a class ID and takes a parameter vector.  Given the same class +
parameters, the recipe always produces identical geometry.

### Recipe Classes

| ID | Name | Description |
|----|------|-------------|
| 0x01 | `TILE-GRID` | Regular tiling: square/hex/triangle fill with material |
| 0x02 | `PERLIN-TERRAIN` | Height field from Perlin-like noise (integer approx) |
| 0x03 | `L-SYSTEM` | Growth rules: branching structures, corridors |
| 0x04 | `VORONOI-CELLS` | Cell partitioning with material assignment |
| 0x05 | `WAVEFORM-COLLAPSE` | Constraint-based tile placement (WFC) |
| 0x06 | `PRIMITIVE-CSG` | Constructive solid geometry from sphere/box/cylinder |
| 0x07 | `FLOW-FIELD` | Fluid simulation seed: sources, sinks, barriers |
| 0x08 | `CAVE-AUTOMATA` | Cellular automata cave generation |
| 0x09 | `DUNGEON-GRAPH` | Room-and-corridor graph generator |
| 0x0A | `CUSTOM` | Player-provided generation code (sandboxed) |

### Recipe Parameter Block (64 bytes)

```
+0   class_id     1 B
+1   seed         4 B    recipe-local seed (derived from chunk position)
+5   density      1 B    fill density (0–255)
+6   roughness    1 B    surface roughness / variation
+7   symmetry     1 B    0=none 1=mirror-x 2=mirror-y 3=4-fold 4=rotational
+8   material_a   1 B    primary material
+9   material_b   1 B    secondary material
+10  material_c   1 B    tertiary material
+11  iterations   1 B    generation iterations (for automata/L-system)
+12  params[52]   52 B   class-specific parameters
```

### Recipe Execution Model

Recipes run on **micro-cores** (sandboxed, cycle-budgeted).  Each
micro-core receives:
- Read: recipe parameter block (64 B)
- Write: chunk geometry output buffer (4096 B)
- R/W: scratchpad (256 B) for working state

The recipe writes each cell's (material, height, flags, metadata) into
the output buffer.  If it exceeds its cycle budget, the generation fails
and the chunk is marked invalid.

Budget: 65536 cycles per recipe execution (configurable).

---

## 5. Validation Layer

The validation pipeline is the mathematical core of the application.
Every chunk must pass all applicable validators before publication.

### Validation Pipeline (8 stages)

```forth
8 PIPELINE validate-pipe
' val-bounds       validate-pipe P.ADD   \ 0: cell values in range
' val-boundary     validate-pipe P.ADD   \ 1: boundary contract check
' val-manifold     validate-pipe P.ADD   \ 2: manifold/topology sanity
' val-pathable     validate-pipe P.ADD   \ 3: traversability check
' val-collision    validate-pipe P.ADD   \ 4: collision geometry valid
' val-flow         validate-pipe P.ADD   \ 5: flow/stability invariants
' val-budget       validate-pipe P.ADD   \ 6: resource budget limits
' val-certificate  validate-pipe P.ADD   \ 7: sign if all pass
```

### Validator Specifications

**Stage 0: Bounds** (`val-bounds`)
- Every cell material ∈ [0, 63]
- Every cell height ∈ [0, 255]
- Cell flags use only defined bits
- No void cells adjacent to fluid without containment
- Tile-accelerated: `B.MIN` / `B.MAX` on geometry buffer

**Stage 1: Boundary Compatibility** (`val-boundary`)
- Extract 4 edges from geometry
- Compare against boundary contract
- If chunk has neighbors, verify edge materials match neighbor's
  opposing edge exactly
- Boundary hash = SHA-3(boundary contract)

**Stage 2: Manifold/Topology** (`val-manifold`)
- No internal voids unreachable from any surface
- Connected components count ≤ max (default 4)
- No degenerate single-cell passages blocked on all sides
- Solid regions form valid 2.5D manifold (no floating cells
  without solid support below, unless flagged as climbable)

**Stage 3: Pathability** (`val-pathable`)
- At least one walkable path exists from each boundary entry
  point to at least one other boundary entry point
- Minimum path width ≥ 1 cell
- No trapped regions (a walkable cell must reach a boundary
  within BFS distance ≤ chunk diameter × 2)
- Generate nav links for inter-chunk traversal

**Stage 4: Collision** (`val-collision`)
- Solid cells form valid collision volumes
- No zero-thickness walls (solid must be ≥ 1 cell thick in
  at least one axis)
- Collision bitmask is consistent with material types
- Destructible cells have valid destruction products

**Stage 5: Flow/Stability** (`val-flow`)
- Fluid cells must be contained (bounded by solid or chunk edge)
- Fluid regions have valid source/sink balance
- Gas cells rise (no gas below solid without containment)
- Structural supports: cantilevers ≤ max overhang (default 3 cells)

**Stage 6: Budget** (`val-budget`)
- Total solid cells ≤ budget (default 75% of chunk volume)
- Total fluid cells ≤ fluid budget (default 25%)
- Emissive cells ≤ emissive budget (default 16 per chunk)
- Nav link count ≤ max (16)
- Geometry complexity score ≤ threshold (cell type entropy × count)

**Stage 7: Certificate** (`val-certificate`)
- If stages 0–6 all pass:
  - Compute chunk_id = SHA-3(recipe_id || params || geometry)
  - Compute boundary_hash = SHA-3(boundary contract)
  - Compute ruleset_id = SHA-3(validation ruleset version)
  - Build certificate, sign with owner capability
  - Set chunk flags: published=1, verified=1

### Validation Result (16 bytes)

```
+0   pass_mask   1 B    bit per stage (8 bits)
+1   fail_stage  1 B    first failing stage (0xFF if all pass)
+2   fail_code   2 B    stage-specific error code
+4   fail_detail 4 B    stage-specific detail (cell index, count, etc.)
+8   cycles_used 4 B    total validation cycles
+12  reserved    4 B
```

---

## 6. World Map and Registry

### World Coordinate System

The world is an unbounded 2D grid of chunk positions.  Each chunk
occupies one (region_x, region_y) slot.  The world map is a sparse
hash table mapping positions to chunk IDs.

### World Map Index (in HBW Bank 3)

Hash table with open addressing, 256 slots:

```
Slot (16 bytes):
  +0   region_x   2 B (signed)
  +2   region_y   2 B (signed)
  +4   chunk_id   8 B (truncated SHA-3)
  +12  flags      1 B (bit 0: occupied, bit 1: loaded, bit 2: dirty)
  +13  lru        1 B (LRU counter for eviction)
  +14  reserved   2 B
```

Total: 256 × 16 = 4096 bytes (64 tiles).

### Chunk Cache

HBW Bank 1 holds up to 4 fully loaded chunks (4 × 4608 = 18432 bytes).
Additional chunks are stored on MP64FS and loaded on demand.

Cache eviction: LRU.  Active chunk (player's current position) is
pinned.  Neighbor chunks are prefetched when player approaches boundary.

---

## 7. Provenance and World History

### World Ledger

A tamper-evident append-only log of all world mutations (chunk
publications, transfers, revocations).

```
Ledger Entry (32 bytes):
  +0   world_tick    4 B
  +4   entry_type    1 B  (0=publish, 1=transfer, 2=revoke, 3=checkpoint)
  +5   chunk_id      8 B  (truncated)
  +13  actor_cap     8 B  (capability hash of actor)
  +21  prev_hash     8 B  (truncated hash of previous entry)
  +29  reserved      3 B
```

Running hash chain: `hash_N = SHA-3(hash_{N-1} || entry_N)`

Ledger ring buffer: 128 entries × 32 bytes = 4096 bytes (64 tiles).

### Checkpoints

Every N world-ticks (default 256), snapshot:
- World map hash (SHA-3 of all occupied map slots)
- Ledger hash chain value
- Active chunk count
- Economy state hash
- CRC32 of loaded chunk geometry

Checkpoint stored in `checkpoint-buf` and periodically saved to MP64FS.

---

## 8. Capabilities and Governance

### Capability Model

Capabilities are unforgeable tokens that grant rights over world
regions.  Implemented as SHA-3 keyed hashes.

```
Capability (32 bytes):
  +0   cap_type      1 B   (0=own, 1=build, 2=edit, 3=delegate, 4=admin)
  +1   region_x      2 B   (target region, or 0xFFFF for wildcard)
  +3   region_y      2 B
  +5   grantor       8 B   (capability hash of grantor)
  +13  grantee       8 B   (public identity hash of grantee)
  +21  expiry        4 B   (world-tick expiry, 0=never)
  +25  flags         1 B   (bit 0: transferable, bit 1: revocable)
  +26  signature     6 B   (truncated SHA-3 MAC)
```

### Capability Operations

| Operation | Requirement |
|-----------|-------------|
| Publish chunk | `build` or `own` capability for target region |
| Edit chunk | `edit` or `own` capability |
| Transfer ownership | `own` capability + delegation |
| Delegate rights | `delegate` or `own` capability |
| Revoke capability | `admin` or original grantor's `own` |

### Region Governance

Regions can have governance rules stored in a per-region config:

```
Region Config (16 bytes):
  +0   region_x      2 B
  +2   region_y      2 B
  +4   owner_cap     8 B
  +12  policy        1 B   (0=open, 1=permissioned, 2=locked)
  +13  build_cost    1 B   (effort cost to publish here)
  +14  reserved      2 B
```

---

## 9. Economy System

### Value Model

Value accrues to geometry based on:
- **Connectivity**: chunks connected to more neighbors score higher
- **Usage**: chunks traversed by more players score higher
- **Performance**: chunks that pass validation with lower budgets
  (more efficient geometry) score higher
- **Adoption**: chunks whose recipes are reused elsewhere score higher

### Chunk Metrics (8 bytes per chunk in world map)

```
+0   connections   1 B   number of valid neighbor connections (0–4)
+1   traversals    2 B   player traversal count (saturating u16)
+3   efficiency    1 B   validation budget utilization (0–255, lower=better)
+4   adoptions     2 B   times this recipe was reused
+6   value_score   2 B   computed composite value
```

### Value Computation

```
value = (connections × 64)
      + (min(traversals, 1000) / 4)
      + ((255 - efficiency) / 2)
      + (min(adoptions, 500) / 2)
```

All integer arithmetic, no floating point.

---

## 10. Gameplay

### Player State (32 bytes)

```
+0   player_id     8 B   (identity hash)
+8   region_x      2 B   (current chunk position)
+10  region_y      2 B
+12  local_x       1 B   (position within chunk, 0–15)
+13  local_y       1 B
+14  local_z       1 B   (layer)
+15  heading       1 B   (0–7)
+16  health        1 B
+17  energy        1 B
+18  inventory     4 B   (bitfield of collected items)
+22  recipes_known 2 B   (bitfield of unlocked recipe classes)
+24  build_energy  2 B   (energy for chunk generation)
+26  score         4 B   (accumulated value from published chunks)
+30  status        1 B   (0=active, 1=building, 2=validating, 3=exploring)
+31  reserved      1 B
```

### Player Actions

| Action | Code | Cost | Description |
|--------|------|------|-------------|
| MOVE | 0x01 | 1 energy | Move 1 cell in heading direction |
| TURN | 0x02 | 0 | Change heading |
| INTERACT | 0x03 | 0 | Interact with cell (pickup, activate) |
| BUILD | 0x04 | varies | Begin chunk generation with recipe |
| VALIDATE | 0x05 | 10 energy | Submit chunk for validation |
| PUBLISH | 0x06 | 50 energy | Publish validated chunk to world |
| TRANSFER | 0x07 | 10 energy | Transfer chunk ownership |
| SCAN | 0x08 | 5 energy | Scan neighbor chunks (boundary info) |
| COMBAT | 0x09 | varies | Attack entity in target cell |

### World Tick (main loop)

```
Each world tick:
  1. Process player input (movement, actions)
  2. Check active build tasks (recipe execution on micro-cores)
  3. Check active validation tasks (validation pipeline)
  4. Process publication queue
  5. Update world services (economy, events, NPCs)
  6. Extend provenance chain
  7. Checkpoint if interval reached
  8. Broadcast state to connected players
  9. Render TUI
```

### Exploration and Combat

- Players explore a persistent world of player-authored chunks
- Mobs spawn in chunks based on recipe type and difficulty
- Combat uses simplified version of arena mechanics (heading-based,
  energy-budgeted actions)
- Death respawns player at their nearest owned chunk
- Live events triggered by world topology changes (new connections
  opening passages, chunk revocations creating voids)

### Dispute Resolution

- Any player can challenge a published chunk's validity
- Challenge triggers full validation replay with the original recipe
  parameters
- If validation fails: chunk revoked, publisher penalized
- If validation passes: challenger pays challenge cost
- Deterministic replay: same recipe + params + ruleset → must produce
  identical geometry and pass identical checks

---

## 11. KDOS Integration

| KDOS Subsystem | GCW Usage |
|----------------|-----------|
| **Buffers** | Chunk geometry, world map, player state, ledger, certificates |
| **HBW Allocator** | Tile-accelerated chunk buffers, validation workspace |
| **Kernels** | Recipe generators, validators, LOD compiler |
| **Pipelines** | Validation pipeline, world tick pipeline |
| **Scheduler/Tasks** | Background compilation, chunk prefetch |
| **Multicore §8.1** | Full-core dispatch for validation, LOD gen |
| **Micro-Cluster §8.8** | Recipe execution, constraint checks |
| **Crypto (SHA-3)** | Chunk IDs, certificates, ledger hash chain |
| **Crypto (CRC)** | Fast checkpoint integrity |
| **TRNG** | Player identity generation (initial only) |
| **Screens/TUI** | World viewer, build UI, chunk inspector, economy dashboard |
| **Files (MP64FS)** | Chunk storage, world save, player profile |
| **Socket API (§17)** | MMO sync, chunk exchange, player broadcast |

### Lock Assignments

| Lock | Owner | Purpose |
|------|-------|---------|
| 0–3 | KDOS | Dictionary, UART, FS, Heap |
| 4 | GCW | World map index (read/modify map slots) |
| 5 | GCW | Ledger append (provenance chain) |
| 6 | GCW | Chunk cache (load/evict chunks) |
| 7 | KDOS | IPI messaging |

---

## 12. File Layout

```
world-secure/
├── KDOS-REFERENCE.md
├── Codefuse Arena/         (separate app)
└── Geochunk Worlds/
    ├── ARCHITECTURE.md     This document
    ├── PROTOCOL.md         Binary network protocol spec
    ├── world.f             Core world engine + chunk model
    ├── recipe.f            Recipe system + generators
    ├── validate.f          Geometry validation pipeline
    ├── provenance.f        Crypto provenance + certificates
    ├── govern.f            Capabilities, governance, economy
    ├── net.f               MMO networking layer
    ├── tui.f               TUI screens
    └── main.f              Entry point + load order
```

Load order: `world.f` → `recipe.f` → `validate.f` → `provenance.f`
→ `govern.f` → `tui.f` → `net.f` → `main.f`

All files are KDOS Forth — loaded via `FSLOAD` on a full core.
