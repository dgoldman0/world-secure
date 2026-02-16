\ ============================================================
\ Geochunk Worlds: Core World Engine
\ ============================================================
\ Persistent worldcraft MMO for Megapad-64 / KDOS
\ 16-core heterogeneous SoC:
\   Full cores 0–3: simulation, validation, TUI, network
\   Micro-clusters: recipe execution, constraint checks
\
\ Tile-heavy data (chunks, map, nav) in HBW memory.
\ Operational data (ledger, certificates, player) in Bank 0.
\
\ Load via:  S" world.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Constants
\ ------------------------------------------------------------

: NOOP ;

\ Chunk geometry constants
16       CONSTANT CHUNK-W        \ cells per chunk side
16       CONSTANT CHUNK-H
4        CONSTANT CHUNK-LAYERS   \ vertical layers
1024     CONSTANT CHUNK-CELLS    \ W × H × L  (16×16×4)
4        CONSTANT CELL-SIZE      \ bytes per cell (material, height, flags, meta)
4096     CONSTANT CHUNK-GEO-SZ   \ CHUNK-CELLS × CELL-SIZE
64       CONSTANT CHUNK-HDR-SZ   \ chunk header = 1 tile
64       CONSTANT CHUNK-BND-SZ   \ boundary contract = 1 tile
256      CONSTANT CHUNK-NAV-SZ   \ nav mesh = 4 tiles
128      CONSTANT CHUNK-CERT-SZ  \ certificate = 2 tiles
4608     CONSTANT CHUNK-TOTAL    \ HDR+GEO+BND+NAV+CERT

\ World map
256      CONSTANT MAP-SLOTS      \ hash table slots
16       CONSTANT MAP-SLOT-SZ    \ bytes per slot
4096     CONSTANT MAP-TABLE-SZ   \ MAP-SLOTS × MAP-SLOT-SZ
4        CONSTANT MAX-LOADED     \ chunks in HBW cache simultaneously

\ Player constants
32       CONSTANT PLAYER-REC     \ bytes per player record
3        CONSTANT MAX-PLAYERS    \ TCP limit
128      CONSTANT LEDGER-ENTRIES \ ring buffer entries
32       CONSTANT LEDGER-ENTRY-SZ
4096     CONSTANT LEDGER-BUF-SZ  \ LEDGER-ENTRIES × LEDGER-ENTRY-SZ

\ Budget defaults
65536    CONSTANT RECIPE-BUDGET  \ micro-core cycles for recipe
131072   CONSTANT VALID-BUDGET   \ cycles for full validation
256      CONSTANT CKPT-INTERVAL  \ checkpoint every N world-ticks
100      CONSTANT INITIAL-HEALTH
100      CONSTANT INITIAL-ENERGY
500      CONSTANT INITIAL-BUILD-E \ starting build energy

\ Materials
0        CONSTANT MAT-VOID
1        CONSTANT MAT-SOLID
2        CONSTANT MAT-FLUID
3        CONSTANT MAT-GAS
63       CONSTANT MAT-MAX

\ Cell flag bits
1        CONSTANT CF-WALKABLE
2        CONSTANT CF-CLIMBABLE
4        CONSTANT CF-DESTRUCTIBLE
8        CONSTANT CF-EMISSIVE

\ Chunk flags (in header)
1        CONSTANT CHF-PUBLISHED
2        CONSTANT CHF-VERIFIED
4        CONSTANT CHF-LOCKED

\ Map slot flags
1        CONSTANT MSF-OCCUPIED
2        CONSTANT MSF-LOADED
4        CONSTANT MSF-DIRTY

\ Player status
0        CONSTANT PST-ACTIVE
1        CONSTANT PST-BUILDING
2        CONSTANT PST-VALIDATING
3        CONSTANT PST-EXPLORING

\ Player action codes
0x01     CONSTANT PA-MOVE
0x02     CONSTANT PA-TURN
0x03     CONSTANT PA-INTERACT
0x04     CONSTANT PA-BUILD
0x05     CONSTANT PA-VALIDATE
0x06     CONSTANT PA-PUBLISH
0x07     CONSTANT PA-TRANSFER
0x08     CONSTANT PA-SCAN
0x09     CONSTANT PA-COMBAT

