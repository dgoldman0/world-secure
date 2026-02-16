# KDOS / BIOS Word Reference — Arena-Annotated

Words from the Megapad-64 BIOS v1.0 (291 words) and KDOS v1.1 (653 colon
defs) relevant to the World-Secure bot arena.  Organized by how the
arena will use them, not by KDOS section number.

Legend:
- **★ CORE** — essential to minimal arena prototype
- **◆ USEFUL** — used for production features
- **○ CONTEXT** — good to know, not directly used

---

## 1. Memory & Variables

### BIOS

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `@` | `( addr -- x )` | Fetch cell (8 B) | ★ read bot/world state |
| `!` | `( x addr -- )` | Store cell | ★ write bot/world state |
| `C@` | `( addr -- c )` | Fetch byte | ★ grid cell reads |
| `C!` | `( c addr -- )` | Store byte | ★ grid cell writes |
| `W@` | `( addr -- u16 )` | Fetch 16-bit | ◆ tick counter, scores |
| `W!` | `( u16 addr -- )` | Store 16-bit | ◆ tick counter, scores |
| `HERE` | `( -- addr )` | Dictionary pointer | ○ memory budget checks |
| `,` | `( x -- )` | Compile cell | ○ static tables |
| `C,` | `( c -- )` | Compile byte | ○ static tables |
| `ALLOT` | `( n -- )` | Reserve n bytes | ★ arena data structures |
| `CMOVE` | `( src dst n -- )` | Copy bytes fwd | ★ observation copy |
| `MOVE` | `( src dst n -- )` | Copy bytes safe | ★ buffer copy |
| `FILL` | `( addr n c -- )` | Fill bytes | ★ grid init |
| `ERASE` | `( addr n -- )` | Zero bytes | ★ clear state |
| `DUMP` | `( addr n -- )` | Hex dump | ◆ debug screens |
| `TALIGN` | `( -- )` | Align to 64 B | ★ tile-aligned buffers |
| `VARIABLE` | `( "name" -- )` | Create variable | ★ arena state vars |
| `CONSTANT` | `( x "name" -- )` | Create constant | ★ config constants |
| `VALUE` | `( x "name" -- )` | Create value | ◆ mutable config |
| `TO` | `( x "name" -- )` | Update value | ◆ mutable config |
| `CREATE` | `( "name" -- )` | Create w/ data field | ★ static arrays |

### KDOS §1.1 — Heap Allocator

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `ALLOCATE` | `( u -- addr ior )` | Heap alloc | ◆ dynamic match data |
| `FREE` | `( addr -- )` | Free block | ◆ match cleanup |
| `RESIZE` | `( addr u -- addr' ior )` | Resize block | ○ rarely needed |
| `HEAP-FREE-BYTES` | `( -- n )` | Free heap | ◆ resource monitoring |
| `.HEAP` | `( -- )` | Heap stats | ◆ dashboard |
| `MEM-SIZE` | `( -- n )` | Total RAM (bytes) | ○ capacity checks |

---

## 2. Arithmetic / Logic / Comparison

### BIOS

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `+` `-` `*` `/` `MOD` | standard | Arithmetic | ★ everywhere |
| `/MOD` | `( a b -- rem quot )` | Div+mod | ★ grid wrapping |
| `NEGATE` `ABS` | standard | Sign ops | ◆ damage calc |
| `MIN` `MAX` | `( a b -- n )` | Bound values | ★ clamp health/energy |
| `1+` `1-` `2+` `2-` | standard | Inc/dec | ★ loop counters |
| `CELLS` | `( n -- n*8 )` | Cell scale | ★ table indexing |
| `CELL+` | `( a -- a+8 )` | Advance cell | ★ table walks |
| `AND` `OR` `XOR` `INVERT` | standard | Bitwise | ★ action encoding |
| `LSHIFT` `RSHIFT` | `( x n -- y )` | Bit shifts | ★ PRNG |
| `=` `<>` `<` `>` `<=` `>=` | `( a b -- flag )` | Compare | ★ everywhere |
| `U<` `U>` | `( a b -- flag )` | Unsigned compare | ◆ address compare |
| `0=` `0<>` `0<` `0>` | `( x -- flag )` | Test zero/sign | ★ conditionals |
| `WITHIN` | `( x lo hi -- flag )` | Range check | ★ bounds validation |
| `DEPTH` | `( -- n )` | Stack depth | ◆ sandbox checks |

