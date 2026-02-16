\ ============================================================
\ World-Secure: Bot Arena for Megapad-64 / KDOS
\ ============================================================
\ Prototype — runs on current KDOS (major cores only).
\ Bots execute as regular Forth words (not sandboxed).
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
16      CONSTANT BOT-REC       \ bytes per bot
64      CONSTANT OBS-SIZE      \ observation = 1 tile
2       CONSTANT ACT-SIZE      \ action = 2 bytes
3600    CONSTANT DEFAULT-TICKS
60      CONSTANT CKPT-INTERVAL \ checkpoint every N ticks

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

\ Bot-state field offsets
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

\ Observation field offsets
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

\ Spinlock assignments (arena-specific; 0-3+7 reserved by KDOS)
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
\ §2  Buffers (KDOS Buffer Subsystem)
\ ------------------------------------------------------------

0 1 GRID-CELLS BUFFER arena-grid      \ 32×32 cells
0 1 64         BUFFER bot-state       \ 4×16B = 1 tile
0 1 OBS-SIZE   BUFFER obs-0           \ observation buffers
0 1 OBS-SIZE   BUFFER obs-1
0 1 OBS-SIZE   BUFFER obs-2
0 1 OBS-SIZE   BUFFER obs-3
0 1 8          BUFFER action-buf      \ 4×2B actions (padded to 8)
0 1 4096       BUFFER event-log       \ 512 × 8-byte entries
0 1 256        BUFFER match-receipt
0 1 128        BUFFER ckpt-buf        \ checkpoint scratch

\ PRNG state + seed
0 1 32         BUFFER prng-state      \ xoshiro256** : 4 × u64
0 1 32         BUFFER match-seed      \ TRNG seed
0 1 32         BUFFER seed-commit     \ SHA-3 commitment

\ Observation buffer table (for indexed access)
CREATE OBS-TABLE
  obs-0 ,  obs-1 ,  obs-2 ,  obs-3 ,

