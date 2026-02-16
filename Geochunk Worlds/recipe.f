\ ============================================================
\ Geochunk Worlds: Recipe System
\ ============================================================
\ Deterministic geometry generators for chunk authoring.
\ Recipes run on micro-cores (sandboxed, cycle-budgeted).
\
\ Requires world.f to be loaded first.
\ Load via:  S" recipe.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Recipe Parameter Block (64 bytes)
\ ------------------------------------------------------------
\ See ARCHITECTURE.md §4 for field layout.

0  CONSTANT RP.CLASS
1  CONSTANT RP.SEED       \ 4 bytes
5  CONSTANT RP.DENSITY
6  CONSTANT RP.ROUGH
7  CONSTANT RP.SYMMETRY
8  CONSTANT RP.MAT-A
9  CONSTANT RP.MAT-B
10 CONSTANT RP.MAT-C
11 CONSTANT RP.ITERS
12 CONSTANT RP.PARAMS     \ 52 bytes class-specific

: RCP-ADDR  ( -- addr )  recipe-params B.DATA ;

: RCP-CLASS@    ( -- id )   RCP-ADDR RP.CLASS + C@ ;
: RCP-SEED@     ( -- seed ) RCP-ADDR RP.SEED + @ ;
: RCP-DENSITY@  ( -- d )    RCP-ADDR RP.DENSITY + C@ ;
: RCP-ROUGH@    ( -- r )    RCP-ADDR RP.ROUGH + C@ ;
: RCP-SYMMETRY@ ( -- s )    RCP-ADDR RP.SYMMETRY + C@ ;
: RCP-MAT-A@    ( -- m )    RCP-ADDR RP.MAT-A + C@ ;
: RCP-MAT-B@    ( -- m )    RCP-ADDR RP.MAT-B + C@ ;
: RCP-MAT-C@    ( -- m )    RCP-ADDR RP.MAT-C + C@ ;
: RCP-ITERS@    ( -- n )    RCP-ADDR RP.ITERS + C@ ;

: RCP-CLASS!    ( id -- )   RCP-ADDR RP.CLASS + C! ;
: RCP-SEED!     ( seed -- ) RCP-ADDR RP.SEED + ! ;
: RCP-DENSITY!  ( d -- )    RCP-ADDR RP.DENSITY + C! ;
: RCP-ROUGH!    ( r -- )    RCP-ADDR RP.ROUGH + C! ;
: RCP-SYMMETRY! ( s -- )    RCP-ADDR RP.SYMMETRY + C! ;
: RCP-MAT-A!    ( m -- )    RCP-ADDR RP.MAT-A + C! ;
: RCP-MAT-B!    ( m -- )    RCP-ADDR RP.MAT-B + C! ;
: RCP-MAT-C!    ( m -- )    RCP-ADDR RP.MAT-C + C! ;
: RCP-ITERS!    ( n -- )    RCP-ADDR RP.ITERS + C! ;

\ Clear recipe params
: RCP-CLEAR  ( -- )  RCP-ADDR 64 ERASE ;

\ ------------------------------------------------------------
\ §2  Recipe-Local PRNG
\ ------------------------------------------------------------
\ Simple LCG seeded from recipe seed.  Deterministic per-recipe.
\ State is kept on the stack or in scratchpad for micro-core use.

VARIABLE rcp-prng-state

: RCP-PRNG-SEED  ( seed -- )  rcp-prng-state ! ;

: RCP-PRNG  ( -- n )
  rcp-prng-state @
  6364136223846793005 *
  1442695040888963407 +
  DUP rcp-prng-state !
  32 RSHIFT ;           \ use upper 32 bits

: RCP-PRNG-RANGE  ( max -- n )
  RCP-PRNG SWAP MOD ABS ;

\ ------------------------------------------------------------
\ §3  Generator: TILE-GRID (0x01)
\ ------------------------------------------------------------
\ Regular tiling: fill with material-a, density-controlled.
\ Supports square and checkerboard patterns.