---

## 3. Control Flow

### BIOS

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `IF` `ELSE` `THEN` | standard | Conditional | ★ game logic |
| `BEGIN` `UNTIL` | standard | Loop until true | ★ tick loop |
| `BEGIN` `WHILE` `REPEAT` | standard | Loop while true | ★ wait loops |
| `BEGIN` `AGAIN` | standard | Infinite loop | ◆ main event loop |
| `DO` `LOOP` `+LOOP` | standard | Counted loop | ★ grid iteration |
| `I` `J` | `( -- n )` | Loop index | ★ grid coords |
| `LEAVE` | `( -- )` | Exit loop | ◆ early break |
| `:` `;` | — | Define word | ★ everything |
| `EXECUTE` | `( xt -- )` | Run XT | ★ bot dispatch |
| `'` | `( "name" -- xt )` | Get XT | ★ bot registration |

### KDOS §1.2 — Exception Handling

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `CATCH` | `( xt -- exc\|0 )` | Try/catch | ★ bot crash recovery |
| `THROW` | `( n -- )` | Throw exception | ★ sandbox violations |

---

## 4. I/O & Strings

### BIOS

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `EMIT` | `( c -- )` | Print char | ★ TUI |
| `CR` | `( -- )` | Newline | ★ TUI |
| `.` | `( n -- )` | Print number | ★ debug/TUI |
| `U.` | `( u -- )` | Print unsigned | ◆ tick/score display |
| `SPACE` `SPACES` | print spaces | Formatting | ◆ TUI layout |
| `TYPE` | `( addr n -- )` | Print string | ★ TUI |
| `.S` | `( -- )` | Dump stack | ◆ debug |
| `KEY` | `( -- c )` | Wait for key | ★ TUI input |
| `KEY?` | `( -- flag )` | Key available? | ★ non-blocking input |
| `S"` | `( -- addr len )` | String literal | ★ messages |
| `."` | — | Print literal | ★ messages |
| `HEX` `DECIMAL` | `( -- )` | Set base | ◆ hex display |
| `CYCLES` | `( -- u )` | Cycle counter | ★ timing/budgets |
| `MS` | `( n -- )` | Delay ms | ◆ pacing |
| `COMPARE` | `( a1 n1 a2 n2 -- r )` | String compare | ◆ name lookups |

### KDOS §1 — Utilities

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `.R` | `( n w -- )` | Right-justify print | ◆ TUI columns |
| `SAMESTR?` | `( a1 a2 max -- flag )` | String match | ○ lookups |
| `PARSE-NAME` | `( "name" -- )` | Parse word | ◆ command parsing |
| `NEEDS` | `( n -- )` | Stack guard | ◆ debug |
| `ASSERT` | `( flag -- )` | Assert | ★ invariant checks |

---

## 5. Buffers (KDOS §2–§3) — ★ CORE for arena

Buffers are tile-aligned (64 B) data containers.  All arena data
structures (grid, bot state, observations, logs) will be buffers.

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `BUFFER` | `( type w len "name" -- )` | Create buffer | ★ all arena state |
| `B.TYPE` | `( desc -- type )` | Buffer type | ○ introspection |
| `B.WIDTH` | `( desc -- w )` | Element width | ○ introspection |
| `B.LEN` | `( desc -- len )` | Element count | ★ bounds checks |
| `B.DATA` | `( desc -- addr )` | Data pointer | ★ direct access |
| `B.BYTES` | `( desc -- n )` | Total bytes | ★ copy/hash ops |
| `B.TILES` | `( desc -- n )` | Tile count | ◆ tile-accel ops |
| `B.FILL` | `( byte desc -- )` | Fill buffer | ★ init/clear |
| `B.ZERO` | `( desc -- )` | Zero buffer | ★ init/clear |
| `B.INFO` | `( desc -- )` | Print info | ◆ debug |
| `B.PREVIEW` | `( desc -- )` | Hex dump tile | ◆ debug |
| `BUFFERS` | `( -- )` | List buffers | ◆ dashboard |

