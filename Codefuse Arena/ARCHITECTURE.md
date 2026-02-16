# World-Secure: Bot Arena for Megapad-64

## Design Notes (Application-Level)

This document describes a bot-arena application that runs **on top of
KDOS** as a Forth application.  It uses existing KDOS words (buffers,
kernels, pipelines, scheduler, crypto) and the now-available micro-core
dispatch (KDOS §8.8) and HBW memory allocator (KDOS §1.1).

---

## 1. What It Is

A real-time bot-arena where:

- Each match is an isolated "world" with a fixed-timestep simulation
- 2–4 bots compete on a grid, dispatched to **micro-cores** (scalar-only,
  sandboxed, cycle-budgeted)
- Full cores run tile-accelerated simulation with HBW memory
- Every tick: simulator generates observations → bots return actions →
  simulator advances state
- A match seed (from TRNG) makes everything deterministic and replayable
- The system maintains an event log, periodic checkpoints, and a
  signed match receipt for verification

## 2. Hardware Model (16-Core Heterogeneous SoC)

The arena runs on the Megapad-64's heterogeneous compute fabric:

### Core Types

| Type | Count | Features | Arena Role |
|------|-------|----------|------------|
| **Full (MP64)** | 4 | Tile engine, I-cache, HW multiplier, FP16 | Simulation, obs gen, damage calc |
| **Micro (MP64µ)** | 12 (3×4) | Scalar-only, no tile/cache, shift-add mul | Bot execution |

### Memory Banks

| Bank | Size | Bandwidth | Address Range | Arena Use |
|------|------|-----------|---------------|-----------|
| Bank 0 | 1 MiB | Regular (single CPU port) | `0x00_0000` | BIOS, KDOS, stacks, event log, receipts |
| Bank 1 | 1 MiB | High (dual-port: CPU + Tile) | `HBW-BASE` | Arena grid, bot-state, observations |
| Bank 2 | 1 MiB | High (dual-port) | `HBW-BASE + 1M` | Checkpoint data, replay buffers |
| Bank 3 | 1 MiB | High (dual-port) | `HBW-BASE + 2M` | Future: concurrent matches, expanded grid |

### Key BIOS Words

| Word | Stack | Description |
|------|-------|-------------|
| `MICRO?` | `( -- flag )` | Am I on a micro-core? |
| `N-FULL` | `( -- n )` | Number of full cores (4) |
| `HBW-BASE` | `( -- addr )` | Start of HBW region |
| `HBW-SIZE` | `( -- n )` | Total HBW bytes |
| `CLUSTER-EN!` | `( mask -- )` | Enable micro-core clusters |
| `SPAD` | `( -- addr )` | Per-core scratchpad address |
| `CORE-TYPE@` | CSR read | 0=full, 1=micro |

## 3. KDOS Integration

The arena is a KDOS application — a set of Forth words loaded from
`.f` files via `FSLOAD`.  It builds on existing KDOS subsystems:

| KDOS Subsystem | Arena Usage |
|----------------|-------------|
| **Buffers** | World grid, bot states, observations, actions, event log, checkpoints |
| **HBW Allocator (§1.1)** | Tile-accelerated buffers in high-BW memory banks |
| **Kernels** | Observation generation (tile-accelerated), damage calculation, scoring |
| **Pipelines** | Per-tick simulation pipeline (observe → dispatch → collect → resolve → advance) |
| **Scheduler/Tasks** | Match lifecycle, tournament queue |
| **Multicore §8.1** | Full-core dispatch (CORE-RUN), synchronization (BARRIER), shared state locking |
| **Micro-Cluster §8.8** | Bot dispatch (UCORE-RUN), sandboxing (UCORE-SANDBOX!), budgets (UCORE-BUDGET!) |
| **Crypto (SHA-3)** | Seed commitment, event hashing, state root, code hashing |
| **Crypto (CRC)** | Fast checkpoint integrity checks |
| **TRNG** | Match seed generation (pre-match only) |
| **Screens/TUI** | Arena viewer, bot status, event log, replay controls |
| **Files (MP64FS)** | Bot code storage, match receipts, replays |
| **Socket API (§17)** | TCP control + UDP spectator server |

### Concurrency Model (16-Core Heterogeneous)