: GEN-TILE-GRID  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  CHUNK-LAYERS 0 DO             \ each layer
    CHUNK-H 0 DO                \ each row
      CHUNK-W 0 DO              \ each col
        \ Decide material based on pattern and density
        RCP-SYMMETRY@ CASE
          0 OF  \ uniform fill
            256 RCP-PRNG-RANGE RCP-DENSITY@ < IF
              RCP-MAT-A@
            ELSE
              MAT-VOID
            THEN
          ENDOF
          1 OF  \ checkerboard
            I J + 1 AND IF RCP-MAT-A@ ELSE RCP-MAT-B@ THEN
          ENDOF
          2 OF  \ horizontal stripes
            J 2 MOD IF RCP-MAT-A@ ELSE RCP-MAT-B@ THEN
          ENDOF
          3 OF  \ 4-fold symmetric (mirror x and y)
            I 8 < J 8 < XOR IF RCP-MAT-A@ ELSE RCP-MAT-B@ THEN
          ENDOF
          \ default: uniform mat-a
          DROP RCP-MAT-A@
        ENDCASE
        DUP MAT-VOID <> IF
          I J K R@ CELL-MAT!
          RCP-ROUGH@ I J K R@ CELL-HGT!
          CF-WALKABLE I J K R@ CELL-FLAGS!
        ELSE
          DROP
          MAT-VOID I J K R@ CELL-MAT!
          0        I J K R@ CELL-HGT!
          0        I J K R@ CELL-FLAGS!
        THEN
      LOOP
    LOOP
  LOOP
  R> DROP ;

\ ------------------------------------------------------------
\ §4  Generator: PERLIN-TERRAIN (0x02)
\ ------------------------------------------------------------
\ Integer approximation of Perlin noise for height field.
\ Only fills layer 0 with terrain.

\ Simple integer noise hash
: NOISE-HASH  ( x y seed -- n )
  XOR SWAP 13 LSHIFT XOR
  DUP 5 RSHIFT XOR
  DUP 17 LSHIFT XOR
  0x7FFFFFFF AND ;

\ Interpolation weight (linear, 0–255)
: LERP8  ( a b t -- result )
  >R
  OVER - R> 255 */ + ;

\ Integer noise at grid points
: INOISE  ( x y -- n )
  RCP-SEED@ NOISE-HASH 255 AND ;

\ Smoothed noise (bilinear)
: SMOOTH-NOISE  ( x8 y8 -- height )
  \ x8, y8 are in 8.0 fixed point (multiply coords by scale)
  2DUP
  SWAP 8 RSHIFT SWAP 8 RSHIFT    \ integer part: ix iy
  2DUP INOISE >R                  \ n00
  2DUP 1+ INOISE >R               \ n01
  2DUP SWAP 1+ SWAP INOISE >R     \ n10
  SWAP 1+ SWAP 1+ INOISE          \ n11
  \ fractional parts for interpolation
  4 PICK 0xFF AND  \ fx
  3 PICK 0xFF AND  \ fy
  \ bilinear interp
  R> R> R>
  \ Stack: n11 fx fy n10 n01 n00
  \ Simplify: just use the integer noise values averaged
  + + + 4 /
  NIP NIP ;

: GEN-PERLIN  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  \ Only fill layer 0
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      \ Multi-octave integer noise
      I 4 * J 4 *  INOISE           \ octave 0 (coarse)
      I 8 * J 8 *  INOISE 2 / +     \ octave 1 (medium)
      I 16 * J 16 * INOISE 4 / +    \ octave 2 (fine)
      DUP RCP-DENSITY@ > IF
        \ Above threshold: solid terrain
        MAT-SOLID I J 0 R@ CELL-MAT!
        I J 0 R@ CELL-HGT!
        CF-WALKABLE I J 0 R@ CELL-FLAGS!
      ELSE
        \ Below threshold: void (air)
        DROP
        MAT-VOID I J 0 R@ CELL-MAT!
        0        I J 0 R@ CELL-HGT!
        0        I J 0 R@ CELL-FLAGS!
      THEN
    LOOP
  LOOP
  R> DROP ;