\ Ledger entry types
0        CONSTANT LET-PUBLISH
1        CONSTANT LET-TRANSFER
2        CONSTANT LET-REVOKE
3        CONSTANT LET-CHECKPOINT

\ Spinlock assignments (4–6 are GCW; 0–3 + 7 reserved by KDOS)
4        CONSTANT MAP-LOCK      \ world map index
5        CONSTANT LEDGER-LOCK   \ provenance chain
6        CONSTANT CACHE-LOCK    \ chunk cache

\ Direction table: dx dy for heading 0–7 (N NE E SE S SW W NW)
CREATE DIR-DX  0 C, 1 C, 1 C, 1 C, 0 C, -1 C, -1 C, -1 C,
CREATE DIR-DY  -1 C, -1 C, 0 C, 1 C, 1 C, 1 C, 0 C, -1 C,

\ Recipe class IDs
0x01     CONSTANT RC-TILE-GRID
0x02     CONSTANT RC-PERLIN
0x03     CONSTANT RC-LSYSTEM
0x04     CONSTANT RC-VORONOI
0x05     CONSTANT RC-WFC
0x06     CONSTANT RC-CSG
0x07     CONSTANT RC-FLOW
0x08     CONSTANT RC-CAVE
0x09     CONSTANT RC-DUNGEON
0x0A     CONSTANT RC-CUSTOM

\ Capability types
0        CONSTANT CAP-OWN
1        CONSTANT CAP-BUILD
2        CONSTANT CAP-EDIT
3        CONSTANT CAP-DELEGATE
4        CONSTANT CAP-ADMIN

\ Event types
0        CONSTANT EVT-PUBLISH
1        CONSTANT EVT-REVOKE
2        CONSTANT EVT-TRANSFER
3        CONSTANT EVT-CHALLENGE
4        CONSTANT EVT-PLAYER-JOIN
5        CONSTANT EVT-PLAYER-LEAVE
6        CONSTANT EVT-COMBAT
7        CONSTANT EVT-WORLD-EVENT

\ ------------------------------------------------------------
\ §2  Buffers & Memory
\ ------------------------------------------------------------
\ Tile-accelerated data in HBW (Banks 1–3).
\ Operational data in regular BUFFER (Bank 0).

\ --- HBW-backed allocations ---
VARIABLE hbw-chunks       \ → MAX-LOADED × CHUNK-TOTAL bytes (Bank 1)
VARIABLE hbw-compile-ws   \ → compile workspace in Bank 2
VARIABLE hbw-map          \ → MAP-TABLE-SZ bytes (Bank 3)
VARIABLE hbw-render       \ → render buffer in Bank 3

\ Fallback allocations for emulator / non-HBW environments
CREATE chunks-fb    MAX-LOADED CHUNK-TOTAL * ALLOT
CREATE compile-fb   CHUNK-TOTAL ALLOT
CREATE map-fb       MAP-TABLE-SZ ALLOT
CREATE render-fb    4096 ALLOT

VARIABLE hbw-ok  0 hbw-ok !

: HBW-INIT  ( -- )
  \ Try HBW allocation; fall back to regular RAM
  MAX-LOADED CHUNK-TOTAL *  CHUNK-TOTAL +  MAP-TABLE-SZ +  4096 +
  HBW-FREE-BYTES OVER >= IF
    DROP
    MAX-LOADED CHUNK-TOTAL * HBW-ALLOC DUP 0= IF DROP chunks-fb  ELSE NIP THEN hbw-chunks !
    CHUNK-TOTAL              HBW-ALLOC DUP 0= IF DROP compile-fb ELSE NIP THEN hbw-compile-ws !
    MAP-TABLE-SZ             HBW-ALLOC DUP 0= IF DROP map-fb     ELSE NIP THEN hbw-map !
    4096                     HBW-ALLOC DUP 0= IF DROP render-fb   ELSE NIP THEN hbw-render !
    1 hbw-ok !
  ELSE
    DROP
    chunks-fb    hbw-chunks !
    compile-fb   hbw-compile-ws !
    map-fb       hbw-map !
    render-fb    hbw-render !
  THEN ;