```
┌─────────────────────────────────────────────────────────┐
│  Full Cores (0–3)          │  Micro-Clusters (3×4=12)   │
│                            │                            │
│  Core 0: Reserved          │  Cluster 0 (cores 4–7):   │
│    (BIOS/KDOS/system)      │    Bot 0 → core 4          │
│                            │    Bot 1 → core 5          │
│                            │    Bot 2 → core 6          │
│                            │    Bot 3 → core 7          │
│  Core 1: Main loop         │                            │
│    - Tick orchestration    │  Cluster 1 (cores 8–11):   │
│    - TUI rendering         │    (future: match 2 bots)  │
│    - Match lifecycle       │                            │
│                            │                            │
│  Core 2: Tile acceleration │  Cluster 2 (cores 12–15):  │
│    - Observation gen       │    (spare / tournament)    │
│    - B.SUM/B.ADD ops       │                            │
│    - Event log hashing     │                            │
│                            │                            │
│  Core 3: Network I/O       │                            │
│    - Spectator broadcast   │                            │
│    - TCP client handling   │                            │
└─────────────────────────────────────────────────────────┘
```

**Dispatch flow per tick:**
1. Core 2 generates observations (tile-accelerated via HBW)
2. Core 1 dispatches bot XTs to micro-cores 4–7 via `UCORE-RUN`
3. Micro-cores execute bots within sandbox + budget limits
4. Core 1 calls `CLUSTER-WAIT` to collect all results
5. Core 1 resolves actions sequentially (deterministic order)
6. Core 2 extends hash chain in parallel
7. Core 3 broadcasts tick state to spectators

**Memory isolation:**
- `UCORE-SANDBOX!` restricts each bot's address range to:
  - Read: its own observation buffer (64 bytes in HBW)
  - Write: its own action slot (2 bytes in action buffer)
  - Read/Write: its scratchpad (`SPAD`, 256 bytes)
- Access outside sandbox → bus fault → bot gets `STATUS=2` (timeout)
- Compute budget via `UCORE-BUDGET!` → exceeded → forced WAIT action

### Lock Assignments

| Lock | Owner | Purpose |
|------|-------|---------|
| 0 | KDOS | Dictionary |
| 1 | KDOS | UART output |
| 2 | KDOS | Filesystem |
| 3 | KDOS | Heap allocator |
| 4 | Arena | Arena state (grid + bot-state during resolve) |
| 5 | Arena | Event log (append events from any core) |
| 6 | Arena | Action buffer (bots write, simulator reads) |
| 7 | KDOS | IPI messaging |

---

## 4. Arena Game Design

### Grid Combat

- **Grid**: 32×32 cells (1024 bytes = 16 tiles), wrapping (toroidal)
- **Bots**: 2–4 per match
- **Ticks**: Fixed timestep; configurable match length (default 3600)
- **Per-tick compute budget**: Each bot gets bounded cycles (enforced
  by whatever KDOS dispatch mechanism exists)

### Cell Types

| Value | Meaning |
|-------|---------|
| 0 | Empty |
| 1 | Wall |
| 2–9 | Bot presence |
| 10 | Projectile |
| 11 | Health pack |
| 12 | Energy pack |

### Bot State (16 bytes per bot, 4 bots = 64 bytes = 1 tile)

| Field | Size | Description |
|-------|------|-------------|
| x, y | 2 B | Grid position |
| heading | 1 B | Direction (0–7, N through NW) |
| health | 1 B | Hit points |
| energy | 1 B | Action resource |
| shield | 1 B | Damage absorption |
| score | 2 B | Accumulated score |
| kills | 1 B | Kill count |
| status | 1 B | 0=alive, 1=dead, 2=timeout |
| code_hash | 2 B | SHA-3 of bot code (lower 16 bits) |
| compute_used | 2 B | Cycles consumed this tick |
| mem_used | 2 B | Bot RAM in use |

### Actions (2 bytes: action code + parameter)

| Action | Code | Param | Energy |
|--------|------|-------|--------|
| WAIT | 0 | — | 0 |
| MOVE_FWD | 1 | speed 1–2 | 1/cell |
| TURN_LEFT | 2 | steps 1–7 | 0 |
| TURN_RIGHT | 3 | steps 1–7 | 0 |
| FIRE | 4 | power 1–3 | 10×power |
| SHIELD_UP | 5 | strength 1–3 | 5×strength |
| SCAN | 6 | range 1–16 | 2 |

Invalid or late action → WAIT (fail-safe).

### Observation (64 bytes = 1 tile per bot)

```
+0    local_view[5][5]    25 B — 5×5 grid centered on bot
+25   self_health          1 B
+26   self_energy          1 B
+27   self_shield          1 B
+28   self_heading         1 B
+29   self_x, self_y       2 B
+31   alive_count          1 B
+32   radar[4]             8 B — nearest 4 bots: dist + heading
+40   proj_radar[4]        8 B — nearest 4 projectiles: dist + heading
+48   tick_number          2 B (u16 LE)
+50   max_ticks            2 B
+52   own_score            4 B (u32 LE)
+56   compute_remaining    2 B — budget left
+58   reserved             6 B — pad to 64
```

Exactly one tile — allows tile-accelerated observation generation.

