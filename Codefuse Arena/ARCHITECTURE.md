# World-Secure: Bot Arena for Megapad-64

## Design Notes (Application-Level)

This document describes a bot-arena application that runs **on top of
KDOS** as a Forth application.  It uses existing KDOS words (buffers,
kernels, pipelines, scheduler, crypto) and future KDOS words for
micro-core dispatch (TBD — not yet in emulator or KDOS).

This is an ideas document, not a final spec.  The emulator and KDOS
need to catch up with micro-core support before full implementation.

---

## 1. What It Is

A real-time bot-arena where:

- Each match is an isolated "world" with a fixed-timestep simulation
- 2–4 bots compete on a grid, dispatched to available cores
  (assignment depends on active worlds and core availability — not
  necessarily 1 bot per micro-core)
- Every tick: simulator generates observations → bots return actions →
  simulator advances state
- A match seed (from TRNG) makes everything deterministic and replayable
- The system maintains an event log, periodic checkpoints, and a
  signed match receipt for verification

## 2. KDOS Integration

The arena is a KDOS application — a set of Forth words loaded from a
`.f` file via `FSLOAD`.  It builds on existing KDOS subsystems:

| KDOS Subsystem | Arena Usage |
|----------------|-------------|
| **Buffers** | World grid, bot states, observations, actions, event log, checkpoints |
| **Kernels** | Observation generation (tile-accelerated), damage calculation, scoring |
| **Pipelines** | Per-tick simulation pipeline (observe → dispatch → collect → resolve → advance) |
| **Scheduler/Tasks** | Match lifecycle, tournament queue |
| **Multicore §8.1–§8.7** | Bot dispatch (CORE-RUN), synchronization (BARRIER), shared state locking |
| **Crypto (SHA-3)** | Seed commitment, event hashing, state root, code hashing |
| **Crypto (CRC)** | Fast checkpoint integrity checks |
| **TRNG** | Match seed generation (pre-match only) |
| **Screens/TUI** | Arena viewer, bot status, event log, replay controls |
| **Files (MP64FS)** | Bot code storage, match receipts, replays |

### Concurrency Model (Current Hardware)

KDOS multicore is usable today with 4 major cores:
- **Dispatch**: `CORE-RUN ( xt core -- )` sends bot XT to a secondary core
- **Sync**: `BARRIER` / `ALL-CORES-WAIT` synchronizes at tick boundaries
- **Locking**: `LOCK`/`UNLOCK` for shared buffers; `WITH-LOCK` for RAII style
- **No memory isolation**: all cores see all RAM; sandbox is software-enforced
- Arena-specific locks: 4=arena-state, 5=event-log, 6=action-buffer
  (locks 0–3 and 7 are reserved by KDOS)

See [KDOS-REFERENCE.md](KDOS-REFERENCE.md) for full annotated word list.

### Micro-Core Dispatch (TBD)

The arena will dispatch bot code to micro-cores.  The exact KDOS words
for this don't exist yet.  When they do, they'll presumably look
something like the existing `CORE-RUN` / `CORE-WAIT` pattern but with
the ability to:

- Select a micro-core specifically (not a major core)
- Restrict the dispatched code's memory access to a sandbox region
- Set a compute budget (cycle limit) with automatic timeout
- Detect whether the dispatched code completed or was killed

**We don't design around specific words here** — just note that this
capability is needed and will come from KDOS multicore dispatch
extensions.

---

## 3. Arena Game Design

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

## 4. Determinism and Seed System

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

## 5. Integrity System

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

## 6. Bot Sandbox

### What a Bot Can Do

A bot is a small Forth program that runs on a micro-core.  It receives
a 64-byte observation, runs its logic, and outputs a 2-byte action.

The bot has access to a small runtime vocabulary (provided by the
arena, not BIOS or KDOS):

| Word | Effect | Description |
|------|--------|-------------|
| OBS@ | ( off -- byte ) | Read observation byte |
| OBS-HEALTH | ( -- n ) | Self health |
| OBS-ENERGY | ( -- n ) | Self energy |
| OBS-CELL | ( dx dy -- cell ) | Local view cell |
| OBS-RADAR | ( idx -- dist hdg ) | Radar entry |
| OBS-TICK | ( -- n ) | Current tick |
| ACT! | ( action param -- ) | Set action |
| ACT-WAIT | ( -- ) | Do nothing |
| ACT-MOVE | ( speed -- ) | Move forward |
| ACT-FIRE | ( power -- ) | Fire projectile |
| ACT-SHIELD | ( str -- ) | Raise shield |
| RNG | ( -- n ) | Bot-local PRNG |

### What a Bot Cannot Do

- Access any KDOS or BIOS words
- Access memory outside its sandbox
- Execute tile/MEX instructions (micro-cores are scalar-only)
- Load code at runtime
- Communicate with other bots

### Bot Format

TBD — depends on how micro-core code loading works in KDOS.  Likely
a flat binary with a small header (magic, name, entry offset).

---

## 7. TUI Viewer

Extends KDOS screen system (reuses SCREENS framework, ANSI primitives):

- **Arena screen**: Grid view with bot markers, stats sidebar
- **Bot screen**: Per-bot detail (health, energy, last action, compute used)
- **Log screen**: Scrollable event log
- **Debug screen**: Observation hex dump, PRNG state, budget breakdown
- **Replay screen**: Replay controls (step, run, verify)

---

## 8. Open Questions / TBD

- **Micro-core dispatch words**: What KDOS words will exist for
  running code on micro-cores with sandboxing and budget limits?
- **Memory sandboxing**: KDOS has NO per-core memory isolation.
  All cores share a flat address space.  Protection is convention +
  spinlocks only.  True bot sandboxing requires either a restricted
  vocabulary (trust model), a bytecode interpreter with memory
  validation, or future micro-core HW restrictions.
- **Bot code format**: How are Forth words compiled for micro-cores?
  Subroutine-threaded binary?  Behavior graph?
- **Concurrent matches**: With more micro-cores, can we run multiple
  matches simultaneously?
- **Spectator mode**: Stream match state to a remote viewer via NIC
  data ports?
- **Tournament system**: See §8.1 below.

### 8.1 Tournament Configuration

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

## 9. What Can Be Built Now

Even without micro-core support, the following can be prototyped
using the current emulator + KDOS:

1. **World simulation** — grid, bots, tick loop, PRNG, all on major core
2. **Observation generation** — tile-accelerated with existing buffer ops
3. **Event log and checkpoints** — KDOS buffers + SHA-3/CRC
4. **Seed commit/reveal** — TRNG + SHA-3 words already exist
5. **Match receipt generation** — SHA-3 hashing of state
6. **TUI viewer** — existing SCREENS framework
7. **Simulated bots** — run bot logic as regular Forth words on the
   main core (not sandboxed, not on micro-cores) as stand-ins until
   micro-core dispatch exists

This gives us the full game loop and integrity system testable today,
with micro-core sandboxing as a drop-in upgrade later.
