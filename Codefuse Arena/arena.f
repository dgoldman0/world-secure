\ ============================================================
\ World-Secure: Bot Arena for Megapad-64 / KDOS
\ ============================================================
\ 16-core heterogeneous SoC:
\   Full cores 0–3: simulation, TUI, network
\   Micro-cluster 0 (cores 4–7): bot execution (via UCORE-RUN)
\
\ Tile-heavy data (grid, bot-state, observations) in HBW memory.
\ Operational data (event log, receipts, PRNG) in Bank 0.
\
\ Load via:  S" arena.f" FSLOAD
\ Run:       ARENA-DEMO
\ ============================================================

\ ------------------------------------------------------------
\ §1  Constants
\ ------------------------------------------------------------

: NOOP ;  \ no-op for hook defaults

32      CONSTANT GRID-W        \ grid width
32      CONSTANT GRID-H        \ grid height
1024    CONSTANT GRID-CELLS    \ W × H
4       CONSTANT MAX-BOTS
16      CONSTANT BOT-REC       \ bytes per bot record
64      CONSTANT OBS-SIZE      \ observation = 1 tile (64 bytes)
2       CONSTANT ACT-SIZE      \ action = 2 bytes (code + param)
3600    CONSTANT DEFAULT-TICKS
60      CONSTANT CKPT-INTERVAL \ checkpoint every N ticks
16      CONSTANT MAX-PROJS     \ max simultaneous projectiles
8       CONSTANT PROJ-REC      \ bytes per projectile record
4096    CONSTANT BOT-BUDGET    \ micro-core cycle budget per tick

\ Action codes
0 CONSTANT ACT-WAIT
1 CONSTANT ACT-MOVE
2 CONSTANT ACT-TURNL
3 CONSTANT ACT-TURNR
4 CONSTANT ACT-FIRE
5 CONSTANT ACT-SHIELD
6 CONSTANT ACT-SCAN

\ Cell types
0 CONSTANT CELL-EMPTY
1 CONSTANT CELL-WALL
10 CONSTANT CELL-PROJ
11 CONSTANT CELL-HP
12 CONSTANT CELL-EP

\ Bot-state field offsets (16 bytes per bot)
0 CONSTANT BS.X
1 CONSTANT BS.Y
2 CONSTANT BS.HEADING
3 CONSTANT BS.HEALTH
4 CONSTANT BS.ENERGY
5 CONSTANT BS.SHIELD
6 CONSTANT BS.SCORE       \ u16
8 CONSTANT BS.KILLS
9 CONSTANT BS.STATUS      \ 0=alive 1=dead 2=timeout
10 CONSTANT BS.CODEHASH   \ u16
12 CONSTANT BS.COMPUTE    \ u16
14 CONSTANT BS.MEMUSED    \ u16

\ Projectile record offsets (8 bytes per projectile)
0 CONSTANT PJ.X
1 CONSTANT PJ.Y
2 CONSTANT PJ.HEADING
3 CONSTANT PJ.POWER
4 CONSTANT PJ.OWNER
5 CONSTANT PJ.TTL         \ ticks remaining
6 CONSTANT PJ.ACTIVE      \ 1=active 0=inactive

\ Observation field offsets (64 bytes)
0  CONSTANT OB.VIEW        \ 25 bytes: 5×5 local grid
25 CONSTANT OB.HEALTH
26 CONSTANT OB.ENERGY
27 CONSTANT OB.SHIELD
28 CONSTANT OB.HEADING
29 CONSTANT OB.XY          \ 2 bytes: x, y
31 CONSTANT OB.ALIVE
32 CONSTANT OB.RADAR       \ 8 bytes: 4×(dist+hdg)
40 CONSTANT OB.PROJ-RADAR  \ 8 bytes: 4×(dist+hdg)
48 CONSTANT OB.TICK        \ u16
50 CONSTANT OB.MAXTICK     \ u16
52 CONSTANT OB.SCORE       \ u32
56 CONSTANT OB.COMP-LEFT   \ u16
58 CONSTANT OB.RESERVED    \ 6 bytes pad

\ Spinlock assignments (4–6 are arena; 0–3 + 7 reserved by KDOS)
4 CONSTANT ARENA-LOCK
5 CONSTANT LOG-LOCK
6 CONSTANT ACTION-LOCK

\ Event types
0 CONSTANT EVT-ACTION
1 CONSTANT EVT-DAMAGE
2 CONSTANT EVT-KILL
3 CONSTANT EVT-SPAWN
4 CONSTANT EVT-PICKUP
5 CONSTANT EVT-TIMEOUT
6 CONSTANT EVT-COLLISION
7 CONSTANT EVT-CHECKPOINT

\ Direction table: dx dy for heading 0–7 (N NE E SE S SW W NW)
CREATE DIR-DX  0 C, 1 C, 1 C, 1 C, 0 C, -1 C, -1 C, -1 C,
CREATE DIR-DY  -1 C, -1 C, 0 C, 1 C, 1 C, 1 C, 0 C, -1 C,

\ ------------------------------------------------------------
\ §2  Buffers
\ ------------------------------------------------------------
\ Tile-accelerated data goes in HBW (Banks 1–3).
\ Operational data stays in regular BUFFER (Bank 0).

\ --- HBW allocations (tile-accelerated) ---
VARIABLE hbw-grid          \ → GRID-CELLS bytes
VARIABLE hbw-bots          \ → MAX-BOTS × BOT-REC bytes
VARIABLE hbw-obs           \ → MAX-BOTS × OBS-SIZE bytes

\ Fallback for emulator / non-HBW environments
CREATE grid-fb   GRID-CELLS ALLOT
CREATE bots-fb   MAX-BOTS BOT-REC * ALLOT
CREATE obs-fb    MAX-BOTS OBS-SIZE * ALLOT

VARIABLE hbw-ok  0 hbw-ok !   \ 1 if HBW allocated successfully

: HBW-INIT  ( -- )
  \ Try high-bandwidth allocation; fall back to regular RAM
  GRID-CELLS MAX-BOTS BOT-REC * + MAX-BOTS OBS-SIZE * +
  HBW-FREE-BYTES OVER >= IF
    DROP
    GRID-CELLS        HBW-ALLOC DUP 0= IF DROP grid-fb ELSE NIP THEN hbw-grid !
    MAX-BOTS BOT-REC * HBW-ALLOC DUP 0= IF DROP bots-fb ELSE NIP THEN hbw-bots !
    MAX-BOTS OBS-SIZE * HBW-ALLOC DUP 0= IF DROP obs-fb ELSE NIP THEN hbw-obs !
    1 hbw-ok !
  ELSE
    DROP
    grid-fb hbw-grid !
    bots-fb hbw-bots !
    obs-fb  hbw-obs  !
  THEN ;

: GRID-DATA  ( -- addr )  hbw-grid @ ;
: BOTS-DATA  ( -- addr )  hbw-bots @ ;
: OBS-DATA   ( -- addr )  hbw-obs  @ ;

\ --- Regular buffers (Bank 0) ---
0 1 8     BUFFER action-buf     \ 4×2B actions (padded to 8)
0 1 4096  BUFFER event-log      \ 512 × 8-byte entries
0 1 256   BUFFER match-receipt
0 1 128   BUFFER ckpt-buf       \ checkpoint scratch

\ PRNG state + seed
0 1 32    BUFFER prng-state     \ xoshiro256** : 4 × u64
0 1 32    BUFFER match-seed     \ TRNG seed
0 1 32    BUFFER seed-commit    \ SHA-3 commitment