### Tick Order (deterministic)

1. Generate observations (one per alive bot)
2. Dispatch observations to bot micro-cores, collect actions
3. Validate actions (bounds, energy, legality)
4. Resolve in bot-index order:
   a. Movements + collision
   b. Turns
   c. Fires → create projectiles
   d. Shields
   e. Scans
5. Advance existing projectiles, check hits
6. Apply damage
7. Spawn powerups (PRNG-driven)
8. Regenerate energy
9. Check win condition
10. Append events to log
11. Checkpoint if interval reached

---

## 5. Determinism and Seed System

### PRNG: xoshiro256**

State: 4 × u64 = 32 bytes.  Pure integer ops (no FP), deterministic
on all platforms, efficient on MP64's scalar ALU.

### Seed Lifecycle

```
Pre-match:
  1. RANDOM (TRNG) → 32 bytes → match_seed
  2. HASH (SHA-3) match_seed → seed_commitment
  3. Publish seed_commitment

Match:
  4. Derive PRNG state from match_seed (via SHA-3 domain separation)
  5. All in-match randomness comes from PRNG — never TRNG

Post-match:
  6. Reveal match_seed
  7. Verifier checks SHA-3(match_seed) == seed_commitment
  8. Verifier replays with match_seed → must get identical outcomes
```

### PRNG Seeding

```
SHA-3(match_seed || "xoshiro-init-0") → s[0], s[1]
SHA-3(match_seed || "xoshiro-init-1") → s[2], s[3]
```

### What Uses PRNG (never TRNG during match)

- Wall placement at match start
- Bot spawn positions
- Powerup spawn timing/location
- Any tie-breaking

---

## 6. Integrity System

### Event Log

KDOS buffer, ring of 8-byte entries:

```
+0  tick       u16
+2  bot_id     u8
+3  event_type u8
+4  data       4 bytes

Types: ACTION, DAMAGE, KILL, SPAWN, PICKUP, TIMEOUT, COLLISION, CHECKPOINT
```

Running hash chain: `hash_N = SHA-3(hash_{N-1} || event_N)`

### Checkpoints

Every N ticks (e.g., 60), snapshot world state into a checkpoint buffer.
Includes grid, bot states, projectiles, PRNG state, tick number, and
CRC32 of event log so far.  Stored in a ring buffer (KDOS buffer).

### Match Receipt (256 bytes)

Generated at match end.  Contains:

- Match ID (from TRNG)
- Seed commitment + seed reveal
- Match parameters
- Bot code hashes (SHA-3, truncated)
- Final scores and winner
- State root: SHA-3 of final world state
- Event root: final event hash chain value
- Checkpoint root: SHA-3 of all checkpoints

Saved to MP64FS as a file.

### Verification

Anyone with the receipt + bot code can replay the match and verify
all roots match.  Works on-device or externally (Python emulator).

---

## 7. Bot Sandbox

Bots run on **micro-cores** (MP64µ), which are scalar-only — no tile
engine, no I-cache.  This provides hardware-level enforcement: bots
cannot execute tile/MEX instructions even if they try.

### Memory Isolation

The arena uses `UCORE-SANDBOX!` to restrict each micro-core's address
space before dispatch.  Each bot sees only:

| Region | Access | Size | Content |
|--------|--------|------|---------|
| Observation | Read | 64 B | Bot's HBW observation tile |
| Action slot | Write | 2 B | Action code + parameter |
| Scratchpad (`SPAD`) | R/W | 256 B | Bot-local working memory |

Access outside the sandbox → bus fault → `STATUS=2` (timeout).

### Compute Budget

`UCORE-BUDGET! ( cycles core -- )` sets a per-dispatch cycle limit.
If the bot exceeds its budget, the micro-core halts and
`UCORE-STATUS` returns `2` (timeout).  The arena treats this as WAIT.

Default budget: 4096 cycles per tick.

### Bot Runtime Vocabulary

The arena loads a small vocabulary into each micro-core's scratchpad.
These words are the **only** callable interface:

| Word | Stack | Description |
|------|-------|-------------|
| `OBS@` | `( off -- byte )` | Read observation byte |
| `OBS-HEALTH` | `( -- n )` | Self health |
| `OBS-ENERGY` | `( -- n )` | Self energy |
| `OBS-CELL` | `( dx dy -- cell )` | Local view cell |
| `OBS-RADAR` | `( idx -- dist hdg )` | Radar entry |
| `OBS-TICK` | `( -- n )` | Current tick |
| `ACT!` | `( action param -- )` | Set action |
| `ACT-WAIT` | `( -- )` | Do nothing |
| `ACT-MOVE` | `( speed -- )` | Move forward |
| `ACT-FIRE` | `( power -- )` | Fire projectile |
| `ACT-SHIELD` | `( str -- )` | Raise shield |
| `ACT-SCAN` | `( range -- )` | Scan surroundings |
| `RNG` | `( -- n )` | Bot-local PRNG (deterministic) |