: CHUNKS-BASE  ( -- addr )  hbw-chunks @ ;
: COMPILE-WS   ( -- addr )  hbw-compile-ws @ ;
: MAP-BASE     ( -- addr )  hbw-map @ ;
: RENDER-BUF   ( -- addr )  hbw-render @ ;

\ --- Regular buffers (Bank 0) ---
0 1 LEDGER-BUF-SZ BUFFER world-ledger     \ provenance chain
0 1 256            BUFFER ckpt-buf         \ checkpoint scratch
0 1 32             BUFFER world-seed       \ world identity seed
0 1 32             BUFFER world-hash       \ running world hash

\ Player state array
CREATE player-table  MAX-PLAYERS PLAYER-REC * ALLOT

\ Recipe parameter staging buffer
0 1 64 BUFFER recipe-params    \ recipe param block

\ Validation result buffer
CREATE valid-result  16 ALLOT

\ Staging chunk (where new chunk is built before publication)
CREATE staging-chunk  CHUNK-TOTAL ALLOT

\ World tick counter
VARIABLE world-tick    0 world-tick !

\ Initialize fallback pointers
chunks-fb    hbw-chunks !
compile-fb   hbw-compile-ws !
map-fb       hbw-map !
render-fb    hbw-render !

\ ------------------------------------------------------------
\ §3  Chunk Cache Management
\ ------------------------------------------------------------
\ 4 cache slots in HBW Bank 1.  Each slot holds a full chunk.
\ Slot metadata tracks which region is loaded and LRU order.

CREATE cache-meta  MAX-LOADED 8 * ALLOT
\ Per-slot (8 bytes):
\   +0 region_x (i16)
\   +2 region_y (i16)
\   +4 flags    (u8)  — MSF-OCCUPIED | MSF-LOADED | MSF-DIRTY
\   +5 lru      (u8)  — LRU counter (higher = more recently used)
\   +6 reserved (2 B)

VARIABLE cache-lru-counter  0 cache-lru-counter !