\ ------------------------------------------------------------
\ §5  Generator: CAVE-AUTOMATA (0x08)
\ ------------------------------------------------------------
\ Cellular automata cave generation on layer 0.
\ Rule: cell is solid if 5+ of its 8 neighbors are solid.
\ Initial state: random fill at recipe density.

\ Scratch buffer for automata steps (uses compile workspace)
: CA-SRC  ( -- addr )  COMPILE-WS ;
: CA-DST  ( -- addr )  COMPILE-WS CHUNK-W CHUNK-H * + ;

: CA-IDX  ( x y -- idx )  CHUNK-W * + ;

\ Count solid neighbors (wrapping)
: CA-NEIGHBORS  ( x y src -- count )
  >R
  0              \ accumulator
  3 -1 DO        \ dy = -1, 0, 1
    3 -1 DO      \ dx = -1, 0, 1
      I 0= J 0= AND IF  \ skip self
      ELSE
        3 PICK I +  CHUNK-W MOD  DUP 0< IF CHUNK-W + THEN
        3 PICK J +  CHUNK-H MOD  DUP 0< IF CHUNK-H + THEN
        CA-IDX R@ + C@  MAT-SOLID = IF 1+ THEN
      THEN
    LOOP
  LOOP
  R> DROP
  NIP NIP ;

\ One iteration of automata
: CA-STEP  ( src dst -- )
  >R >R
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J R@ CA-NEIGHBORS
      5 >= IF MAT-SOLID ELSE MAT-VOID THEN
      I J CA-IDX R> R> TUCK TUCK >R >R
      SWAP + C!
    LOOP
  LOOP
  R> R> 2DROP ;

: GEN-CAVE  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  \ Random initial fill into CA-SRC
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      256 RCP-PRNG-RANGE  RCP-DENSITY@ < IF
        MAT-SOLID
      ELSE
        MAT-VOID
      THEN
      I J CA-IDX CA-SRC + C!
    LOOP
  LOOP
  \ Run automata iterations
  RCP-ITERS@ 0 DO
    I 1 AND IF
      CA-DST CA-SRC CA-STEP
    ELSE
      CA-SRC CA-DST CA-STEP
    THEN
  LOOP
  \ Copy final state to chunk layer 0
  RCP-ITERS@ 1 AND IF CA-DST ELSE CA-SRC THEN
  >R
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J CA-IDX R@ + C@ DUP MAT-VOID <> IF
        I J 0 4 PICK CELL-MAT!
        128 I J 0 5 PICK CELL-HGT!
        CF-WALKABLE CF-DESTRUCTIBLE OR  I J 0 6 PICK CELL-FLAGS!
      ELSE
        DROP
        MAT-VOID I J 0 4 PICK CELL-MAT!
        0        I J 0 5 PICK CELL-HGT!
        CF-WALKABLE I J 0 6 PICK CELL-FLAGS!
      THEN
    LOOP
  LOOP
  R> DROP
  R> DROP ;

\ ------------------------------------------------------------
\ §6  Generator: DUNGEON-GRAPH (0x09)
\ ------------------------------------------------------------
\ Room-and-corridor generator.  Places rectangular rooms
\ connected by L-shaped corridors.

VARIABLE dg-room-count

\ Room descriptor: x, y, w, h (each 1 byte) = 4 bytes
\ Max 8 rooms stored in scratch
CREATE dg-rooms  32 ALLOT   \ 8 rooms × 4 bytes

: DG-ROOM@  ( idx -- x y w h )
  4 * dg-rooms +
  DUP C@  OVER 1+ C@  OVER 2 + C@  SWAP 3 + C@ ;

: DG-ROOM!  ( x y w h idx -- )
  4 * dg-rooms + >R
  R@ 3 + C!  R@ 2 + C!  R@ 1+ C!  R@ C!
  R> DROP ;