### What a Bot Cannot Do

- Access any KDOS or BIOS words (not in vocabulary)
- Access memory outside its sandbox (hardware-enforced)
- Execute tile/MEX instructions (micro-cores are scalar-only)
- Load code at runtime (no dictionary access)
- Communicate with other bots (disjoint sandboxes)

### Bot Format

A bot is a flat subroutine-threaded binary with a small header:

```
+0   magic       4 B    \ 'BOT\0'
+4   name        16 B   \ null-padded ASCII name
+20  version     2 B    \ format version
+22  code_size   2 B    \ bytes of code following header
+24  entry_off   2 B    \ offset to entry word (relative to +32)
+26  reserved    6 B
+32  code[]      ...    \ subroutine-threaded body
```

The arena computes `SHA-3(code[])` for the code hash stored in bot
state and match receipts.

---

## 8. TUI Viewer

Extends KDOS screen system (reuses SCREENS framework, ANSI primitives):

- **Arena screen**: Grid view with bot markers, stats sidebar
- **Bot screen**: Per-bot detail (health, energy, last action, compute used)
- **Log screen**: Scrollable event log
- **Debug screen**: Observation hex dump, PRNG state, budget breakdown
- **Replay screen**: Replay controls (step, run, verify)

---

## 9. Open Questions

- **Concurrent matches**: Clusters 1–2 are available.  Running two
  simultaneous matches requires duplicating arena state in separate
  HBW regions — feasible but adds scheduling complexity.
- **Bot code loading**: How does the arena get subroutine-threaded
  binaries onto micro-core memory?  Current plan: load from MP64FS
  into HBW, then `UCORE-RUN` with entry address.
- **Elo rating persistence**: Store ratings in MP64FS between sessions?
  Or just keep in RAM for the current tournament?
- **Cross-device tournaments**: CHALLENGE protocol in `net.f` is
  defined but untested.  Need handshake + bot transfer protocol.

### 9.1 Tournament Configuration

Tournament styles are a compile-time or pre-match configuration.
The arena stores a `TOURNAMENT-CFG` structure:

```
+0  style      u8    \ 0=FFA 1=RoundRobin 2=SingleElim 3=DoubleElim 4=Swiss
+1  entrants   u8    \ total registered bots (max 32)
+2  bots/match u8    \ 2–4
+3  match-len  u16   \ ticks per match (default 3600)
+5  rounds     u8    \ for Swiss: total rounds
+6  bo-count   u8    \ best-of count (1, 3, 5)
+7  flags      u8    \ bit 0: allow rematches, bit 1: save replays
```

**Styles**:

| Style | Description |
|-------|-------------|
| FFA (0) | One big match with all entrants (up to 4). Quick exhibition. |
| Round-Robin (1) | Every pair plays once. `C(n,k)` matches. Good for ≤8 bots. |
| Single Elimination (2) | Bracket, losers out. Power-of-2 seeded by rating or random. |
| Double Elimination (3) | Bracket with losers' bracket. More forgiving. |
| Swiss (4) | Fixed rounds, pair by score each round. Best for larger pools. |

**Matchmaking** (each style):

- **Round-Robin**: Precompute all pairs → queue as KDOS tasks.
- **Single/Double Elim**: Bracket array, winner of match N feeds
  slot in next round.  Bracket is `2×entrants` cells.
- **Swiss**: Each round, sort by score, pair adjacent.  Avoid
  re-pairing (track in a bitmap).

**Leaderboard**:

Per-bot stats array (8 bytes per bot):
```
+0  wins     u16
+2  losses   u16
+4  draws    u16
+6  score    u16   \ accumulated match score
```

Rating system: optionally compute Elo-like rating after each match.
`new_rating = old + K × (actual - expected)` where K=32 and
`expected = 1 / (1 + 10^((opp - self) / 400))`.  Integer-only
approximation feasible.

---

## 10. File Layout

```
world-secure/
├── KDOS-REFERENCE.md       \ Annotated KDOS word reference
└── Codefuse Arena/
    ├── ARCHITECTURE.md     \ This document
    ├── PROTOCOL.md         \ Binary network protocol spec
    ├── arena.f             \ Core simulation engine
    ├── net.f               \ TCP control + UDP spectator server
    ├── tui.f               \ Extended TUI screens
    └── replay.f            \ Match replay system
```

Load order: `arena.f` → `tui.f` → `net.f` → `replay.f`

All files are KDOS Forth — loaded via `FSLOAD` on a full core.