: CACHE-SLOT-META  ( slot# -- addr )  8 * cache-meta + ;
: CACHE-SLOT-DATA  ( slot# -- addr )  CHUNK-TOTAL * CHUNKS-BASE + ;

: CACHE-SLOT-RX@   ( slot# -- rx )    CACHE-SLOT-META W@ ;
: CACHE-SLOT-RY@   ( slot# -- ry )    CACHE-SLOT-META 2 + W@ ;
: CACHE-SLOT-FLAGS@ ( slot# -- f )    CACHE-SLOT-META 4 + C@ ;
: CACHE-SLOT-LRU@  ( slot# -- lru )   CACHE-SLOT-META 5 + C@ ;

: CACHE-SLOT-RX!   ( rx slot# -- )    CACHE-SLOT-META W! ;
: CACHE-SLOT-RY!   ( ry slot# -- )    CACHE-SLOT-META 2 + W! ;
: CACHE-SLOT-FLAGS! ( f slot# -- )    CACHE-SLOT-META 4 + C! ;
: CACHE-SLOT-LRU!  ( lru slot# -- )   CACHE-SLOT-META 5 + C! ;

: CACHE-TOUCH  ( slot# -- )
  1 cache-lru-counter +!
  cache-lru-counter @ SWAP CACHE-SLOT-LRU! ;

: CACHE-INIT  ( -- )
  cache-meta MAX-LOADED 8 * ERASE
  0 cache-lru-counter ! ;

\ Find cache slot for region, or -1
: CACHE-FIND  ( rx ry -- slot# | -1 )
  MAX-LOADED 0 DO
    I CACHE-SLOT-FLAGS@ MSF-OCCUPIED AND IF
      OVER I CACHE-SLOT-RX@ = IF
        DUP I CACHE-SLOT-RY@ = IF
          2DROP I UNLOOP EXIT
        THEN
      THEN
    THEN
  LOOP
  2DROP -1 ;

\ Find LRU slot to evict
: CACHE-LRU-SLOT  ( -- slot# )
  0                          \ best-slot
  255                        \ best-lru (start high)
  MAX-LOADED 0 DO
    I CACHE-SLOT-LRU@ OVER < IF
      NIP NIP I SWAP I CACHE-SLOT-LRU@
    THEN
  LOOP
  DROP ;

\ Evict a cache slot (flush if dirty)
: CACHE-EVICT  ( slot# -- )
  DUP CACHE-SLOT-FLAGS@ MSF-DIRTY AND IF
    \ TODO: write chunk back to MP64FS
    DUP CACHE-SLOT-DATA CHUNK-TOTAL
    \ SAVE-BUFFER would go here
    DROP DROP
  THEN
  0 SWAP CACHE-SLOT-FLAGS! ;

\ Load chunk from MP64FS into cache slot
: CACHE-LOAD  ( rx ry slot# -- )
  >R
  R@ CACHE-EVICT
  R@ CACHE-SLOT-RX!
  OVER R@ CACHE-SLOT-RY!
  DROP
  MSF-OCCUPIED MSF-LOADED OR  R@ CACHE-SLOT-FLAGS!
  R@ CACHE-TOUCH
  \ TODO: load geometry from MP64FS into CACHE-SLOT-DATA
  R@ CACHE-SLOT-DATA CHUNK-TOTAL ERASE
  R> DROP ;

\ Get or load chunk into cache, return slot#
: CACHE-GET  ( rx ry -- slot# )
  2DUP CACHE-FIND DUP -1 <> IF
    NIP NIP DUP CACHE-TOUCH EXIT
  THEN
  DROP
  CACHE-LRU-SLOT >R
  2DUP R@ CACHE-LOAD
  2DROP R> ;

\ ------------------------------------------------------------
\ §4  World Map (Sparse Hash Table)
\ ------------------------------------------------------------
\ Open-addressing hash table in HBW Bank 3.
\ Maps (region_x, region_y) → chunk metadata.

\ Hash function for region coords
: MAP-HASH  ( rx ry -- idx )
  SWAP 7 LSHIFT XOR
  MAP-SLOTS 1- AND ;

: MAP-SLOT-ADDR  ( idx -- addr )
  MAP-SLOT-SZ * MAP-BASE + ;

\ Map slot fields
: MAP-RX@    ( idx -- rx )     MAP-SLOT-ADDR W@ ;
: MAP-RY@    ( idx -- ry )     MAP-SLOT-ADDR 2 + W@ ;
: MAP-CHID@  ( idx -- addr )   MAP-SLOT-ADDR 4 + ;   \ 8-byte chunk ID
: MAP-FLAGS@ ( idx -- flags )  MAP-SLOT-ADDR 12 + C@ ;
: MAP-LRU@   ( idx -- lru )   MAP-SLOT-ADDR 13 + C@ ;

: MAP-RX!    ( rx idx -- )     MAP-SLOT-ADDR W! ;
: MAP-RY!    ( ry idx -- )     MAP-SLOT-ADDR 2 + W! ;
: MAP-FLAGS! ( f idx -- )      MAP-SLOT-ADDR 12 + C! ;
: MAP-LRU!   ( lru idx -- )   MAP-SLOT-ADDR 13 + C! ;

: MAP-INIT  ( -- )  MAP-BASE MAP-TABLE-SZ ERASE ;

\ Lookup region in map.  Returns slot index or -1 if not found.
\ Uses linear probing.
: MAP-LOOKUP  ( rx ry -- idx | -1 )
  2DUP MAP-HASH                    \ start index
  MAP-SLOTS 0 DO
    DUP MAP-FLAGS@ MSF-OCCUPIED AND IF
      DUP MAP-RX@ 3 PICK = IF
        DUP MAP-RY@ 3 PICK = IF
          NIP NIP UNLOOP EXIT      \ found
        THEN
      THEN
    ELSE
      DROP 2DROP -1 UNLOOP EXIT    \ empty slot = not found
    THEN
    1+ MAP-SLOTS MOD               \ probe next
  LOOP
  DROP 2DROP -1 ;                  \ table full, not found

\ Insert region into map.  Returns slot index or -1 if full.
: MAP-INSERT  ( rx ry -- idx | -1 )
  2DUP MAP-LOOKUP DUP -1 <> IF
    NIP NIP EXIT                   \ already exists
  THEN
  DROP
  2DUP MAP-HASH
  MAP-SLOTS 0 DO
    DUP MAP-FLAGS@ MSF-OCCUPIED AND 0= IF
      \ Found empty slot
      DUP >R
      3 PICK R@ MAP-RX!
      2 PICK R@ MAP-RY!
      MSF-OCCUPIED R@ MAP-FLAGS!
      2DROP R> UNLOOP EXIT
    THEN
    1+ MAP-SLOTS MOD
  LOOP
  DROP 2DROP -1 ;                  \ table full

\ Remove region from map
: MAP-REMOVE  ( rx ry -- flag )
  MAP-LOOKUP DUP -1 = IF
    DROP 0 EXIT
  THEN
  0 SWAP MAP-FLAGS!
  -1 ;

\ Count occupied slots
: MAP-COUNT  ( -- n )
  0
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF 1+ THEN
  LOOP ;

\ ------------------------------------------------------------
\ §5  Chunk Accessors
\ ------------------------------------------------------------
\ Access geometry cells within a loaded chunk.

: CHUNK-HDR     ( slot# -- addr )  CACHE-SLOT-DATA ;
: CHUNK-GEO     ( slot# -- addr )  CACHE-SLOT-DATA CHUNK-HDR-SZ + ;
: CHUNK-BND     ( slot# -- addr )  CACHE-SLOT-DATA CHUNK-HDR-SZ + CHUNK-GEO-SZ + ;
: CHUNK-NAV     ( slot# -- addr )  CHUNK-BND CHUNK-BND-SZ + ;
: CHUNK-CERT    ( slot# -- addr )  CHUNK-NAV CHUNK-NAV-SZ + ;

\ Cell address within chunk geometry
: CELL-ADDR  ( x y layer slot# -- addr )
  CHUNK-GEO >R
  CHUNK-W CHUNK-H * * +         \ layer offset: layer × 256
  SWAP CHUNK-W * + CELL-SIZE *  \ (y × 16 + x) × 4
  R> + ;

\ Cell field accessors
: CELL-MAT@    ( x y l slot# -- mat )    CELL-ADDR C@ ;
: CELL-HGT@    ( x y l slot# -- hgt )    CELL-ADDR 1+ C@ ;
: CELL-FLAGS@  ( x y l slot# -- flags )  CELL-ADDR 2 + C@ ;
: CELL-META@   ( x y l slot# -- meta )   CELL-ADDR 3 + C@ ;

: CELL-MAT!    ( mat x y l slot# -- )    CELL-ADDR C! ;
: CELL-HGT!    ( hgt x y l slot# -- )    CELL-ADDR 1+ C! ;
: CELL-FLAGS!  ( flags x y l slot# -- )  CELL-ADDR 2 + C! ;
: CELL-META!   ( meta x y l slot# -- )   CELL-ADDR 3 + C! ;

\ Clear chunk geometry to void
: CHUNK-CLEAR  ( slot# -- )
  CHUNK-GEO CHUNK-GEO-SZ ERASE ;

\ ------------------------------------------------------------
\ §6  Chunk Header Management
\ ------------------------------------------------------------

\ Header field offsets
0  CONSTANT CHD.MAGIC
4  CONSTANT CHD.VERSION
6  CONSTANT CHD.CHUNKID     \ 32 bytes
38 CONSTANT CHD.RECIPEID    \ 8 bytes
46 CONSTANT CHD.REGIONX     \ u16
48 CONSTANT CHD.REGIONY     \ u16
50 CONSTANT CHD.LAYERMASK
51 CONSTANT CHD.FLAGS
52 CONSTANT CHD.OWNER       \ 8 bytes

: HDR-MAGIC!     ( slot# -- )
  CHUNK-HDR
  [CHAR] G OVER C!  1+
  [CHAR] C OVER C!  1+
  [CHAR] K OVER C!  1+
  0        SWAP C! ;

: HDR-VERSION!   ( ver slot# -- )
  CHUNK-HDR CHD.VERSION + W! ;

: HDR-REGIONX!   ( rx slot# -- )
  CHUNK-HDR CHD.REGIONX + W! ;

: HDR-REGIONY!   ( ry slot# -- )
  CHUNK-HDR CHD.REGIONY + W! ;

: HDR-FLAGS@     ( slot# -- flags )
  CHUNK-HDR CHD.FLAGS + C@ ;

: HDR-FLAGS!     ( flags slot# -- )
  CHUNK-HDR CHD.FLAGS + C! ;

: HDR-OWNER@     ( slot# -- addr )
  CHUNK-HDR CHD.OWNER + ;

: HDR-CHUNKID@   ( slot# -- addr )
  CHUNK-HDR CHD.CHUNKID + ;

: HDR-RECIPEID@  ( slot# -- addr )
  CHUNK-HDR CHD.RECIPEID + ;

\ Initialize a new chunk header
: HDR-INIT  ( rx ry slot# -- )
  >R
  R@ HDR-MAGIC!
  1 R@ HDR-VERSION!
  R@ HDR-REGIONY!
  R@ HDR-REGIONX!
  0x0F R@ CHUNK-HDR CHD.LAYERMASK + C!   \ all 4 layers active
  0    R@ HDR-FLAGS!
  R@ HDR-CHUNKID@ 32 ERASE
  R@ HDR-RECIPEID@ 8 ERASE
  R@ HDR-OWNER@ 8 ERASE
  R> DROP ;

\ ------------------------------------------------------------
\ §7  Boundary Contract
\ ------------------------------------------------------------
\ 64 bytes: 4 edges × 16 interface materials.
\ Edge order: N(0), E(16), S(32), W(48).

: BND-EDGE-ADDR  ( edge slot# -- addr )
  CHUNK-BND SWAP 16 * + ;

\ Extract boundary from geometry
: BND-EXTRACT  ( slot# -- )
  DUP >R
  \ North edge: y=0, layer 0, x=0..15
  16 0 DO
    I 0 0 R@ CELL-MAT@
    0 R@ BND-EDGE-ADDR I + C!
  LOOP
  \ East edge: x=15, layer 0, y=0..15
  16 0 DO
    15 I 0 R@ CELL-MAT@
    1 R@ BND-EDGE-ADDR I + C!
  LOOP
  \ South edge: y=15, layer 0, x=0..15
  16 0 DO
    I 15 0 R@ CELL-MAT@
    2 R@ BND-EDGE-ADDR I + C!
  LOOP
  \ West edge: x=0, layer 0, y=0..15
  16 0 DO
    0 I 0 R@ CELL-MAT@
    3 R@ BND-EDGE-ADDR I + C!
  LOOP
  R> DROP ;

\ Check boundary compatibility between two chunks
\ Returns 1 if compatible, 0 if not.
\ edge-a and edge-b are opposing edges (N↔S, E↔W).
: BND-COMPATIBLE?  ( slot-a edge-a slot-b edge-b -- flag )
  >R >R >R
  R@ BND-EDGE-ADDR   \ addr-a
  R> DROP
  R> R> BND-EDGE-ADDR \ addr-b
  16 0 DO
    OVER I + C@  OVER I + C@  <> IF
      2DROP 0 UNLOOP EXIT
    THEN
  LOOP
  2DROP -1 ;

\ ------------------------------------------------------------
\ §8  Player State
\ ------------------------------------------------------------

\ Player record field offsets (32 bytes)
0  CONSTANT PL.ID           \ 8 bytes — identity hash
8  CONSTANT PL.RX           \ i16 — current chunk region x
10 CONSTANT PL.RY           \ i16 — current chunk region y
12 CONSTANT PL.LX           \ u8  — local x within chunk
13 CONSTANT PL.LY           \ u8  — local y within chunk
14 CONSTANT PL.LZ           \ u8  — layer
15 CONSTANT PL.HEADING      \ u8  — 0–7
16 CONSTANT PL.HEALTH       \ u8
17 CONSTANT PL.ENERGY       \ u8
18 CONSTANT PL.INVENTORY    \ 4 bytes bitfield
22 CONSTANT PL.RECIPES      \ u16 bitfield
24 CONSTANT PL.BUILD-E      \ u16 build energy
26 CONSTANT PL.SCORE        \ u16 accumulated value (max 65535)
28 CONSTANT PL.STATUS       \ u8
29 CONSTANT PL.RESERVED     \ 3 bytes pad

: PLAYER-ADDR  ( p# -- addr )  PLAYER-REC * player-table + ;

: PL-ID@       ( p# -- addr )    PLAYER-ADDR PL.ID + ;
: PL-RX@       ( p# -- rx )      PLAYER-ADDR PL.RX + W@ ;
: PL-RY@       ( p# -- ry )      PLAYER-ADDR PL.RY + W@ ;
: PL-LX@       ( p# -- lx )      PLAYER-ADDR PL.LX + C@ ;
: PL-LY@       ( p# -- ly )      PLAYER-ADDR PL.LY + C@ ;
: PL-LZ@       ( p# -- lz )      PLAYER-ADDR PL.LZ + C@ ;
: PL-HEADING@  ( p# -- h )       PLAYER-ADDR PL.HEADING + C@ ;
: PL-HEALTH@   ( p# -- hp )      PLAYER-ADDR PL.HEALTH + C@ ;
: PL-ENERGY@   ( p# -- e )       PLAYER-ADDR PL.ENERGY + C@ ;
: PL-SCORE@    ( p# -- sc )      PLAYER-ADDR PL.SCORE + W@ ;
: PL-STATUS@   ( p# -- st )      PLAYER-ADDR PL.STATUS + C@ ;
: PL-BUILD-E@  ( p# -- e )       PLAYER-ADDR PL.BUILD-E + W@ ;
: PL-RECIPES@  ( p# -- bits )    PLAYER-ADDR PL.RECIPES + W@ ;

: PL-RX!       ( rx p# -- )      PLAYER-ADDR PL.RX + W! ;
: PL-RY!       ( ry p# -- )      PLAYER-ADDR PL.RY + W! ;
: PL-LX!       ( lx p# -- )      PLAYER-ADDR PL.LX + C! ;
: PL-LY!       ( ly p# -- )      PLAYER-ADDR PL.LY + C! ;
: PL-LZ!       ( lz p# -- )      PLAYER-ADDR PL.LZ + C! ;
: PL-HEADING!  ( h p# -- )       PLAYER-ADDR PL.HEADING + C! ;
: PL-HEALTH!   ( hp p# -- )      PLAYER-ADDR PL.HEALTH + C! ;
: PL-ENERGY!   ( e p# -- )       PLAYER-ADDR PL.ENERGY + C! ;
: PL-STATUS!   ( st p# -- )      PLAYER-ADDR PL.STATUS + C! ;
: PL-BUILD-E!  ( e p# -- )       PLAYER-ADDR PL.BUILD-E + W! ;
: PL-SCORE!    ( sc p# -- )      PLAYER-ADDR PL.SCORE + W! ;

: PLAYER-INIT  ( p# -- )
  DUP PLAYER-ADDR PLAYER-REC ERASE
  DUP 0 SWAP PL-RX!
  DUP 0 SWAP PL-RY!
  DUP 8 SWAP PL-LX!     \ start at center of chunk
  DUP 8 SWAP PL-LY!
  DUP 0 SWAP PL-LZ!
  DUP 0 SWAP PL-HEADING!
  DUP INITIAL-HEALTH SWAP PL-HEALTH!
  DUP INITIAL-ENERGY SWAP PL-ENERGY!
  DUP INITIAL-BUILD-E SWAP PL-BUILD-E!
  DUP PST-ACTIVE SWAP PL-STATUS!
  DROP ;

VARIABLE active-players  0 active-players !

\ Spawn player — find a free slot
: PLAYER-SPAWN  ( -- p# | -1 )
  MAX-PLAYERS 0 DO
    I PL-HEALTH@ 0= IF     \ unused slot has health=0
      I PLAYER-INIT
      1 active-players +!
      I UNLOOP EXIT
    THEN
  LOOP
  -1 ;

\ Remove player
: PLAYER-REMOVE  ( p# -- )
  PLAYER-ADDR PLAYER-REC ERASE
  -1 active-players +! ;

\ ------------------------------------------------------------
\ §9  Player Movement
\ ------------------------------------------------------------

: PLAYER-DX  ( p# -- dx )  PL-HEADING@  DIR-DX + C@ ;
: PLAYER-DY  ( p# -- dy )  PL-HEADING@  DIR-DY + C@ ;

\ Move player within chunk.  If crossing boundary, update region.
: PLAYER-MOVE  ( p# -- )
  DUP PL-ENERGY@ 1 < IF DROP EXIT THEN  \ no energy
  DUP >R
  R@ PL-LX@  R@ PLAYER-DX +
  R@ PL-LY@  R@ PLAYER-DY +
  \ Check chunk boundary crossing
  OVER 0< IF
    \ Cross west boundary
    R@ PL-RX@ 1-  R@ PL-RX!
    DROP CHUNK-W 1- SWAP
  THEN
  OVER CHUNK-W >= IF
    R@ PL-RX@ 1+  R@ PL-RX!
    DROP 0 SWAP
  THEN
  DUP 0< IF
    R@ PL-RY@ 1-  R@ PL-RY!
    DROP CHUNK-H 1-
  THEN
  DUP CHUNK-H >= IF
    R@ PL-RY@ 1+  R@ PL-RY!
    DROP 0
  THEN
  \ TODO: check walkability at destination cell
  R@ PL-LY!
  R@ PL-LX!
  R@ PL-ENERGY@ 1- R@ PL-ENERGY!
  R> DROP ;

: PLAYER-TURN  ( dir p# -- )
  PLAYER-ADDR PL.HEADING +
  DUP C@ ROT + 7 AND SWAP C! ;

\ ------------------------------------------------------------
\ §10  World Initialization
\ ------------------------------------------------------------

: WORLD-INIT  ( -- )
  HBW-INIT
  MAP-INIT
  CACHE-INIT
  0 world-tick !
  world-ledger B.ZERO
  world-hash B.DATA 32 ERASE
  player-table MAX-PLAYERS PLAYER-REC * ERASE
  0 active-players !
  staging-chunk CHUNK-TOTAL ERASE
  valid-result 16 ERASE
  CR ." Geochunk Worlds: world initialized." CR
  ." HBW: " hbw-ok @ IF ." allocated" ELSE ." fallback (Bank 0)" THEN CR
  ." Map slots: " MAP-SLOTS . CR
  ." Cache slots: " MAX-LOADED . CR ;

\ Seed the world with a starting chunk at (0,0)
: WORLD-SEED  ( -- )
  0 0 MAP-INSERT DROP        \ register origin in map
  0 0 CACHE-GET >R           \ load origin into cache
  0 0 R@ HDR-INIT            \ set up header
  R@ CHUNK-CLEAR             \ clear geometry
  \ Place some default terrain: solid floor at layer 0
  CHUNK-W 0 DO
    CHUNK-H 0 DO
      MAT-SOLID I J 0 R@ CELL-MAT!
      0          I J 0 R@ CELL-HGT!
      CF-WALKABLE I J 0 R@ CELL-FLAGS!
    LOOP
  LOOP
  \ Extract boundary
  R@ BND-EXTRACT
  R> DROP
  CR ." Origin chunk seeded at (0,0)." CR ;

\ ============================================================
\ §11  World Tick (Stub — expanded via pipeline in main.f)
\ ============================================================

: WORLD-TICK  ( -- )
  1 world-tick +!
  \ Energy regeneration: +1 every 16 ticks
  world-tick @ 0x0F AND 0= IF
    MAX-PLAYERS 0 DO
      I PL-HEALTH@ 0> IF    \ alive
        I PL-ENERGY@ 100 < IF
          I PL-ENERGY@ 1+ I PL-ENERGY!
        THEN
      THEN
    LOOP
  THEN ;

\ ============================================================
\ End of world.f
\ ============================================================