: OBS-BUF  ( bot# -- desc )  CELLS OBS-TABLE + @ ;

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
  \ s[0..1] = SHA-3( seed || "xoshiro-init-0" )
  \ s[2..3] = SHA-3( seed || "xoshiro-init-1" )
  \ Simplified: hash the seed twice with different extra bytes
  SHA3-INIT
  match-seed B.DATA 32 SHA3-UPDATE
  0 prng-state B.DATA !           \ domain byte 0
  prng-state B.DATA 1 SHA3-UPDATE
  prng-state B.DATA SHA3-FINAL    \ writes 32 bytes → s[0], s[1] (first 16)
  SHA3-INIT
  match-seed B.DATA 32 SHA3-UPDATE
  1 prng-state B.DATA !           \ domain byte 1
  prng-state B.DATA 1 SHA3-UPDATE
  prng-state B.DATA 16 + SHA3-FINAL  \ → s[2], s[3]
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

\ Event packing with SHA-3 hash chain:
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
  GRID-W *  +  arena-grid B.DATA + ;

: GRID@  ( x y -- cell )  GRID-ADDR C@ ;
: GRID!  ( cell x y -- )  GRID-ADDR C! ;

: WRAP-X  ( x -- x' )  GRID-W MOD  DUP 0< IF GRID-W + THEN ;
: WRAP-Y  ( y -- y' )  GRID-H MOD  DUP 0< IF GRID-H + THEN ;

: GRID-CLEAR  ( -- )  arena-grid B.ZERO ;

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

: BOT-ADDR  ( bot# -- addr )  BOT-REC *  bot-state B.DATA + ;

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
\ §7  Observation Generation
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

: GEN-OBS  ( bot# -- )
  DUP OBS-BUF B.DATA >R   \ R: obs-addr
  DUP R@ FILL-LOCAL-VIEW
  DUP BOT-HEALTH@  R@ OB.HEALTH + C!
  DUP BOT-ENERGY@  R@ OB.ENERGY + C!
  DUP BOT-SHIELD@  R@ OB.SHIELD + C!
  DUP BOT-HEADING@ R@ OB.HEADING + C!
  DUP BOT-X@       R@ OB.XY + C!
  DUP BOT-Y@       R@ OB.XY 1+ + C!
  DROP
  ALIVE-COUNT       R@ OB.ALIVE + C!
  \ radar + proj-radar: simplified — zero for now
  R@ OB.RADAR +  16 ERASE
  R> DROP ;

: GEN-ALL-OBS  ( -- )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF  I GEN-OBS  THEN
  LOOP ;

\ ------------------------------------------------------------
\ §8  Bot Runtime Vocabulary (for simulated bots)
\ ------------------------------------------------------------
\ In the prototype, bots are regular Forth words that receive
\ their bot# on the stack and write to the action buffer.
\
\ Bot word signature:  ( bot# -- )
\ The bot reads its observation via OBS-BUF and writes its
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
: B-OBS@       ( off bot# -- byte )  OBS-BUF B.DATA + C@ ;
: B-HEALTH     ( bot# -- n )  OB.HEALTH SWAP B-OBS@ ;
: B-ENERGY     ( bot# -- n )  OB.ENERGY SWAP B-OBS@ ;
: B-CELL       ( dx dy bot# -- cell )
  >R  5 * +  OB.VIEW +  R> B-OBS@ ;

\ ------------------------------------------------------------
\ §9  Sample Bots
\ ------------------------------------------------------------

\ Random bot: picks a random action each tick
: BOT-RANDOM  ( bot# -- )
  >R
  7 PRNG-RANGE                  \ action code 0–6
  DUP ACT-FIRE = IF
    3 PRNG-RANGE 1+             \ power 1–3
  ELSE DUP ACT-MOVE = IF
    2 PRNG-RANGE 1+             \ speed 1–2
  ELSE DUP ACT-SHIELD = IF
    3 PRNG-RANGE 1+             \ strength 1–3
  ELSE DUP ACT-SCAN = IF
    16 PRNG-RANGE 1+            \ range 1–16
  ELSE DUP ACT-TURNL = IF
    7 PRNG-RANGE 1+             \ steps 1–7
  ELSE DUP ACT-TURNR = IF
    7 PRNG-RANGE 1+
  ELSE
    0                           \ param for WAIT
  THEN THEN THEN THEN THEN THEN
  R> ACTION! ;

\ Aggressive bot: always fires if energy allows, else moves forward
: BOT-AGGRO  ( bot# -- )
  DUP B-ENERGY 10 >= IF
    ACT-FIRE 2 ROT ACTION!     \ fire power 2
  ELSE
    ACT-MOVE 1 ROT ACTION!     \ move speed 1
  THEN ;

\ Cautious bot: shield up if health < 50, else move
: BOT-CAUTIOUS  ( bot# -- )
  DUP B-HEALTH 50 < IF
    ACT-SHIELD 2 ROT ACTION!
  ELSE
    ACT-MOVE 1 ROT ACTION!
  THEN ;

\ Bot dispatch table
CREATE BOT-XTS  ' BOT-RANDOM ,  ' BOT-AGGRO ,  ' BOT-CAUTIOUS ,  ' BOT-RANDOM ,

: DISPATCH-BOT  ( bot# -- )
  DUP CELLS BOT-XTS + @  SWAP  \ ( xt bot# )
  OVER EXECUTE ;

\ ------------------------------------------------------------
\ §10  Action Resolution
\ ------------------------------------------------------------

: RESOLVE-MOVE  ( bot# -- )
  DUP ACTION@ DROP ACT-MOVE <> IF DROP EXIT THEN
  DUP ACTION@ NIP              \ param = speed
  OVER BOT-HEADING@
  SWAP 0 DO                    \ move 'speed' cells
    DUP DIR-DX + C@            \ dx
    2 PICK BOT-X@ +  WRAP-X
    OVER DIR-DY + C@           \ dy
    3 PICK BOT-Y@ +  WRAP-Y
    2DUP GRID@ CELL-EMPTY = IF
      \ Clear old cell
      3 PICK DUP BOT-X@  SWAP BOT-Y@  CELL-EMPTY -ROT GRID!
      \ Move bot
      OVER  3 PICK BOT-X!
      DUP   3 PICK BOT-Y!
      \ Set new cell
      3 PICK 2 +  -ROT GRID!
      \ Deduct energy
      3 PICK DUP BOT-ENERGY@ 1- 0 MAX SWAP BOT-ENERGY!
    ELSE
      2DROP  LEAVE
    THEN
  LOOP
  DROP DROP ;

: RESOLVE-TURN  ( bot# -- )
  DUP ACTION@ DROP
  DUP ACT-TURNL = IF
    DROP  DUP ACTION@ NIP     \ steps
    OVER BOT-HEADING@  SWAP -  8 MOD
    DUP 0< IF 8 + THEN
    SWAP BOT-HEADING!
  ELSE ACT-TURNR = IF
    DUP ACTION@ NIP
    OVER BOT-HEADING@  +  8 MOD
    SWAP BOT-HEADING!
  ELSE
    DROP DROP
  THEN THEN ;

: RESOLVE-FIRE  ( bot# tick -- )
  SWAP DUP ACTION@ DROP ACT-FIRE <> IF DROP DROP EXIT THEN
  DUP ACTION@ NIP              \ power
  DUP 10 * >R                  \ energy cost → R
  OVER BOT-ENERGY@  R@ >= IF
    OVER DUP BOT-ENERGY@  R@ -  SWAP BOT-ENERGY!
    \ Place projectile in front of bot
    OVER BOT-HEADING@
    2 PICK BOT-X@  OVER DIR-DX + C@ +  WRAP-X
    3 PICK BOT-Y@  OVER DIR-DY + C@ +  WRAP-Y   ( bot# power hdg nx ny )
    2DUP GRID@ CELL-EMPTY = IF
      CELL-PROJ -ROT GRID!
      \ Log fire event
      ROT SWAP  EVT-ACTION  0  LOG-EVENT  ( simplified )
    ELSE
      2DROP
    THEN
    DROP
  ELSE DROP
  THEN
  R> DROP  DROP ;

\ Simplified resolution — real version handles all action types
: RESOLVE-ACTIONS  ( tick -- )
  MAX-BOTS 0 DO
    I BOT-ALIVE? IF
      I RESOLVE-MOVE
      I RESOLVE-TURN
      I OVER RESOLVE-FIRE
    THEN
  LOOP  DROP ;

\ Energy regen: +1 per tick, capped at 100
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
\ §11  Checkpoint
\ ------------------------------------------------------------

: CHECKPOINT  ( tick -- )
  \ CRC32 of grid + bot-state for quick integrity check
  ckpt-buf B.ZERO
  arena-grid B.DATA GRID-CELLS CRC32  ckpt-buf B.DATA !
  bot-state  B.DATA 64 CRC32         ckpt-buf B.DATA 8 + !
  ( tick )  ckpt-buf B.DATA 16 + W!
  \ Log checkpoint event
  0 EVT-CHECKPOINT 0 LOG-EVENT ;

\ ------------------------------------------------------------
\ §12  Seed Commit / Reveal (KDOS Crypto)
\ ------------------------------------------------------------

: SEED-GENERATE  ( -- )
  \ Fill match-seed from TRNG
  4 0 DO
    RANDOM  match-seed B.DATA  I 3 LSHIFT +  !
  LOOP ;

: SEED-COMMIT  ( -- )
  match-seed B.DATA 32  seed-commit B.DATA  SHA3 ;

: SEED-VERIFY  ( -- flag )
  \ Recompute commitment and compare
  CREATE seed-tmp 32 ALLOT
  match-seed B.DATA 32  seed-tmp  SHA3
  seed-commit B.DATA  seed-tmp  32  VERIFY
;

\ ------------------------------------------------------------
\ §13  Match Receipt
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
  \ +108: state root = SHA-3(grid || bot-state)
  SHA3-INIT
  arena-grid B.DATA GRID-CELLS SHA3-UPDATE
  bot-state  B.DATA 64 SHA3-UPDATE
  R@ 108 + SHA3-FINAL
  R> DROP ;

\ Save receipt to filesystem
: SAVE-RECEIPT  ( -- )
  match-receipt S" receipt" SAVE-BUFFER ;

\ ------------------------------------------------------------
\ §14  TUI — Arena Viewer
\ ------------------------------------------------------------

\ Cell character map
: CELL-CHAR  ( cell -- char )
  DUP CELL-EMPTY = IF DROP  [CHAR] .  EXIT THEN
  DUP CELL-WALL  = IF DROP  [CHAR] #  EXIT THEN
  DUP CELL-PROJ  = IF DROP  [CHAR] *  EXIT THEN
  DUP CELL-HP    = IF DROP  [CHAR] +  EXIT THEN
  DUP CELL-EP    = IF DROP  [CHAR] $  EXIT THEN
  DUP 2 >= OVER 9 <= AND IF
    2 -  [CHAR] A +  EXIT      \ bots → A B C D
  THEN
  DROP [CHAR] ? ;

\ Cell color
: CELL-COLOR  ( cell -- )
  DUP 2 >= OVER 9 <= AND IF    \ bot colors
    2 -
    CASE
      0 OF 2 FG ENDOF          \ A = green
      1 OF 4 FG ENDOF          \ B = blue
      2 OF 5 FG ENDOF          \ C = magenta
      3 OF 3 FG ENDOF          \ D = yellow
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
  MAX-BOTS 0 DO
    35 I 3 + AT-XY
    I [CHAR] A + EMIT  ." : "
    I BOT-ALIVE? IF
      ."  HP=" I BOT-HEALTH@ .
      ."  E="  I BOT-ENERGY@ .
      ."  S="  I BOT-SHIELD@ .
      ."  Sc=" I BOT-SCORE@  .
    ELSE
      ." [DEAD]"
    THEN
  LOOP
  35 8 AT-XY  ." Alive: " ALIVE-COUNT .
  35 9 AT-XY  ." Events: " log-count @ . ;

: DRAW-ARENA  ( tick -- )
  DRAW-GRID  DRAW-SIDEBAR ;

\ ------------------------------------------------------------
\ §15  Match Loop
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
  bot-state B.ZERO
  action-buf B.ZERO
  LOG-RESET
  SEED-GENERATE
  SEED-COMMIT
  PRNG-SEED
  PLACE-WALLS
  0 DO  I INIT-BOT  LOOP
  0 match-tick !
  1 match-running ! ;

: TICK  ( -- )
  GEN-ALL-OBS
  ACTIONS-CLEAR
  num-bots @ 0 DO
    I BOT-ALIVE? IF  I DISPATCH-BOT  THEN
  LOOP
  match-tick @ RESOLVE-ACTIONS
  REGEN-ENERGY
  \ Periodic powerups
  20 PRNG-RANGE 0= IF CELL-HP PLACE-POWERUP THEN
  30 PRNG-RANGE 0= IF CELL-EP PLACE-POWERUP THEN
  \ Checkpoint
  match-tick @ CKPT-INTERVAL MOD 0= IF
    match-tick @ CHECKPOINT
  THEN
  1 match-tick +!
  tick-hook @ EXECUTE ;          \ net.f hooks spectator broadcast here

: RUN-MATCH  ( n-bots max-ticks -- winner )
  INIT-MATCH
  PAGE
  BEGIN
    TICK
    match-tick @ DRAW-ARENA
    CHECK-WIN DUP 0>= IF
      \ Winner found
      DUP match-end-hook @ EXECUTE   \ broadcast end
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
      DUP match-end-hook @ EXECUTE   \ broadcast end
      match-tick @ SWAP GEN-RECEIPT
      0 match-running !
      EXIT
    THEN
    KEY? IF KEY 27 = IF  0 match-running !  -1 EXIT  THEN THEN
  AGAIN ;

\ ------------------------------------------------------------
\ §16  Tournament Framework
\ ------------------------------------------------------------

\ Tournament config structure (8 bytes)
\ +0 style(u8) +1 entrants(u8) +2 bots/match(u8) +3 match-len(u16)
\ +5 rounds(u8) +6 bo-count(u8) +7 flags(u8)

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
\ Max 32 entrants = 256 bytes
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

\ Round-Robin: generate all pairs
: RR-MATCHES  ( -- total )
  T-ENTRANTS@ DUP 1-  * 2 / ;

: RUN-RR-TOURNAMENT  ( -- )
  LB-RESET
  CR ." Round-Robin Tournament: " T-ENTRANTS@ . ." entrants" CR
  T-ENTRANTS@ 1- 0 DO
    T-ENTRANTS@ I 1+ DO
      CR ." Match: Bot " J . ." vs Bot " I . CR
      \ For simplicity, always 2-bot matches with default bot XTs
      2 T-MATCHLEN@ RUN-MATCH     ( -- winner )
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

\ FFA: single match with all entrants (up to 4)
: RUN-FFA  ( -- )
  LB-RESET
  T-ENTRANTS@ MAX-BOTS MIN  T-MATCHLEN@  RUN-MATCH
  DUP 0>= IF  DUP LB-WIN!  THEN  DROP
  .LEADERBOARD ;

\ ------------------------------------------------------------
\ §17  Top-Level Commands
\ ------------------------------------------------------------

\ Quick 2-bot demo match
: ARENA-DEMO  ( -- )
  2 DEFAULT-TICKS RUN-MATCH
  CR ." Match complete.  Winner: "
  DUP 0>= IF  [CHAR] A + EMIT  ELSE DROP ." Draw"  THEN
  CR
  SAVE-RECEIPT
  ." Receipt saved." CR ;

\ Quick 4-bot demo
: ARENA-DEMO4  ( -- )
  4 DEFAULT-TICKS RUN-MATCH
  CR ." Match complete.  Winner: "
  DUP 0>= IF  [CHAR] A + EMIT  ELSE DROP ." Draw"  THEN
  CR ;

\ Configure and run round-robin
: ARENA-RR  ( -- )
  0 T-STYLE!        \ round-robin
  4 T-ENTRANTS!
  2 T-BPM!
  DEFAULT-TICKS T-MATCHLEN!
  1 T-BO!
  0 T-FLAGS!
  RUN-RR-TOURNAMENT ;

\ Status
: ARENA-STATUS  ( -- )
  CR ." === World-Secure Arena ===" CR
  ." Grid: " GRID-W . ." x" GRID-H . CR
  ." Max bots: " MAX-BOTS . CR
  ." PRNG: xoshiro256**" CR
  ." Crypto: SHA-3 + CRC32" CR
  ." Cores: " NCORES . CR
  ." Heap free: " HEAP-FREE-BYTES . ." bytes" CR
  ." Buffers:" CR  BUFFERS ;

\ Help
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
  ."   ARENA-HELP    — This message" CR ;

CR ." World-Secure arena loaded.  Type ARENA-HELP for commands." CR

\ Load networking module
S" net.f" FSLOAD