### Tile-Accelerated Ops (§3) — 64-lane SIMD

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `B.SUM` | `( desc -- n )` | Sum all bytes | ◆ stats/diagnostics |
| `B.MIN` | `( desc -- n )` | Min byte | ◆ stats |
| `B.MAX` | `( desc -- n )` | Max byte | ◆ stats |
| `B.ADD` | `( s1 s2 dst -- )` | Element-wise add | ◆ tile-accel game ops |
| `B.SUB` | `( s1 s2 dst -- )` | Element-wise sub | ◆ tile-accel game ops |

**Arena buffer plan:**
```
\ === High-BW bank (tile-accelerated, dual-port) ===
0 1 1024 HBW-BUFFER arena-grid     \ 32×32 cells (16 tiles) — tile-accel obs gen
0 1   64 HBW-BUFFER bot-state      \ 4×16 B = 1 tile — tile-accel stats
0 1   64 HBW-BUFFER obs-buf-0      \ observation bot 0 (1 tile)
0 1   64 HBW-BUFFER obs-buf-1
0 1   64 HBW-BUFFER obs-buf-2
0 1   64 HBW-BUFFER obs-buf-3

\ === Regular-BW bank 0 (CPU-only) ===
0 1 4096 BUFFER event-log      \ ring of 8-byte entries (64 tiles)
0 1  256 BUFFER match-receipt   \ 256 bytes (4 tiles)
0 1  128 BUFFER checkpoint-buf  \ periodic snapshots (2 tiles)
0 1   32 BUFFER prng-state      \ xoshiro256** (4 × u64)
0 1   32 BUFFER seed-buf        \ TRNG match seed
0 1   32 BUFFER commit-buf      \ SHA-3 commitment hash
```

HBW-BUFFER is a wrapper that allocates from HBW-BASE region.  Tile
engine directly accesses these through the dual-port path — no bus
contention with CPU.  CPU-only data (event log, receipts, PRNG) stays
in bank 0.

---

## 6. Kernels & Pipelines (KDOS §4–§6) — ◆ USEFUL

Kernels register compute functions with metadata.  The per-tick
simulation is a natural fit for a pipeline.

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `KERNEL` | `( ni no fp fl "name" -- )` | Register kernel | ◆ arena compute kernels |
| `KERNELS` | `( -- )` | List kernels | ◆ dashboard |
| `PIPELINE` | `( cap "name" -- )` | Create pipeline | ★ tick pipeline |
| `P.ADD` | `( xt pipe -- )` | Append step | ★ build tick pipeline |
| `P.RUN` | `( pipe -- )` | Run all steps | ★ run tick |
| `P.CLEAR` | `( pipe -- )` | Reset pipeline | ◆ reconfigure |
| `BENCH` | `( xt -- cycles )` | Time word | ◆ compute budgets |
| `.BENCH` | `( xt -- )` | Time + print | ◆ profiling |
| `P.BENCH` | `( pipe -- )` | Time each step | ◆ profiling |

### KDOS §1.1 — HBW Allocator

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `HBW-ALLOC` | `( u -- addr ior )` | Allocate from high-BW banks | ★ tile-accel arena data |
| `HBW-FREE` | `( addr -- )` | Free HBW block | ◆ match cleanup |
| `HBW-FREE-BYTES` | `( -- n )` | Free bytes in HBW region | ◆ capacity checks |
| `.HBW` | `( -- )` | Print HBW allocator stats | ◆ dashboard |