\ Projectile table (in regular RAM — 128 bytes total)
CREATE proj-table  MAX-PROJS PROJ-REC * ALLOT

\ Scan flags per bot (set by SCAN action, consumed by obs gen)
CREATE scan-flags  MAX-BOTS ALLOT

\ Observation buffer index
: OBS-ADDR  ( bot# -- addr )  OBS-SIZE *  OBS-DATA + ;

\ Initialize fallback pointers (called at load time before HBW-INIT)
grid-fb hbw-grid !
bots-fb hbw-bots !
obs-fb  hbw-obs  !

\ ------------------------------------------------------------
\ §3  xoshiro256** PRNG
\ ------------------------------------------------------------
\ Pure-integer deterministic PRNG.
\ State: 4 × u64 in prng-state buffer.

: PRNG-ADDR  ( idx -- addr )  3 LSHIFT  prng-state B.DATA + ;

: PRNG-S@  ( idx -- u64 )  PRNG-ADDR @ ;
: PRNG-S!  ( u64 idx -- )  PRNG-ADDR ! ;

: ROTL64  ( x k -- y )
  2DUP LSHIFT  -ROT  64 SWAP - RSHIFT  OR ;

: XOSHIRO**  ( -- u64 )
  \ result = rotl(s[1] * 5, 7) * 9
  1 PRNG-S@  5 *  7 ROTL64  9 *
  \ t = s[1] << 17
  1 PRNG-S@  17 LSHIFT
  \ s[2] ^= s[0]
  2 PRNG-S@  0 PRNG-S@ XOR  2 PRNG-S!
  \ s[3] ^= s[1]
  3 PRNG-S@  1 PRNG-S@ XOR  3 PRNG-S!
  \ s[1] ^= s[2]
  1 PRNG-S@  2 PRNG-S@ XOR  1 PRNG-S!
  \ s[0] ^= s[3]
  0 PRNG-S@  3 PRNG-S@ XOR  0 PRNG-S!
  \ s[2] ^= t
  2 PRNG-S@  SWAP XOR  2 PRNG-S!
  \ s[3] = rotl(s[3], 45)
  3 PRNG-S@  45 ROTL64  3 PRNG-S!
;

: PRNG-RANGE  ( max -- n )  XOSHIRO** SWAP MOD ABS ;

\ Seed the PRNG from match-seed via SHA-3 domain separation
: PRNG-SEED  ( -- )
  SHA3-INIT
  match-seed B.DATA 32 SHA3-UPDATE
  0 prng-state B.DATA !
  prng-state B.DATA 1 SHA3-UPDATE
  prng-state B.DATA SHA3-FINAL
  SHA3-INIT
  match-seed B.DATA 32 SHA3-UPDATE
  1 prng-state B.DATA !
  prng-state B.DATA 1 SHA3-UPDATE
  prng-state B.DATA 16 + SHA3-FINAL
;

\ ------------------------------------------------------------
\ §4  Event Log with Hash Chain
\ ------------------------------------------------------------

VARIABLE log-head      \ next write index
VARIABLE log-count     \ total events logged
CREATE   log-hash 32 ALLOT   \ running SHA-3 hash (32 bytes)

: LOG-ENTRY-ADDR  ( idx -- addr )
  511 AND  3 LSHIFT  event-log B.DATA + ;

: LOG-RESET  ( -- )
  event-log B.ZERO
  0 log-head !  0 log-count !
  log-hash 32 ERASE ;

: LOG-EVENT  ( tick bot# type data -- )
  log-head @  LOG-ENTRY-ADDR  >R
  R@ 4 + !              \ data → +4
  R@ 3 + C!             \ type → +3
  R@ 2 + C!             \ bot# → +2
  R@ W!                 \ tick → +0..+1
  \ Extend hash chain: hash_N = SHA-3( hash_{N-1} || entry )
  SHA3-INIT
  log-hash 32 SHA3-UPDATE
  R> 8 SHA3-UPDATE
  log-hash SHA3-FINAL
  1 log-head +!
  log-head @ 512 = IF  0 log-head !  THEN
  1 log-count +!
;

\ ------------------------------------------------------------
\ §5  Grid Helpers
\ ------------------------------------------------------------

: GRID-ADDR  ( x y -- addr )
  GRID-W *  +  GRID-DATA + ;

: GRID@  ( x y -- cell )  GRID-ADDR C@ ;
: GRID!  ( cell x y -- )  GRID-ADDR C! ;

: WRAP-X  ( x -- x' )  GRID-W MOD  DUP 0< IF GRID-W + THEN ;
: WRAP-Y  ( y -- y' )  GRID-H MOD  DUP 0< IF GRID-H + THEN ;

: GRID-CLEAR  ( -- )  GRID-DATA GRID-CELLS ERASE ;

\ Place random walls (density ~ 10%)
: PLACE-WALLS  ( -- )
  GRID-H 0 DO
    GRID-W 0 DO
      10 PRNG-RANGE 0= IF
        CELL-WALL  I J GRID!
      THEN
    LOOP
  LOOP ;

\ Place random powerups
: PLACE-POWERUP  ( type -- )
  GRID-W PRNG-RANGE  GRID-H PRNG-RANGE
  2DUP GRID@ CELL-EMPTY = IF
    GRID!
  ELSE  2DROP DROP  THEN ;

\ ------------------------------------------------------------
\ §6  Bot State Helpers
\ ------------------------------------------------------------

: BOT-ADDR  ( bot# -- addr )  BOT-REC *  BOTS-DATA + ;

: BOT-X@       ( bot# -- x )       BOT-ADDR BS.X + C@ ;
: BOT-Y@       ( bot# -- y )       BOT-ADDR BS.Y + C@ ;
: BOT-HEADING@ ( bot# -- h )       BOT-ADDR BS.HEADING + C@ ;
: BOT-HEALTH@  ( bot# -- hp )      BOT-ADDR BS.HEALTH + C@ ;
: BOT-ENERGY@  ( bot# -- e )       BOT-ADDR BS.ENERGY + C@ ;
: BOT-SHIELD@  ( bot# -- s )       BOT-ADDR BS.SHIELD + C@ ;
: BOT-STATUS@  ( bot# -- st )      BOT-ADDR BS.STATUS + C@ ;
: BOT-SCORE@   ( bot# -- sc )      BOT-ADDR BS.SCORE + W@ ;
: BOT-KILLS@   ( bot# -- k )       BOT-ADDR BS.KILLS + C@ ;

: BOT-X!       ( x bot# -- )       BOT-ADDR BS.X + C! ;
: BOT-Y!       ( y bot# -- )       BOT-ADDR BS.Y + C! ;
: BOT-HEADING! ( h bot# -- )       BOT-ADDR BS.HEADING + C! ;
: BOT-HEALTH!  ( hp bot# -- )      BOT-ADDR BS.HEALTH + C! ;
: BOT-ENERGY!  ( e bot# -- )       BOT-ADDR BS.ENERGY + C! ;
: BOT-SHIELD!  ( s bot# -- )       BOT-ADDR BS.SHIELD + C! ;
: BOT-STATUS!  ( st bot# -- )      BOT-ADDR BS.STATUS + C! ;
: BOT-SCORE!   ( sc bot# -- )      BOT-ADDR BS.SCORE + W! ;
: BOT-KILLS!   ( k bot# -- )       BOT-ADDR BS.KILLS + C! ;

: BOT-ALIVE?  ( bot# -- flag )  BOT-STATUS@ 0= ;

: ALIVE-COUNT  ( -- n )
  0  MAX-BOTS 0 DO  I BOT-ALIVE? IF 1+ THEN  LOOP ;

\ Initialize a bot at a random empty position
: INIT-BOT  ( bot# -- )
  >R
  BEGIN
    GRID-W PRNG-RANGE  GRID-H PRNG-RANGE
    2DUP GRID@ CELL-EMPTY =
  UNTIL
  OVER R@ BOT-X!   DUP R@ BOT-Y!
  2 + R@ SWAP GRID!              \ place bot cell (2 + bot#)
  8 PRNG-RANGE R@ BOT-HEADING!
  100 R@ BOT-HEALTH!
  50 R@ BOT-ENERGY!
  0 R@ BOT-SHIELD!
  0 R@ BOT-SCORE!
  0 R@ BOT-KILLS!
  0 R@ BOT-STATUS!
  R> DROP ;

\ ------------------------------------------------------------
\ §7  Projectile System
\ ------------------------------------------------------------

: PROJ-ADDR  ( idx -- addr )  PROJ-REC *  proj-table + ;

: PROJ-X@       ( idx -- x )     PROJ-ADDR PJ.X + C@ ;
: PROJ-Y@       ( idx -- y )     PROJ-ADDR PJ.Y + C@ ;
: PROJ-HDG@     ( idx -- h )     PROJ-ADDR PJ.HEADING + C@ ;
: PROJ-POWER@   ( idx -- p )     PROJ-ADDR PJ.POWER + C@ ;
: PROJ-OWNER@   ( idx -- o )     PROJ-ADDR PJ.OWNER + C@ ;
: PROJ-TTL@     ( idx -- ttl )   PROJ-ADDR PJ.TTL + C@ ;
: PROJ-ACTIVE?  ( idx -- flag )  PROJ-ADDR PJ.ACTIVE + C@ 0<> ;

: PROJ-X!       ( x idx -- )     PROJ-ADDR PJ.X + C! ;
: PROJ-Y!       ( y idx -- )     PROJ-ADDR PJ.Y + C! ;
: PROJ-HDG!     ( h idx -- )     PROJ-ADDR PJ.HEADING + C! ;
: PROJ-POWER!   ( p idx -- )     PROJ-ADDR PJ.POWER + C! ;
: PROJ-OWNER!   ( o idx -- )     PROJ-ADDR PJ.OWNER + C! ;
: PROJ-TTL!     ( ttl idx -- )   PROJ-ADDR PJ.TTL + C! ;

: PROJ-ACTIVATE   ( idx -- )  1 SWAP PROJ-ADDR PJ.ACTIVE + C! ;
: PROJ-DEACTIVATE ( idx -- )  0 SWAP PROJ-ADDR PJ.ACTIVE + C! ;

: PROJS-CLEAR  ( -- )  proj-table MAX-PROJS PROJ-REC * ERASE ;

\ Find a free projectile slot
: PROJ-FIND-FREE  ( -- idx | -1 )
  MAX-PROJS 0 DO
    I PROJ-ACTIVE? 0= IF  I  UNLOOP EXIT  THEN
  LOOP  -1 ;

\ Spawn a projectile
VARIABLE spawn-slot
: PROJ-SPAWN  ( x y heading power owner -- flag )
  PROJ-FIND-FREE DUP -1 = IF
    DROP 2DROP 2DROP FALSE EXIT
  THEN
  spawn-slot !
  spawn-slot @ PROJ-OWNER!
  spawn-slot @ PROJ-POWER!
  spawn-slot @ PROJ-HDG!
  spawn-slot @ PROJ-Y!
  spawn-slot @ PROJ-X!
  16 spawn-slot @ PROJ-TTL!     \ 16-tick lifetime
  spawn-slot @ PROJ-ACTIVATE
  TRUE ;

\ Count active projectiles
: PROJ-COUNT  ( -- n )
  0  MAX-PROJS 0 DO  I PROJ-ACTIVE? IF 1+ THEN  LOOP ;

\ Find which bot (if any) is at position (x y)
: BOT-AT?  ( x y -- bot# | -1 )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF
      OVER I BOT-X@ =  OVER I BOT-Y@ = AND IF
        2DROP I  UNLOOP EXIT
      THEN
    THEN
  LOOP  2DROP -1 ;

\ ------------------------------------------------------------
\ §8  Distance & Direction Helpers (wrapping-aware)
\ ------------------------------------------------------------

\ Absolute wrapped distance on one axis
: WRAP-ABS-DIST  ( a b size -- dist )
  >R  -  ABS  DUP  R> OVER -  MIN ;

\ Chebyshev distance on wrapping grid
: CHEB-DIST  ( x1 y1 x2 y2 -- dist )
  ROT  GRID-H WRAP-ABS-DIST >R
  GRID-W WRAP-ABS-DIST  R> MAX ;

\ Signed wrapped delta (shortest-path direction, from → to)
VARIABLE wsd-sz
: WRAP-SDELTA  ( from to size -- delta )
  wsd-sz !
  SWAP -
  BEGIN DUP wsd-sz @ 2/ >  WHILE wsd-sz @ -  REPEAT
  BEGIN DUP wsd-sz @ 2/ NEGATE <  WHILE wsd-sz @ +  REPEAT ;

\ Sign of a number
: SIGN  ( n -- -1|0|1 )
  DUP 0> IF DROP 1 EXIT THEN
  0< IF -1 ELSE 0 THEN ;

\ Direction from (x1,y1) to (x2,y2) → heading 0-7
VARIABLE dir-sx
VARIABLE dir-sy
: DIR-TO  ( x1 y1 x2 y2 -- heading )
  SWAP >R >R                   \ S: x1 y1   R: y2 x2
  SWAP R>                      \ S: y1 x1 x2   R: y2
  ROT                          \ S: x1 x2 y1   R: y2
  >R                           \ S: x1 x2   R: y2 y1
  GRID-W WRAP-SDELTA SIGN dir-sx !
  R> R>                        \ S: y1 y2
  GRID-H WRAP-SDELTA SIGN dir-sy !
  \ Map (sx, sy) to heading 0-7
  \ N(0,-1)=0  NE(1,-1)=1  E(1,0)=2  SE(1,1)=3
  \ S(0,1)=4   SW(-1,1)=5  W(-1,0)=6  NW(-1,-1)=7
  dir-sx @ 0=  dir-sy @ 0<  AND IF 0 EXIT THEN
  dir-sx @ 0>  dir-sy @ 0<  AND IF 1 EXIT THEN
  dir-sx @ 0>  dir-sy @ 0=  AND IF 2 EXIT THEN
  dir-sx @ 0>  dir-sy @ 0>  AND IF 3 EXIT THEN
  dir-sx @ 0=  dir-sy @ 0>  AND IF 4 EXIT THEN
  dir-sx @ 0<  dir-sy @ 0>  AND IF 5 EXIT THEN
  dir-sx @ 0<  dir-sy @ 0=  AND IF 6 EXIT THEN
  dir-sx @ 0<  dir-sy @ 0<  AND IF 7 EXIT THEN
  0 ;  \ same position → default N

\ ------------------------------------------------------------
\ §9  Observation Generation
\ ------------------------------------------------------------

: FILL-LOCAL-VIEW  ( bot# obs-addr -- )
  >R  DUP BOT-X@ SWAP BOT-Y@   \ x y
  5 0 DO            \ dy offset -2..+2
    5 0 DO          \ dx offset -2..+2
      OVER I + 2 -  WRAP-X
      OVER J + 2 -  WRAP-Y
      GRID@
      R@ OB.VIEW +  J 5 * I +  + C!
    LOOP
  LOOP
  2DROP  R> DROP ;

\ --- Radar: nearest 4 alive bots ---
\ Scratch arrays for radar computation
VARIABLE radar-self
VARIABLE radar-obs
CREATE radar-dists  16 ALLOT    \ max(MAX-BOTS, MAX-PROJS)
CREATE radar-hdgs   16 ALLOT
CREATE radar-used   16 ALLOT

: COMPUTE-BOT-DISTS  ( -- )
  MAX-BOTS 0 DO
    I radar-self @ = IF
      255 radar-dists I + C!
    ELSE I BOT-ALIVE? 0= IF
      255 radar-dists I + C!
    ELSE
      radar-self @ BOT-X@  radar-self @ BOT-Y@
      I BOT-X@  I BOT-Y@
      2OVER 2OVER  CHEB-DIST  radar-dists I + C!
      DIR-TO                   radar-hdgs  I + C!
    THEN THEN
  LOOP ;

: FILL-RADAR  ( bot# obs-addr -- )
  radar-obs !  radar-self !
  radar-used MAX-BOTS ERASE
  COMPUTE-BOT-DISTS
  4 0 DO                         \ I = radar entry (outer after inner LOOP)
    255  -1                      \ best-dist best-idx
    MAX-BOTS 0 DO                \ I = bot (inner), J = entry (outer)
      radar-used I + C@ 0= IF
        radar-dists I + C@  2 PICK < IF
          2DROP  radar-dists I + C@  I
        THEN
      THEN
    LOOP
    \ S: best-dist best-idx
    DUP -1 <> IF
      1 OVER radar-used + C!
      SWAP  radar-obs @ OB.RADAR + I 2* +  C!
      radar-hdgs + C@
      radar-obs @ OB.RADAR + I 2* + 1+  C!
    ELSE 2DROP THEN
  LOOP ;

\ --- Projectile Radar: nearest 4 active projectiles ---
: COMPUTE-PROJ-DISTS  ( -- )
  MAX-PROJS 0 DO
    I PROJ-ACTIVE? IF
      radar-self @ BOT-X@  radar-self @ BOT-Y@
      I PROJ-X@  I PROJ-Y@
      2OVER 2OVER  CHEB-DIST  radar-dists I + C!
      DIR-TO                   radar-hdgs  I + C!
    ELSE
      255 radar-dists I + C!
    THEN
  LOOP ;

: FILL-PROJ-RADAR  ( bot# obs-addr -- )
  radar-obs !  radar-self !
  radar-used MAX-PROJS ERASE
  COMPUTE-PROJ-DISTS
  4 0 DO
    255  -1
    MAX-PROJS 0 DO
      radar-used I + C@ 0= IF
        radar-dists I + C@  2 PICK < IF
          2DROP  radar-dists I + C@  I
        THEN
      THEN
    LOOP
    DUP -1 <> IF
      1 OVER radar-used + C!
      SWAP  radar-obs @ OB.PROJ-RADAR + I 2* +  C!
      radar-hdgs + C@
      radar-obs @ OB.PROJ-RADAR + I 2* + 1+  C!
    ELSE 2DROP THEN
  LOOP ;

\ --- Full observation ---
: GEN-OBS  ( bot# -- )
  DUP OBS-ADDR >R              \ R: obs-addr
  DUP R@ FILL-LOCAL-VIEW
  DUP BOT-HEALTH@  R@ OB.HEALTH + C!
  DUP BOT-ENERGY@  R@ OB.ENERGY + C!
  DUP BOT-SHIELD@  R@ OB.SHIELD + C!
  DUP BOT-HEADING@ R@ OB.HEADING + C!
  DUP BOT-X@       R@ OB.XY + C!
  DUP BOT-Y@       R@ OB.XY 1+ + C!
  ALIVE-COUNT       R@ OB.ALIVE + C!
  \ Radar — bot and projectile
  DUP R@ FILL-RADAR
  DUP R@ FILL-PROJ-RADAR
  \ Tick info
  match-tick @     R@ OB.TICK + W!
  match-max-ticks @ R@ OB.MAXTICK + W!
  DUP BOT-SCORE@   R@ OB.SCORE + !
  \ Compute budget remaining (not yet implemented per-core)
  BOT-BUDGET       R@ OB.COMP-LEFT + W!
  R> OB.RESERVED + 6 ERASE     \ clear reserved
;

: GEN-ALL-OBS  ( -- )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF  I GEN-OBS  THEN
  LOOP ;

\ ------------------------------------------------------------
\ §10  Bot Runtime & Dispatch
\ ------------------------------------------------------------
\ Bots are dispatched to micro-cores (UCORE-RUN) when available.
\ Fallback: execute bot words directly on core 0.
\
\ Bot word signature:  ( bot# -- )
\ The bot reads its observation via OBS-ADDR and writes its
\ action via ACTION!.

: ACTION-ADDR  ( bot# -- addr )  ACT-SIZE *  action-buf B.DATA + ;
: ACTION!  ( code param bot# -- )
  ACTION-ADDR  >R
  R@ 1+ C!     \ param → +1
  R> C!        \ code  → +0
;
: ACTION@  ( bot# -- code param )
  ACTION-ADDR  DUP C@  SWAP 1+ C@ ;

\ Clear all actions to WAIT
: ACTIONS-CLEAR  ( -- )  action-buf B.ZERO ;

\ Bot-accessible observation words (read from their own obs buffer)
: B-OBS@       ( off bot# -- byte )  OBS-ADDR + C@ ;
: B-HEALTH     ( bot# -- n )  OB.HEALTH SWAP B-OBS@ ;
: B-ENERGY     ( bot# -- n )  OB.ENERGY SWAP B-OBS@ ;
: B-CELL       ( dx dy bot# -- cell )
  >R  5 * +  OB.VIEW +  R> B-OBS@ ;

\ --- Sample Bots ---

\ Random bot: picks a random action each tick
: BOT-RANDOM  ( bot# -- )
  >R
  7 PRNG-RANGE
  DUP ACT-FIRE = IF
    3 PRNG-RANGE 1+
  ELSE DUP ACT-MOVE = IF
    2 PRNG-RANGE 1+
  ELSE DUP ACT-SHIELD = IF
    3 PRNG-RANGE 1+
  ELSE DUP ACT-SCAN = IF
    16 PRNG-RANGE 1+
  ELSE DUP ACT-TURNL = IF
    7 PRNG-RANGE 1+
  ELSE DUP ACT-TURNR = IF
    7 PRNG-RANGE 1+
  ELSE
    0
  THEN THEN THEN THEN THEN THEN
  R> ACTION! ;

\ Aggressive bot: fires if energy allows, else moves forward
: BOT-AGGRO  ( bot# -- )
  DUP B-ENERGY 10 >= IF
    ACT-FIRE 2 ROT ACTION!
  ELSE
    ACT-MOVE 1 ROT ACTION!
  THEN ;

\ Cautious bot: shield up if health < 50, else move
: BOT-CAUTIOUS  ( bot# -- )
  DUP B-HEALTH 50 < IF
    ACT-SHIELD 2 ROT ACTION!
  ELSE
    ACT-MOVE 1 ROT ACTION!
  THEN ;

\ Hunter bot: scan when energy high, fire if enemy nearby, else move
: BOT-HUNTER  ( bot# -- )
  DUP B-ENERGY 40 >= IF
    \ Check radar for nearby enemy
    DUP OBS-ADDR OB.RADAR + C@       \ dist of nearest enemy
    DUP 5 <= SWAP 255 <> AND IF
      ACT-FIRE 3 ROT ACTION!         \ fire max power at close range
    ELSE
      DUP B-ENERGY 45 >= IF
        ACT-SCAN 16 ROT ACTION!      \ scan for intel
      ELSE
        ACT-MOVE 1 ROT ACTION!
      THEN
    THEN
  ELSE
    DUP B-HEALTH 30 < IF
      ACT-SHIELD 1 ROT ACTION!
    ELSE
      ACT-MOVE 1 ROT ACTION!
    THEN
  THEN ;

\ Bot dispatch table
CREATE BOT-XTS  ' BOT-RANDOM ,  ' BOT-AGGRO ,  ' BOT-CAUTIOUS ,  ' BOT-HUNTER ,

: DISPATCH-BOT-LOCAL  ( bot# -- )
  DUP CELLS BOT-XTS + @  EXECUTE ;

\ --- Micro-core dispatch (KDOS §8.8) ---
VARIABLE use-ucores  0 use-ucores !

: SETUP-UCORE-SANDBOX  ( bot# core# -- )
  >R >R
  R@ OBS-ADDR                    \ lo = observation buffer
  DUP OBS-SIZE +                 \ hi = lo + 64
  R> R>                          \ ( lo hi bot# core# )
  NIP                            \ ( lo hi core# )
  UCORE-SANDBOX!
;

: DISPATCH-ALL-BOTS  ( -- )
  use-ucores @ IF
    \ Micro-core path: dispatch to cluster 0 (cores 4–7)
    1 CLUSTER-EN!                    \ enable cluster 0
    num-bots @ 0 DO
      I BOT-ALIVE? IF
        I I 4 + SETUP-UCORE-SANDBOX  \ sandbox obs region
        BOT-BUDGET I 4 + UCORE-BUDGET!
        I CELLS BOT-XTS + @  I 4 +  UCORE-RUN
      THEN
    LOOP
    0 CLUSTER-WAIT                   \ wait for cluster 0
    \ Check for timeouts
    num-bots @ 0 DO
      I BOT-ALIVE? IF
        I 4 + UCORE-STATUS 2 = IF   \ status 2 = timeout
          ACT-WAIT 0 I ACTION!       \ forced WAIT
          2 I BOT-STATUS!            \ mark timeout
        THEN
      THEN
    LOOP
  ELSE
    \ Fallback: direct execution on core 0
    num-bots @ 0 DO
      I BOT-ALIVE? IF  I DISPATCH-BOT-LOCAL  THEN
    LOOP
  THEN ;

\ ------------------------------------------------------------
\ §11  Damage System
\ ------------------------------------------------------------
\ Shield absorbs damage first.  Remainder hits health.
\ Returns TRUE if bot was killed.

VARIABLE dmg-target
VARIABLE dmg-attacker
VARIABLE dmg-tick

: APPLY-DAMAGE  ( dmg bot# attacker tick -- killed? )
  dmg-tick !  dmg-attacker !  dmg-target !
  \ Shield absorption
  dmg-target @ BOT-SHIELD@            \ ( dmg shield )
  OVER MIN                            \ ( dmg absorbed )
  dmg-target @ BOT-SHIELD@ OVER - 0 MAX
  dmg-target @ BOT-SHIELD!            \ update shield
  -                                   \ ( remaining = dmg - absorbed )
  DUP 0> IF
    dmg-target @ DUP BOT-HEALTH@ ROT - 0 MAX SWAP BOT-HEALTH!
    \ Log damage event
    dmg-tick @ dmg-target @ EVT-DAMAGE 0 LOG-EVENT
    dmg-target @ BOT-HEALTH@ 0= IF
      \ Bot killed
      1 dmg-target @ BOT-STATUS!
      dmg-target @ DUP BOT-X@ SWAP BOT-Y@
      CELL-EMPTY -ROT GRID!
      dmg-tick @ dmg-target @ EVT-KILL 0 LOG-EVENT
      \ Award kill credit to attacker
      dmg-attacker @ BOT-ALIVE? IF
        dmg-attacker @ DUP BOT-KILLS@ 1+ SWAP BOT-KILLS!
        dmg-attacker @ DUP BOT-SCORE@ 100 + SWAP BOT-SCORE!
      THEN
      TRUE
    ELSE FALSE THEN
  ELSE DROP FALSE THEN ;

\ Award damage-dealt points to the attacker
: SCORE-DAMAGE  ( dmg attacker -- )
  DUP BOT-ALIVE? IF
    DUP BOT-SCORE@ ROT + SWAP BOT-SCORE!
  ELSE 2DROP THEN ;

\ ------------------------------------------------------------
\ §12  Projectile Advancement
\ ------------------------------------------------------------
\ Each tick, active projectiles move one cell along their heading.
\ Collisions: wall → destroy; bot → apply damage; else → move.

VARIABLE adv-proj
VARIABLE adv-tick

: ADV-CLEAR-OLD  ( -- )
  \ Remove projectile marker from old grid cell (if present)
  adv-proj @ PROJ-X@  adv-proj @ PROJ-Y@  GRID@
  CELL-PROJ = IF
    CELL-EMPTY  adv-proj @ PROJ-X@  adv-proj @ PROJ-Y@  GRID!
  THEN ;

: ADVANCE-ONE-PROJ  ( proj# tick -- )
  adv-tick !  adv-proj !
  adv-proj @ PROJ-ACTIVE? 0= IF EXIT THEN
  \ Decrease TTL
  adv-proj @ PROJ-TTL@ 1-
  DUP 0<= IF
    DROP  ADV-CLEAR-OLD
    adv-proj @ PROJ-DEACTIVATE EXIT
  THEN
  adv-proj @ PROJ-TTL!
  \ Compute new position
  adv-proj @ PROJ-HDG@
  DUP DIR-DX + C@  adv-proj @ PROJ-X@ +  WRAP-X  ( hdg nx )
  SWAP
  DUP DIR-DY + C@  adv-proj @ PROJ-Y@ +  WRAP-Y  ( nx hdg ny )
  NIP                                              ( nx ny )
  \ Check target cell
  2DUP GRID@
  DUP CELL-WALL = IF
    \ Hit wall — destroy projectile
    DROP ADV-CLEAR-OLD
    adv-proj @ PROJ-DEACTIVATE  2DROP EXIT
  THEN
  DUP 2 >= OVER 9 <= AND IF
    \ Hit a bot
    2 -  >R                     \ R: target-bot#
    ADV-CLEAR-OLD
    \ Apply damage = power × 10
    adv-proj @ PROJ-POWER@ 10 *
    DUP adv-proj @ PROJ-OWNER@  SCORE-DAMAGE
    R@  adv-proj @ PROJ-OWNER@  adv-tick @  APPLY-DAMAGE DROP
    R> DROP
    adv-proj @ PROJ-DEACTIVATE  2DROP EXIT
  THEN
  \ Powerup or empty — check for pickup destruction
  DUP CELL-HP = OVER CELL-EP = OR IF
    DROP  \ destroy powerup, projectile continues
  ELSE DROP THEN
  \ Move projectile to new position
  ADV-CLEAR-OLD
  2DUP  adv-proj @ PROJ-Y!  adv-proj @ PROJ-X!
  CELL-PROJ -ROT GRID! ;

: ADVANCE-PROJECTILES  ( tick -- )
  MAX-PROJS 0 DO
    I OVER ADVANCE-ONE-PROJ
  LOOP  DROP ;

\ ------------------------------------------------------------
\ §13  Action Resolution
\ ------------------------------------------------------------
\ Resolve in bot-index order: moves, turns, fires, shields, scans

VARIABLE act-bot
VARIABLE act-tick

: RESOLVE-MOVE  ( bot# -- )
  act-bot !
  act-bot @ ACTION@ DROP ACT-MOVE <> IF EXIT THEN
  act-bot @ ACTION@ NIP            \ param = speed
  act-bot @ BOT-HEADING@
  SWAP 0 DO                       \ move 'speed' cells
    DUP DIR-DX + C@
    act-bot @ BOT-X@ +  WRAP-X
    OVER DIR-DY + C@
    act-bot @ BOT-Y@ +  WRAP-Y    ( hdg nx ny )
    2DUP GRID@
    DUP CELL-EMPTY = OVER CELL-HP = OR OVER CELL-EP = OR IF
      \ Check for powerup pickup
      DUP CELL-HP = IF
        act-bot @ BOT-HEALTH@ 25 + 100 MIN  act-bot @ BOT-HEALTH!
        act-tick @ act-bot @  EVT-PICKUP  CELL-HP  LOG-EVENT
      THEN
      DUP CELL-EP = IF
        act-bot @ BOT-ENERGY@ 20 + 100 MIN  act-bot @ BOT-ENERGY!
        act-tick @ act-bot @  EVT-PICKUP  CELL-EP  LOG-EVENT
      THEN
      DROP
      \ Clear old cell
      CELL-EMPTY  act-bot @ BOT-X@  act-bot @ BOT-Y@  GRID!
      \ Update bot position
      OVER act-bot @ BOT-X!
      DUP  act-bot @ BOT-Y!
      \ Mark new cell with bot
      act-bot @ 2 +  -ROT GRID!
      \ Deduct energy
      act-bot @ DUP BOT-ENERGY@ 1- 0 MAX SWAP BOT-ENERGY!
    ELSE
      DROP 2DROP  LEAVE          \ blocked — stop moving
    THEN
  LOOP
  DROP ;  \ drop heading

: RESOLVE-TURN  ( bot# -- )
  act-bot !
  act-bot @ ACTION@ DROP
  DUP ACT-TURNL = IF
    DROP  act-bot @ ACTION@ NIP
    act-bot @ BOT-HEADING@  SWAP -  8 MOD
    DUP 0< IF 8 + THEN
    act-bot @ BOT-HEADING!
  ELSE ACT-TURNR = IF
    act-bot @ ACTION@ NIP
    act-bot @ BOT-HEADING@  +  8 MOD
    act-bot @ BOT-HEADING!
  ELSE
    DROP
  THEN THEN ;

VARIABLE fire-px   \ projectile spawn x
VARIABLE fire-py   \ projectile spawn y

: RESOLVE-FIRE  ( bot# tick -- )
  act-tick !  act-bot !
  act-bot @ ACTION@ DROP ACT-FIRE <> IF EXIT THEN
  act-bot @ ACTION@ NIP            \ ( power )
  1 MAX 3 MIN                      \ clamp power 1–3
  DUP 10 *                         \ ( power cost )
  act-bot @ BOT-ENERGY@ OVER >= IF
    \ Deduct energy
    act-bot @ BOT-ENERGY@ SWAP -  act-bot @ BOT-ENERGY!
    \ Compute spawn position (one cell ahead of bot)
    act-bot @ BOT-HEADING@
    DUP DIR-DX + C@  act-bot @ BOT-X@ +  WRAP-X  fire-px !
    DUP DIR-DY + C@  act-bot @ BOT-Y@ +  WRAP-Y  fire-py !
    DROP                           \ drop heading  ( power )
    \ PROJ-SPAWN ( x y heading power owner -- flag )
    fire-px @  fire-py @  act-bot @ BOT-HEADING@
    3 PICK  act-bot @
    PROJ-SPAWN IF
      act-tick @  act-bot @  EVT-ACTION  ACT-FIRE  LOG-EVENT
    THEN
    DROP                           \ drop original power
  ELSE
    2DROP                          \ drop power + cost
  THEN ;

: RESOLVE-SHIELD  ( bot# -- )
  act-bot !
  act-bot @ ACTION@ DROP ACT-SHIELD <> IF EXIT THEN
  act-bot @ ACTION@ NIP            \ ( strength )
  DUP 1 MAX 3 MIN                  \ clamp 1–3
  DUP 5 *                          \ ( str cost )
  act-bot @ BOT-ENERGY@ OVER >= IF
    act-bot @ BOT-ENERGY@ SWAP -  act-bot @ BOT-ENERGY!
    act-bot @ BOT-SHIELD@ +  255 MIN  act-bot @ BOT-SHIELD!
  ELSE
    2DROP
  THEN ;

: RESOLVE-SCAN  ( bot# -- )
  act-bot !
  act-bot @ ACTION@ DROP ACT-SCAN <> IF EXIT THEN
  act-bot @ BOT-ENERGY@ 2 >= IF
    act-bot @ BOT-ENERGY@ 2 -  act-bot @ BOT-ENERGY!
    1  scan-flags act-bot @ + C!   \ flag for next obs gen
  THEN ;

: RESOLVE-ACTIONS  ( tick -- )
  act-tick !
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF
      I RESOLVE-MOVE
      I RESOLVE-TURN
      I act-tick @ RESOLVE-FIRE
      I RESOLVE-SHIELD
      I RESOLVE-SCAN
      \ Log action
      act-tick @ I  EVT-ACTION
      I ACTION@ DROP              \ action code as data
      LOG-EVENT
    THEN
  LOOP ;

\ ------------------------------------------------------------
\ §14  Shield Decay & Energy Regen
\ ------------------------------------------------------------

: DECAY-SHIELDS  ( -- )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF
      I BOT-SHIELD@ DUP 0> IF
        1- I BOT-SHIELD!
      ELSE DROP THEN
    THEN
  LOOP ;

: REGEN-ENERGY  ( -- )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF
      I BOT-ENERGY@  1+ 100 MIN  I BOT-ENERGY!
    THEN
  LOOP ;

\ Check win condition
: CHECK-WIN  ( -- winner|-1 )
  ALIVE-COUNT 1 <= IF
    MAX-BOTS 0 DO
      I BOT-ALIVE? IF  I  UNLOOP EXIT THEN
    LOOP
    -1    \ all dead → draw
  ELSE
    -1    \ match continues
  THEN ;

\ ------------------------------------------------------------
\ §15  Checkpoint
\ ------------------------------------------------------------

: CHECKPOINT  ( tick -- )
  ckpt-buf B.ZERO
  GRID-DATA GRID-CELLS CRC32       ckpt-buf B.DATA !
  BOTS-DATA MAX-BOTS BOT-REC * CRC32  ckpt-buf B.DATA 8 + !
  ( tick )  ckpt-buf B.DATA 16 + W!
  0 EVT-CHECKPOINT 0 LOG-EVENT ;

\ ------------------------------------------------------------
\ §16  Seed Commit / Reveal (KDOS Crypto)
\ ------------------------------------------------------------

: SEED-GENERATE  ( -- )
  4 0 DO
    RANDOM  match-seed B.DATA  I 3 LSHIFT +  !
  LOOP ;

: SEED-COMMIT  ( -- )
  match-seed B.DATA 32  seed-commit B.DATA  SHA3 ;

CREATE seed-verify-tmp 32 ALLOT
: SEED-VERIFY  ( -- flag )
  match-seed B.DATA 32  seed-verify-tmp  SHA3
  seed-commit B.DATA  seed-verify-tmp  32  VERIFY ;

\ ------------------------------------------------------------
\ §17  Match Receipt
\ ------------------------------------------------------------

: GEN-RECEIPT  ( tick winner -- )
  match-receipt B.ZERO
  match-receipt B.DATA >R
  \ +0: match-seed (32 bytes)
  match-seed B.DATA  R@  32 CMOVE
  \ +32: seed-commit (32 bytes)
  seed-commit B.DATA  R@ 32 +  32 CMOVE
  \ +64: tick count (u16)
  SWAP  R@ 64 + W!
  \ +66: winner (u8)
  R@ 66 + C!
  \ +67: alive-count at end
  ALIVE-COUNT  R@ 67 + C!
  \ +68: bot scores (4 × u16 = 8 bytes)
  MAX-BOTS 0 DO
    I BOT-SCORE@  R@ 68 +  I 2* +  W!
  LOOP
  \ +76: event hash chain (32 bytes)
  log-hash  R@ 76 +  32 CMOVE
  \ +108: state root = SHA-3( grid || bot-state )
  SHA3-INIT
  GRID-DATA GRID-CELLS SHA3-UPDATE
  BOTS-DATA MAX-BOTS BOT-REC * SHA3-UPDATE
  R@ 108 + SHA3-FINAL
  R> DROP ;

: SAVE-RECEIPT  ( -- )
  match-receipt S" receipt" SAVE-BUFFER ;

\ ------------------------------------------------------------
\ §18  TUI — Arena Viewer
\ ------------------------------------------------------------

: CELL-CHAR  ( cell -- char )
  DUP CELL-EMPTY = IF DROP  [CHAR] .  EXIT THEN
  DUP CELL-WALL  = IF DROP  [CHAR] #  EXIT THEN
  DUP CELL-PROJ  = IF DROP  [CHAR] *  EXIT THEN
  DUP CELL-HP    = IF DROP  [CHAR] +  EXIT THEN
  DUP CELL-EP    = IF DROP  [CHAR] $  EXIT THEN
  DUP 2 >= OVER 9 <= AND IF
    2 -  [CHAR] A +  EXIT
  THEN
  DROP [CHAR] ? ;

: CELL-COLOR  ( cell -- )
  DUP 2 >= OVER 9 <= AND IF
    2 -
    CASE
      0 OF 2 FG ENDOF
      1 OF 4 FG ENDOF
      2 OF 5 FG ENDOF
      3 OF 3 FG ENDOF
    ENDCASE
    BOLD EXIT
  THEN
  DUP CELL-WALL = IF DROP 7 FG DIM EXIT THEN
  DUP CELL-PROJ = IF DROP 1 FG BOLD EXIT THEN
  DUP CELL-HP   = IF DROP 2 FG EXIT THEN
  DUP CELL-EP   = IF DROP 3 FG EXIT THEN
  DROP  RESET-COLOR ;

: DRAW-GRID  ( -- )
  GRID-H 0 DO
    1 I 1+ AT-XY
    GRID-W 0 DO
      I J GRID@
      DUP CELL-COLOR
      CELL-CHAR EMIT
      RESET-COLOR
    LOOP
  LOOP ;

: DRAW-SIDEBAR  ( tick -- )
  35 1 AT-XY  ." Tick: " .
  35 2 AT-XY  ." Projs: " PROJ-COUNT .
  MAX-BOTS 0 DO
    35 I 4 + AT-XY
    I [CHAR] A + EMIT  ." : "
    I BOT-ALIVE? IF
      ."  HP=" I BOT-HEALTH@ 3 .R
      ."  E="  I BOT-ENERGY@ 3 .R
      ."  S="  I BOT-SHIELD@ 2 .R
      ."  K="  I BOT-KILLS@  .
      ."  Sc=" I BOT-SCORE@  .
    ELSE
      I BOT-STATUS@ 2 = IF
        ." [TIMEOUT]"
      ELSE
        ." [DEAD]"
      THEN
    THEN
  LOOP
  35 9 AT-XY  ." Alive: " ALIVE-COUNT .
  35 10 AT-XY ." Events: " log-count @ .
  35 11 AT-XY ." HBW: " hbw-ok @ IF ." Yes" ELSE ." No" THEN ;

: DRAW-ARENA  ( tick -- )
  DRAW-GRID  DRAW-SIDEBAR ;

\ ------------------------------------------------------------
\ §19  Match Loop (pipeline-based tick)
\ ------------------------------------------------------------

VARIABLE match-running
VARIABLE match-tick
VARIABLE match-max-ticks
VARIABLE num-bots

\ Extension hooks — net.f patches these after load
VARIABLE tick-hook       ' NOOP tick-hook !
VARIABLE match-end-hook  ' NOOP match-end-hook !

: INIT-MATCH  ( n-bots max-ticks -- )
  match-max-ticks !
  DUP num-bots !
  GRID-CLEAR
  BOTS-DATA MAX-BOTS BOT-REC * ERASE
  action-buf B.ZERO
  PROJS-CLEAR
  scan-flags MAX-BOTS ERASE
  LOG-RESET
  SEED-GENERATE
  SEED-COMMIT
  PRNG-SEED
  PLACE-WALLS
  0 DO  I INIT-BOT  LOOP
  0 match-tick !
  1 match-running ! ;

\ Pipeline tick: 11-step deterministic simulation
: TICK  ( -- )
  \ 1. Generate observations (including radar + proj-radar)
  GEN-ALL-OBS
  \ 2. Clear action buffer
  ACTIONS-CLEAR
  \ 3. Dispatch bots, collect actions
  DISPATCH-ALL-BOTS
  \ 4. Resolve all actions in bot-index order
  match-tick @ RESOLVE-ACTIONS
  \ 5. Advance projectiles (move, hit detection, damage)
  match-tick @ ADVANCE-PROJECTILES
  \ 6. Decay shields (−1 per tick)
  DECAY-SHIELDS
  \ 7. Regenerate energy (+1 per tick, cap 100)
  REGEN-ENERGY
  \ 8. Periodic powerup spawns
  20 PRNG-RANGE 0= IF CELL-HP PLACE-POWERUP THEN
  30 PRNG-RANGE 0= IF CELL-EP PLACE-POWERUP THEN
  \ 9. Checkpoint if interval reached
  match-tick @ CKPT-INTERVAL MOD 0= IF
    match-tick @ CHECKPOINT
  THEN
  \ 10. Clear scan flags (consumed during obs gen)
  scan-flags MAX-BOTS ERASE
  \ 11. Advance tick counter
  1 match-tick +!
  \ Extension hook (net.f hooks spectator broadcast here)
  tick-hook @ EXECUTE ;

: RUN-MATCH  ( n-bots max-ticks -- winner )
  INIT-MATCH
  PAGE
  BEGIN
    TICK
    match-tick @ DRAW-ARENA
    CHECK-WIN DUP 0>= IF
      \ Winner found
      DUP match-end-hook @ EXECUTE
      match-tick @ SWAP GEN-RECEIPT
      0 match-running !
      EXIT
    THEN
    DROP
    match-tick @  match-max-ticks @ >= IF
      \ Time limit — highest score wins
      0  0
      num-bots @ 0 DO
        I BOT-SCORE@  OVER > IF
          2DROP  I  I BOT-SCORE@
        THEN
      LOOP  DROP
      DUP match-end-hook @ EXECUTE
      match-tick @ SWAP GEN-RECEIPT
      0 match-running !
      EXIT
    THEN
    KEY? IF KEY 27 = IF  0 match-running !  -1 EXIT  THEN THEN
  AGAIN ;

\ ------------------------------------------------------------
\ §20  Tournament Framework
\ ------------------------------------------------------------

CREATE tourney-cfg  8 ALLOT

: T-STYLE@      tourney-cfg     C@ ;
: T-ENTRANTS@   tourney-cfg 1 + C@ ;
: T-BPM@        tourney-cfg 2 + C@ ;
: T-MATCHLEN@   tourney-cfg 3 + W@ ;
: T-ROUNDS@     tourney-cfg 5 + C@ ;
: T-BO@         tourney-cfg 6 + C@ ;
: T-FLAGS@      tourney-cfg 7 + C@ ;

: T-STYLE!      tourney-cfg     C! ;
: T-ENTRANTS!   tourney-cfg 1 + C! ;
: T-BPM!        tourney-cfg 2 + C! ;
: T-MATCHLEN!   tourney-cfg 3 + W! ;
: T-ROUNDS!     tourney-cfg 5 + C! ;
: T-BO!         tourney-cfg 6 + C! ;
: T-FLAGS!      tourney-cfg 7 + C! ;

\ Leaderboard: 8 bytes per entrant (wins:2 losses:2 draws:2 score:2)
CREATE leaderboard  256 ALLOT

: LB-ADDR  ( idx -- addr )  3 LSHIFT leaderboard + ;
: LB-WINS@   ( idx -- n )  LB-ADDR     W@ ;
: LB-LOSSES@ ( idx -- n )  LB-ADDR 2 + W@ ;
: LB-DRAWS@  ( idx -- n )  LB-ADDR 4 + W@ ;
: LB-SCORE@  ( idx -- n )  LB-ADDR 6 + W@ ;

: LB-WIN!    ( idx -- )  LB-ADDR     DUP W@ 1+ SWAP W! ;
: LB-LOSS!   ( idx -- )  LB-ADDR 2 + DUP W@ 1+ SWAP W! ;
: LB-DRAW!   ( idx -- )  LB-ADDR 4 + DUP W@ 1+ SWAP W! ;
: LB-ADD-SC  ( sc idx -- ) LB-ADDR 6 + DUP W@ ROT + SWAP W! ;

: LB-RESET  leaderboard 256 ERASE ;

: .LEADERBOARD  ( -- )
  CR ." === LEADERBOARD ===" CR
  ."  #  W   L   D   Score" CR
  T-ENTRANTS@ 0 DO
    I 2 .R  ."  "
    I LB-WINS@   3 .R
    I LB-LOSSES@ 3 .R
    I LB-DRAWS@  3 .R
    I LB-SCORE@  6 .R  CR
  LOOP ;

: RR-MATCHES  ( -- total )
  T-ENTRANTS@ DUP 1-  * 2 / ;

: RUN-RR-TOURNAMENT  ( -- )
  LB-RESET
  CR ." Round-Robin Tournament: " T-ENTRANTS@ . ." entrants" CR
  T-ENTRANTS@ 1- 0 DO
    T-ENTRANTS@ I 1+ DO
      CR ." Match: Bot " J . ." vs Bot " I . CR
      2 T-MATCHLEN@ RUN-MATCH
      DUP 0>= IF
        DUP J = IF  J LB-WIN!  I LB-LOSS!
        ELSE        I LB-WIN!  J LB-LOSS!
        THEN
      ELSE
        DROP  J LB-DRAW!  I LB-DRAW!
      THEN
    LOOP
  LOOP
  .LEADERBOARD ;

: RUN-FFA  ( -- )
  LB-RESET
  T-ENTRANTS@ MAX-BOTS MIN  T-MATCHLEN@  RUN-MATCH
  DUP 0>= IF  DUP LB-WIN!  THEN  DROP
  .LEADERBOARD ;

\ ------------------------------------------------------------
\ §21  Top-Level Commands
\ ------------------------------------------------------------

: ARENA-DEMO  ( -- )
  HBW-INIT
  2 DEFAULT-TICKS RUN-MATCH
  CR ." Match complete.  Winner: "
  DUP 0>= IF  [CHAR] A + EMIT  ELSE DROP ." Draw"  THEN
  CR
  SAVE-RECEIPT
  ." Receipt saved." CR ;

: ARENA-DEMO4  ( -- )
  HBW-INIT
  4 DEFAULT-TICKS RUN-MATCH
  CR ." Match complete.  Winner: "
  DUP 0>= IF  [CHAR] A + EMIT  ELSE DROP ." Draw"  THEN
  CR ;

: ARENA-RR  ( -- )
  HBW-INIT
  0 T-STYLE!
  4 T-ENTRANTS!
  2 T-BPM!
  DEFAULT-TICKS T-MATCHLEN!
  1 T-BO!
  0 T-FLAGS!
  RUN-RR-TOURNAMENT ;

: ARENA-STATUS  ( -- )
  CR ." === World-Secure Arena ===" CR
  ." Grid: " GRID-W . ." x" GRID-H . CR
  ." Max bots: " MAX-BOTS . CR
  ." PRNG: xoshiro256**" CR
  ." Crypto: SHA-3 + CRC32" CR
  ." Cores: " NCORES .
  ." (Full: " N-FULL . ." )" CR
  ." HBW: "
  hbw-ok @ IF
    ." allocated (" HBW-FREE-BYTES . ." free)"
  ELSE
    ." fallback (regular RAM)"
  THEN CR
  ." Micro-cores: "
  use-ucores @ IF ." enabled" ELSE ." disabled (direct exec)" THEN CR
  ." Heap free: " HEAP-FREE-BYTES . ." bytes" CR ;

: ARENA-HELP  ( -- )
  CR ." World-Secure Bot Arena Commands:" CR
  ."   ARENA-DEMO    — Run 2-bot demo match" CR
  ."   ARENA-DEMO4   — Run 4-bot demo match" CR
  ."   ARENA-RR      — Run 4-bot round-robin tournament" CR
  ."   ARENA-STATUS  — Show arena configuration" CR
  ."   .LEADERBOARD  — Show tournament standings" CR
  CR ." Network Commands (via net.f):" CR
  ."   NET-START     — Start TCP+UDP server" CR
  ."   NET-STOP      — Stop server" CR
  ."   NET-STATUS    — Show connections + stats" CR
  CR ." Replay Commands (via replay.f):" CR
  ."   REPLAY-LAST   — Replay last match" CR
  ."   REPLAY-VERIFY — Verify replay integrity" CR
  CR ."   ARENA-HELP    — This message" CR ;

CR ." World-Secure arena loaded.  Type ARENA-HELP for commands." CR

\ Load additional modules
S" tui.f" FSLOAD
S" net.f" FSLOAD
S" replay.f" FSLOAD