\ Fill a rectangle with material
: FILL-RECT  ( x y w h mat slot# -- )
  >R >R
  2 PICK 2 PICK + SWAP    \ y+h
  3 PICK 3 PICK + SWAP    \ x+w
  >R >R                   \ save limits
  \ y-loop from y to y+h-1
  R> R> SWAP
  DO                       \ y = I
    R> R>
    OVER OVER + SWAP       \ x .. x+w
    DO                     \ x = I
      R@ I J 0  5 PICK  CELL-MAT!
      CF-WALKABLE  I J 0  5 PICK  CELL-FLAGS!
    LOOP
    >R >R
  LOOP
  R> R> 2DROP
  R> DROP R> DROP ;

\ Place rooms
: DG-PLACE-ROOMS  ( slot# -- )
  >R
  RCP-ITERS@ 8 MIN DUP dg-room-count !
  0 DO
    \ Random room: x=1..11, y=1..11, w=3..6, h=3..6
    11 RCP-PRNG-RANGE 1+    \ x
    11 RCP-PRNG-RANGE 1+    \ y
    4 RCP-PRNG-RANGE 3 +    \ w
    4 RCP-PRNG-RANGE 3 +    \ h
    I DG-ROOM!
    I DG-ROOM@ DROP
    RCP-MAT-A@ R@
    FILL-RECT
  LOOP
  R> DROP ;

\ Connect rooms with corridors (simplified: horizontal then vertical)
: DG-CORRIDORS  ( slot# -- )
  >R
  dg-room-count @ 1- 0 DO
    I DG-ROOM@ 2DROP        \ x1 y1
    I 1+ DG-ROOM@ 2DROP     \ x2 y2
    \ Horizontal corridor from (x1,y1) to (x2,y1)
    OVER 3 PICK              \ x1 x2
    2DUP > IF SWAP THEN      \ ensure x-lo x-hi
    DO
      RCP-MAT-B@ I 3 PICK 0 R@ CELL-MAT!
      CF-WALKABLE  I 3 PICK 0 R@ CELL-FLAGS!
    LOOP
    \ Vertical corridor from (x2,y1) to (x2,y2)
    OVER 1 PICK               \ y1 y2
    2DUP > IF SWAP THEN
    DO
      RCP-MAT-B@ 1 PICK I 0 R@ CELL-MAT!
      CF-WALKABLE  1 PICK I 0 R@ CELL-FLAGS!
    LOOP
    2DROP 2DROP
  LOOP
  R> DROP ;

: GEN-DUNGEON  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  R@ CHUNK-CLEAR
  R@ DG-PLACE-ROOMS
  R@ DG-CORRIDORS
  R> DROP ;

\ ------------------------------------------------------------
\ §7  Generator: L-SYSTEM (0x03)
\ ------------------------------------------------------------
\ Growth rules producing branching corridor structures.
\ Simplified: turtle graphics with a small stack.

\ Turtle state
VARIABLE turtle-x
VARIABLE turtle-y
VARIABLE turtle-heading    \ 0=N 1=E 2=S 3=W (4 dirs only)

CREATE turtle-stack  64 ALLOT   \ 16 saved states × 4 bytes (x,y,h,pad)
VARIABLE turtle-sp

: TURTLE-INIT  ( -- )
  8 turtle-x !  8 turtle-y !  0 turtle-heading !
  0 turtle-sp ! ;

: TURTLE-PUSH  ( -- )
  turtle-sp @ 4 * turtle-stack + >R
  turtle-x @ R@ C!
  turtle-y @ R@ 1+ C!
  turtle-heading @ R@ 2 + C!
  R> DROP
  1 turtle-sp +! ;

: TURTLE-POP  ( -- )
  -1 turtle-sp +!
  turtle-sp @ 4 * turtle-stack + >R
  R@ C@ turtle-x !
  R@ 1+ C@ turtle-y !
  R@ 2 + C@ turtle-heading !
  R> DROP ;

\ Draw current position in chunk
: TURTLE-DRAW  ( mat slot# -- )
  >R
  turtle-x @ 0 MAX CHUNK-W 1- MIN
  turtle-y @ 0 MAX CHUNK-H 1- MIN
  0  R@ CELL-MAT!
  CF-WALKABLE turtle-x @ 0 MAX CHUNK-W 1- MIN
  turtle-y @ 0 MAX CHUNK-H 1- MIN
  0 R@ CELL-FLAGS!
  R> DROP ;

\ Step turtle forward
: TURTLE-FWD  ( -- )
  turtle-heading @ CASE
    0 OF  -1 turtle-y +!  ENDOF   \ N
    1 OF   1 turtle-x +!  ENDOF   \ E
    2 OF   1 turtle-y +!  ENDOF   \ S
    3 OF  -1 turtle-x +!  ENDOF   \ W
  ENDCASE ;

: TURTLE-LEFT   ( -- )  turtle-heading @ 1- 3 AND turtle-heading ! ;
: TURTLE-RIGHT  ( -- )  turtle-heading @ 1+ 3 AND turtle-heading ! ;

: GEN-LSYSTEM  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  R@ CHUNK-CLEAR
  TURTLE-INIT
  \ Run iterations: at each step, draw + move, with random branching
  RCP-ITERS@ 16 * 0 DO
    RCP-MAT-A@ R@ TURTLE-DRAW
    TURTLE-FWD
    \ Random branch
    4 RCP-PRNG-RANGE 0= IF
      TURTLE-PUSH
      TURTLE-LEFT
      8 0 DO
        RCP-MAT-B@ R@ TURTLE-DRAW
        TURTLE-FWD
      LOOP
      TURTLE-POP
    THEN
    \ Random turn
    3 RCP-PRNG-RANGE CASE
      0 OF ENDOF
      1 OF TURTLE-LEFT  ENDOF
      2 OF TURTLE-RIGHT ENDOF
    ENDCASE
  LOOP
  R> DROP ;

\ ------------------------------------------------------------
\ §8  Generator: FLOW-FIELD (0x07)
\ ------------------------------------------------------------
\ Places fluid sources and barriers.

: GEN-FLOW  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  R@ CHUNK-CLEAR
  \ Place solid barriers
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      10 RCP-PRNG-RANGE 0= IF
        MAT-SOLID I J 0 R@ CELL-MAT!
        128 I J 0 R@ CELL-HGT!
        CF-WALKABLE I J 0 R@ CELL-FLAGS!
      THEN
    LOOP
  LOOP
  \ Place fluid sources (density-controlled)
  RCP-DENSITY@ 16 / 1 MAX 0 DO
    CHUNK-W RCP-PRNG-RANGE
    CHUNK-H RCP-PRNG-RANGE
    2DUP 0 R@ CELL-MAT@ MAT-VOID = IF
      MAT-FLUID SWAP SWAP 0 R@ CELL-MAT!
      64 2 PICK 2 PICK 0 R@ CELL-HGT!
    ELSE
      2DROP
    THEN
  LOOP
  R> DROP ;

\ ------------------------------------------------------------
\ §9  Generator: PRIMITIVE-CSG (0x06)
\ ------------------------------------------------------------
\ Constructive solid geometry from box/sphere primitives.
\ params[0..3]: box center-x, center-y, half-w, half-h
\ params[4..7]: sphere center-x, center-y, radius, op (0=union, 1=subtract)

: CSG-BOX?  ( x y cx cy hw hh -- flag )
  >R >R
  SWAP ROT -  ABS R> <=     \ |y-cy| <= hh
  SWAP ROT -  ABS R> <=     \ |x-cx| <= hw
  AND ;

: CSG-SPHERE?  ( x y cx cy r -- flag )
  >R
  ROT SWAP - DUP *          \ (y-cy)^2
  SWAP ROT SWAP - DUP * +   \ + (x-cx)^2
  R> DUP * <= ;             \ <= r^2

: GEN-CSG  ( slot# -- )
  >R
  RCP-SEED@ RCP-PRNG-SEED
  R@ CHUNK-CLEAR
  \ Read box params from recipe
  RCP-ADDR RP.PARAMS + >R
  R@ C@ R@ 1+ C@ R@ 2 + C@ R@ 3 + C@   \ cx cy hw hh
  R> DROP
  \ Read sphere params
  RCP-ADDR RP.PARAMS + 4 + >R
  R@ C@ R@ 1+ C@ R@ 2 + C@  R@ 3 + C@  \ sx sy sr op
  R> DROP
  \ Fill layer 0
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J 8 PICK 8 PICK 8 PICK 8 PICK CSG-BOX?
      I J 5 PICK 5 PICK 5 PICK CSG-SPHERE?
      4 PICK 0= IF      \ op=union
        OR
      ELSE               \ op=subtract
        SWAP INVERT AND
      THEN
      IF
        RCP-MAT-A@ I J 0 R@ CELL-MAT!
        128        I J 0 R@ CELL-HGT!
        CF-WALKABLE I J 0 R@ CELL-FLAGS!
      THEN
    LOOP
  LOOP
  \ Clean up stack: drop box+sphere params (8 values)
  2DROP 2DROP 2DROP 2DROP
  R> DROP ;

\ ------------------------------------------------------------
\ §10  Recipe Dispatch
\ ------------------------------------------------------------
\ Dispatch to the correct generator by recipe class ID.

VARIABLE recipe-busy  0 recipe-busy !   \ 1 while generating

: RECIPE-RUN  ( slot# -- flag )
  recipe-busy @ IF DROP 0 EXIT THEN
  1 recipe-busy !
  RCP-CLASS@ CASE
    RC-TILE-GRID OF DUP GEN-TILE-GRID  ENDOF
    RC-PERLIN    OF DUP GEN-PERLIN     ENDOF
    RC-LSYSTEM   OF DUP GEN-LSYSTEM   ENDOF
    RC-CAVE      OF DUP GEN-CAVE      ENDOF
    RC-DUNGEON   OF DUP GEN-DUNGEON   ENDOF
    RC-CSG       OF DUP GEN-CSG       ENDOF
    RC-FLOW      OF DUP GEN-FLOW      ENDOF
    \ Unimplemented: VORONOI, WFC, CUSTOM
    DROP DUP CHUNK-CLEAR
  ENDCASE
  \ Extract boundary after generation
  DUP BND-EXTRACT
  DROP
  0 recipe-busy !
  -1 ;   \ success

\ Micro-core dispatch wrapper
\ On a full core this runs directly.  On micro-core, the XT is
\ dispatched via UCORE-RUN with cycle budget.
: RECIPE-DISPATCH  ( slot# -- flag )
  \ For prototype: run on full core directly.
  \ Production: UCORE-SANDBOX!, UCORE-BUDGET!, UCORE-RUN
  RECIPE-RUN ;

\ ============================================================
\ §11  Convenience: Quick Recipe Setup
\ ============================================================

\ Set up a basic tile-grid recipe
: QUICK-GRID  ( mat density -- )
  RCP-CLEAR
  RC-TILE-GRID RCP-CLASS!
  RCP-DENSITY!
  RCP-MAT-A!
  0 RCP-SYMMETRY!
  0 RCP-ROUGH!
  42 RCP-SEED! ;

\ Set up a cave recipe
: QUICK-CAVE  ( mat density iters -- )
  RCP-CLEAR
  RC-CAVE RCP-CLASS!
  RCP-ITERS!
  RCP-DENSITY!
  RCP-MAT-A!
  128 RCP-ROUGH!
  42 RCP-SEED! ;

\ Set up a dungeon recipe
: QUICK-DUNGEON  ( mat-room mat-hall rooms -- )
  RCP-CLEAR
  RC-DUNGEON RCP-CLASS!
  RCP-ITERS!
  RCP-MAT-B!
  RCP-MAT-A!
  192 RCP-DENSITY!
  42 RCP-SEED! ;

\ Set up a perlin terrain recipe
: QUICK-PERLIN  ( mat density -- )
  RCP-CLEAR
  RC-PERLIN RCP-CLASS!
  RCP-DENSITY!
  RCP-MAT-A!
  42 RCP-SEED! ;

\ ============================================================
\ End of recipe.f
\ ============================================================