**Arena HBW plan:** All tile-accelerated data (grid, observations,
bot-state) lives in HBW banks for dual-port tile engine access.
Regular-BW bank 0 keeps BIOS/OS/stacks/dictionary. Code, event log,
and receipts can stay in bank 0 since they're CPU-only.

**Arena pipeline:**
```forth
8 PIPELINE tick-pipe
' gen-observations    tick-pipe P.ADD   \ step 0
' dispatch-bots       tick-pipe P.ADD   \ step 1
' collect-actions     tick-pipe P.ADD   \ step 2
' validate-actions    tick-pipe P.ADD   \ step 3
' resolve-actions     tick-pipe P.ADD   \ step 4
' advance-projectiles tick-pipe P.ADD   \ step 5
' apply-damage        tick-pipe P.ADD   \ step 6
' post-tick           tick-pipe P.ADD   \ step 7
```

---

## 7. Scheduler & Tasks (KDOS §8) — ◆ USEFUL

Cooperative round-robin scheduler with 8 task slots.

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `TASK` | `( xt pri "name" -- )` | Create task | ◆ match lifecycle |
| `SPAWN` | `( xt -- )` | Anonymous task | ◆ quick jobs |
| `BG` | `( xt -- )` | Spawn + schedule | ◆ background jobs |
| `SCHEDULE` | `( -- )` | Run ready tasks | ◆ tournament queue |
| `YIELD` | `( -- )` | Cooperative yield | ◆ long matches |
| `YIELD?` | `( -- )` | Preemption check | ◆ in tick loop |
| `KILL` | `( tdesc -- )` | Cancel task | ◆ abort match |
| `RESTART` | `( tdesc -- )` | Reset to READY | ◆ restart match |
| `TASKS` | `( -- )` | List tasks | ◆ dashboard |
| `PREEMPT-ON` | `( -- )` | Timer preemption | ◆ fairness |
| `PREEMPT-OFF` | `( -- )` | Disable preemption | ○ |

---

## 8. Multicore (BIOS + KDOS §8.1–§8.7) — ★ CORE for concurrency

### BIOS Multicore Primitives

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `COREID` | `( -- n )` | This core's ID | ★ identity |
| `NCORES` | `( -- n )` | Hardware core count | ★ dispatch logic |
| `WAKE-CORE` | `( xt core -- )` | IPI dispatch | ○ low-level |
| `CORE-STATUS` | `( core -- n )` | Core busy? | ★ polling |
| `SPIN@` | `( n -- flag )` | Try acquire spinlock | ○ low-level |
| `SPIN!` | `( n -- )` | Release spinlock | ○ low-level |
| `IPI-SEND` | `( xt core -- )` | Raw IPI | ○ low-level |
| `MBOX!` `MBOX@` | mailbox r/w | Mailbox data | ○ low-level |

### BIOS Micro-Core / HBW Primitives

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `CLUSTER-EN!` | `( mask -- )` | Enable/disable micro-core clusters (bitmask) | ★ activate bot clusters |
| `CLUSTER-EN@` | `( -- mask )` | Read enabled cluster mask | ◆ status |
| `BARRIER-ARRIVE` | `( -- )` | Arrive at micro-cluster barrier | ★ bot sync |
| `BARRIER-STATUS` | `( -- n )` | Check barrier status | ★ polling |
| `SPAD` | `( -- addr )` | Scratchpad base for this micro-core | ★ bot local storage |
| `HBW-BASE` | `( -- addr )` | Base address of high-bandwidth memory | ★ tile data placement |
| `HBW-SIZE` | `( -- n )` | Total HBW region size in bytes | ◆ capacity check |
| `N-FULL` | `( -- n )` | Number of full (major) cores | ★ dispatch decisions |
| `MICRO?` | `( -- flag )` | Am I running on a micro-core? | ★ bot runtime check |

### KDOS §8.1 — Dispatch

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `CORE-RUN` | `( xt core -- )` | Dispatch to core | ★ bot dispatch |
| `CORE-WAIT` | `( core -- )` | Wait for core | ★ bot synchronize |
| `ALL-CORES-WAIT` | `( -- )` | Wait all secondaries | ★ tick boundary |
| `BARRIER` | `( -- )` | Sync all cores | ★ tick boundary |
| `LOCK` | `( n -- )` | Acquire spinlock | ★ shared state access |
| `UNLOCK` | `( n -- )` | Release spinlock | ★ shared state access |
| `CORES` | `( -- )` | Show core status | ◆ debug |
| `P.RUN-PAR` | `( pipe -- )` | Parallel pipeline | ◆ tile-accel steps |

### KDOS §8.2 — Per-Core Run Queues

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `RQ-PUSH` | `( xt core -- )` | Enqueue task | ◆ batch bot dispatch |
| `RQ-POP` | `( core -- xt\|0 )` | Dequeue task | ◆ custom scheduling |
| `SCHED-ALL` | `( -- )` | Dispatch all queues | ◆ parallel match ticks |
| `RQ-INFO` | `( -- )` | Queue status | ◆ debug |

### KDOS §8.3 — Work Stealing

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `BALANCE` | `( -- )` | Rebalance queues | ◆ multi-match balance |
| `SCHED-BALANCED` | `( -- )` | Balance + dispatch | ◆ tournament runner |

### KDOS §8.4 — Core Affinity

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `AFFINITY!` | `( core task# -- )` | Pin task to core | ◆ bot→core binding |
| `SPAWN-ON` | `( xt core -- )` | Create on core | ◆ targeted dispatch |
| `SCHED-AFFINE` | `( -- )` | Dispatch w/ affinity | ◆ pinned matches |

### KDOS §8.5 — Per-Core Preemption

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `PREEMPT-ON-ALL` | `( -- )` | All-core preempt | ◆ enforce time budgets |
| `PREEMPT-OFF-ALL` | `( -- )` | Disable all | ○ |

### KDOS §8.6 — IPI Messaging

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `MSG-SEND` | `( type pay tgt -- flag )` | Send message | ◆ inter-core signaling |
| `MSG-RECV` | `( -- type snd pay flag )` | Receive message | ◆ result collection |
| `MSG-BROADCAST` | `( type pay -- n )` | Broadcast | ◆ match start signal |
| `MSG-HANDLER!` | `( xt type -- )` | Register handler | ◆ event-driven dispatch |
| `MSG-DISPATCH` | `( -- flag )` | Check & run handler | ◆ message pump |

### KDOS §8.7 — Resource Locks

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `DICT-ACQUIRE/RELEASE` | lock 0 | Dictionary lock | ◆ safe word creation |
| `UART-ACQUIRE/RELEASE` | lock 1 | UART output lock | ◆ concurrent printing |
| `FS-ACQUIRE/RELEASE` | lock 2 | Filesystem lock | ◆ receipt file writes |
| `HEAP-ACQUIRE/RELEASE` | lock 3 | Heap lock | ◆ concurrent alloc |
| `WITH-LOCK` | `( xt lock# -- )` | Execute under lock | ★ clean locking |

### KDOS §8.8 — Micro-Cluster Dispatch

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `UCORE-RUN` | `( xt core -- )` | Dispatch XT to micro-core | ★ bot dispatch to micro-cores |
| `UCORE-WAIT` | `( core -- )` | Wait for micro-core completion | ★ collect bot results |
| `UCORE-STATUS` | `( core -- flag )` | Check micro-core busy state | ◆ polling |
| `CLUSTER-RUN` | `( xt cluster -- )` | Dispatch to all cores in a cluster | ◆ batch dispatch |
| `CLUSTER-WAIT` | `( cluster -- )` | Wait for entire cluster | ◆ batch sync |
| `UCORE-BUDGET!` | `( cycles core -- )` | Set compute budget for micro-core | ★ cycle-limit bots |
| `UCORE-BUDGET@` | `( core -- cycles )` | Read remaining budget | ◆ monitoring |
| `UCORE-SANDBOX!` | `( lo hi core -- )` | Set memory sandbox range | ★ bot isolation |
| `CORE-TYPE@` | `( core -- type )` | Query core type (0=full, 1=micro) | ★ dispatch decisions |

**Arena micro-core plan:**
- Bots run on micro-cores (scalar-only — can't use tile ops)
- Each bot gets a sandbox range (obs buffer read, action buffer write)
- Compute budget prevents infinite loops
- Full cores run tile-accelerated simulation (obs gen, damage calc)

```
Full cores (0–3):
  Core 0: main loop, observation gen, action resolution, TUI
  Core 1: tile-accelerated ops (B.SUM, B.ADD, etc.)
  Cores 2–3: available for concurrent work

Micro-clusters (3 clusters × 4 cores = 12):
  Cluster 0 (cores 4–7):   bot dispatch for match 1
  Cluster 1 (cores 8–11):  bot dispatch for match 2 (future)
  Cluster 2 (cores 12–15): spare / tournament runner
```

### ⚠ Memory Isolation Note

**KDOS has NO per-core memory isolation.**  All cores share a flat
address space.  LOCK/UNLOCK and named resource locks provide
*mutual exclusion* but not *access restriction*.  Any core can
read/write any address.

For the arena this means:
- Bots running as regular Forth words CAN access all memory
- True sandboxing requires a bytecode interpreter or future
  micro-core hardware restrictions (TBD)
- For prototype: bots are trusted Forth words with a restricted
  vocabulary (honor system)
- For production: evaluate a tiny bytecode VM that validates
  memory accesses before execution

---

## 9. Crypto (BIOS + KDOS §1.5–§1.7) — ★ CORE for integrity

### BIOS Hardware Accelerators

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `SHA3-INIT` | `( -- )` | Init SHA3 engine | ★ hash chain |
| `SHA3-UPDATE` | `( addr len -- )` | Feed data | ★ hash chain |
| `SHA3-FINAL` | `( addr -- )` | Finalize → digest | ★ hash chain |
| `SHA3-MODE!` | `( mode -- )` | Set mode (0–3) | ◆ SHAKE for PRNG |
| `SHA3-SQUEEZE` | `( addr len -- )` | XOF squeeze | ◆ PRNG derivation |
| `RANDOM` | `( -- u )` | 64-bit TRNG | ★ match seed |
| `RANDOM8` | `( -- u )` | 8-bit TRNG | ◆ small random |
| `CRC-POLY!` | `( n -- )` | Select CRC poly | ○ low-level |
| `CRC-FEED` | `( n -- )` | Feed 8 bytes | ○ low-level |
| `CRC@` | `( -- n )` | Read CRC result | ○ low-level |

### KDOS Crypto Words

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `SHA3` | `( addr len out -- )` | SHA3-256 one-shot | ★ commitments, receipts |
| `HASH` | `( addr len out -- )` | Alias for SHA3 | ★ event hash chain |
| `HMAC` | `( key kl msg ml out -- )` | HMAC-SHA3-256 | ◆ keyed hashing |
| `VERIFY` | `( a1 a2 len -- flag )` | Constant-time cmp | ★ hash verification |
| `CRC32` | `( addr len -- crc )` | CRC-32 | ★ checkpoint CRC |
| `CRC64` | `( addr len -- crc )` | CRC-64 | ◆ longer data |
| `RANDOM32` | `( -- u )` | 32-bit random | ★ seed sub-fields |
| `RANDOM16` | `( -- u )` | 16-bit random | ◆ quick random |
| `RAND-RANGE` | `( max -- n )` | Random 0..max-1 | ◆ spawn positions |

### KDOS AES-256-GCM (§1.5)

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `AES-ENCRYPT` | `( key iv src dst len -- tag )` | Encrypt | ◆ encrypted receipts |
| `AES-DECRYPT` | `( key iv src dst len tag -- f )` | Decrypt+verify | ◆ receipt verification |
| `ENCRYPT` | `( key iv src dst len -- tag )` | Alias | ◆ |
| `DECRYPT` | `( key iv src dst len tag -- f )` | Alias | ◆ |

### KDOS SHAKE (§1.6)

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `SHAKE256` | `( addr len out outlen -- )` | SHAKE256 | ◆ PRNG key derivation |
| `SHAKE-STREAM` | `( addr blocks -- )` | XOF multi-block | ◆ PRNG init |

---

## 10. Filesystem (KDOS §7–§7.6) — ◆ USEFUL

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `DIR` | `( -- )` | List files | ◆ browse replays |
| `CAT` | `( "name" -- )` | Print file | ◆ view receipts |
| `MKFILE` | `( nsec type "name" -- )` | Create file | ★ receipt storage |
| `RMFILE` | `( "name" -- )` | Delete file | ◆ cleanup |
| `OPEN` | `( "name" -- fdesc\|0 )` | Open by name | ★ read/write files |
| `LOAD` | `( "name" -- )` | Load Forth source | ★ load bot code |
| `FWRITE` | `( addr len fd -- )` | Write bytes | ★ save receipts |
| `FREAD` | `( addr len fd -- actual )` | Read bytes | ★ load replays |
| `FSEEK` | `( pos fd -- )` | Set cursor | ◆ random access |
| `FREWIND` | `( fd -- )` | Reset cursor | ◆ re-read |
| `FSIZE` | `( fd -- n )` | File size | ◆ |
| `SAVE-BUFFER` | `( buf "name" -- )` | Buffer → file | ◆ quick save |
| `FS-FREE` | `( -- )` | Disk free space | ◆ capacity checks |
| `FENCRYPT` | `( fd -- ior )` | Encrypt file | ◆ secure receipts |
| `FDECRYPT` | `( fd -- flag )` | Decrypt file | ◆ secure receipts |

### Bundle System (§15) — ◆ for arena configuration

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `BDL-BEGIN` | `( ver -- )` | Start bundle | ◆ arena bundle |
| `BDL-BUF` | `( type w len "name" -- )` | Declare buffer | ◆ |
| `BDL-KERN` | `( ni no fp fl "name" -- )` | Declare kernel | ◆ |
| `BDL-PIPE` | `( cap "name" -- )` | Declare pipeline | ◆ |
| `BDL-SCHED` | `( pipe int flags -- )` | Schedule config | ◆ |
| `BDL-END` | `( -- )` | Finalize | ◆ |
| `BUNDLE-LOAD` | `( "name" -- )` | Load live | ◆ |
| `BUNDLE-INFO` | `( "name" -- )` | Dry-run inspect | ◆ |

---

## 11. TUI / Screens (KDOS §9) — ★ CORE for viewer

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `PAGE` / `CLS` | `( -- )` | Clear screen | ★ render frame |
| `AT-XY` | `( col row -- )` | Move cursor | ★ grid rendering |
| `BOLD` | `( -- )` | Bold text | ★ highlights |
| `DIM` | `( -- )` | Dim text | ★ inactive items |
| `REVERSE` | `( -- )` | Reverse video | ◆ selection |
| `RESET-COLOR` | `( -- )` | Reset attribs | ★ cleanup |
| `FG` | `( n -- )` | Foreground color | ★ bot colors |
| `BG-COLOR` | `( n -- )` | Background color | ★ cell colors |
| `HBAR` | `( -- )` | Horizontal rule | ◆ layout |
| `SCREENS` | `( -- )` | Enter TUI | ○ default TUI |

Color codes: 0=black 1=red 2=green 3=yellow 4=blue 5=magenta 6=cyan 7=white

The arena should add custom screens to the existing 9-screen TUI
or run its own render loop using the same ANSI primitives.

---

## 12. Data Ports & Network (KDOS §10, §16–§17) — ◆ future

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `PORT!` | `( buf id -- )` | Bind buffer to source | ◆ external bot input |
| `POLL` | `( -- id\|-1 )` | Receive frame | ◆ networked bots |
| `INGEST` | `( n -- received )` | Batch receive | ◆ bulk data |
| `UDP-SEND` | `( dst dp sp buf len -- )` | Send UDP | ◆ spectator stream |
| `TCP-CONNECT` | `( ip port -- tcb )` | TCP client | ○ future |
| `TLS-CONNECT` | `( ip port lport -- ctx )` | TLS client | ○ future |
| `SOCKET` | `( type -- sd )` | Create socket | ○ future |
| `SEND` `RECV` | socket I/O | Socket data | ○ future |
| `PING` | `( ip count -- )` | ICMP ping | ○ network test |

---

## 13. Timing & Performance (BIOS)

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `CYCLES` | `( -- u )` | Cycle counter | ★ compute budgets |
| `PERF-CYCLES` | `( -- n )` | Perf counter | ◆ profiling |
| `PERF-STALLS` | `( -- n )` | Stall counter | ◆ profiling |
| `PERF-TILEOPS` | `( -- n )` | Tile op counter | ◆ SIMD usage |
| `PERF-RESET` | `( -- )` | Reset counters | ◆ per-tick reset |

---

## 14. Tile Engine (BIOS) — ◆ for accelerated observation gen

| Word | Stack | Description | Arena Use |
|------|-------|-------------|-----------|
| `TMODE!` | `( mode -- )` | Set element width | ◆ 8-bit mode for grid |
| `TSRC0!` | `( addr -- )` | Source tile 0 | ◆ grid tile |
| `TSRC1!` | `( addr -- )` | Source tile 1 | ◆ mask tile |
| `TDST!` | `( addr -- )` | Dest tile | ◆ observation tile |
| `TADD` `TSUB` | `( -- )` | Lane-wise ops | ◆ game mechanics |
| `TSUM` | `( -- )` | Sum → ACC | ◆ scoring |
| `TMIN` `TMAX` | `( -- )` | Reduction | ◆ stats |
| `ACC@` | `( -- n )` | Read accumulator | ◆ get result |
| `TZERO` | `( -- )` | Zero tile | ◆ clear |
| `TMOVBANK` | `( -- )` | Copy tile | ◆ fast copy |

---

## Key Observations for Arena Design

### What We Have Today
- Full multicore dispatch with run queues, work stealing, affinity
- Hardware crypto: SHA-3, AES-256-GCM, TRNG, CRC
- Tile-aligned buffers with SIMD operations
- Pipeline engine for structured compute chains
- Cooperative scheduler with timer preemption
- Filesystem for bot code and replay storage
- Full network stack (TCP, TLS, UDP) for future spectator mode
- Rich TUI framework with ANSI terminal support

### What We Don't Have
- Per-core memory isolation (no HW or SW sandboxing)
- Micro-core dispatch words (TBD — emulator doesn't support yet)
- Cycle-limited execution (can time with CYCLES but not hard-kill)
- Bot code format spec

### Concurrency Pattern for Arena

```
Main loop (core 0):
  1. gen-observations    — write obs buffers
  2. dispatch-bots       — CORE-RUN bot-xt to cores 1–3
  3. BARRIER             — wait for all bots
  4. collect-actions     — read action buffers
  5. resolve + advance   — sequential on core 0
  6. post-tick           — log, checkpoint, check win

For 2-bot match: core 1 + core 2
For 3-bot match: cores 1–3
For 4-bot match: cores 1–3 (one bot runs on core 0 after dispatch)
```

### Spinlock Assignments for Arena

```
Lock 4 = Arena state lock    (grid + bot-state during resolve)
Lock 5 = Event log lock      (append events from any core)
Lock 6 = Action buffer lock  (bots write, simulator reads)
```

(Locks 0–3 = DICT, UART, FS, HEAP per §8.7; lock 7 = IPI messaging)
