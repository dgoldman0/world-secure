\ ============================================================
\ Geochunk Worlds: TUI Screens
\ ============================================================
\ Terminal user interface for the worldcraft MMO.
\ Uses KDOS SCREENS framework + ANSI escape codes.
\
\ Requires world.f, recipe.f, validate.f, provenance.f, govern.f.
\ Load via:  S" tui.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Screen State
\ ------------------------------------------------------------

VARIABLE gcw-screen  0 gcw-screen !
\ Screen IDs:
\   0 = World Map (overview + player position)
\   1 = Chunk View (detailed geometry for current chunk)
\   2 = Build Mode (recipe editor + preview)
\   3 = Validation Report
\   4 = Economy / Leaderboard
\   5 = Ledger / Provenance
\   6 = System Status

VARIABLE inspect-slot    0 inspect-slot !   \ chunk slot to inspect
VARIABLE current-player  0 current-player ! \ which player POV

\ ANSI helpers
: CLS       PAGE ;
: BOX-H     ( width -- )  0 DO [CHAR] - EMIT LOOP ;
: HLINE     62 BOX-H ;
: INVERSE   27 EMIT [CHAR] [ EMIT [CHAR] 7 EMIT [CHAR] m EMIT ;
: NO-INV    27 EMIT [CHAR] [ EMIT [CHAR] 2 EMIT [CHAR] 7 EMIT [CHAR] m EMIT ;

\ Material display chars
: MAT-CHAR  ( material -- char )
  CASE
    MAT-VOID   OF [CHAR] .  ENDOF
    MAT-SOLID  OF [CHAR] #  ENDOF
    MAT-FLUID  OF [CHAR] ~  ENDOF
    MAT-GAS    OF [CHAR] *  ENDOF
    \ typed materials: use hex digit
    DUP 10 < IF [CHAR] 0 + ELSE 10 - [CHAR] A + THEN
  ENDCASE ;

\ Material color
: MAT-COLOR  ( material -- )
  CASE
    MAT-VOID  OF 7 FG DIM ENDOF
    MAT-SOLID OF 3 FG ENDOF
    MAT-FLUID OF 4 FG BOLD ENDOF
    MAT-GAS   OF 6 FG ENDOF
    2 FG
  ENDCASE ;

\ Player marker
: PLAYER-CHAR  ( p# -- char )
  [CHAR] @ SWAP + ;

\ ------------------------------------------------------------
\ §2  Screen 0: World Map
\ ------------------------------------------------------------
\ Shows a grid of published chunks around the player's position.
\ Each cell shows chunk status (published/empty/player).

: DRAW-MAP-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." Geochunk Worlds — Map View  Tick: " world-tick @ .
  ."   Players: " active-players @ .
  NO-INV ;

: DRAW-MAP  ( -- )
  current-player @ >R
  R@ PL-RX@  R@ PL-RY@    \ center on player's region
  \ Draw 11×11 region grid
  11 0 DO
    11 0 DO
      3 I 2 * +  3 J +  AT-XY
      I 5 -  3 PICK +    \ rx
      J 5 -  3 PICK +    \ ry
      2DUP MAP-LOOKUP -1 <> IF
        DROP
        \ Check if player is here
        2DUP R@ PL-RX@ = IF
          OVER R@ PL-RY@ = IF
            5 FG BOLD
            R@ PLAYER-CHAR EMIT
            RESET-COLOR
          ELSE
            2 FG [CHAR] O EMIT RESET-COLOR
          THEN
        ELSE
          2 FG [CHAR] O EMIT RESET-COLOR
        THEN
      ELSE
        7 FG DIM [CHAR] . EMIT RESET-COLOR
      THEN
      2DROP
    LOOP
  LOOP
  2DROP
  \ Legend
  28 3 AT-XY  ." Pos: (" R@ PL-RX@ . ." ," R@ PL-RY@ . ." )"
  28 4 AT-XY  ." Local: (" R@ PL-LX@ . ." ," R@ PL-LY@ . ." )"
  28 5 AT-XY  ." Health: " R@ PL-HEALTH@ 3 .R ." /100"
  28 6 AT-XY  ." Energy: " R@ PL-ENERGY@ 3 .R ." /100"
  28 7 AT-XY  ." Build E: " R@ PL-BUILD-E@ .
  28 8 AT-XY  ." Score: " R@ PL-SCORE@ .
  28 9 AT-XY  ." Status: "
  R@ PL-STATUS@ CASE
    PST-ACTIVE     OF 2 FG ." Active"     RESET-COLOR ENDOF
    PST-BUILDING   OF 3 FG ." Building"   RESET-COLOR ENDOF
    PST-VALIDATING OF 6 FG ." Validating" RESET-COLOR ENDOF
    PST-EXPLORING  OF 4 FG ." Exploring"  RESET-COLOR ENDOF
  ENDCASE
  28 11 AT-XY ." Chunks: " MAP-COUNT .
  28 12 AT-XY ." World Val: " WORLD-VALUE .
  R> DROP ;

: DRAW-MAP-FOOTER  ( -- )
  1 17 AT-XY  HLINE
  1 18 AT-XY  ." [WASD] Move  [B] Build  [V] Validate  [P] Publish"
  1 19 AT-XY  ." [Tab] Next screen  [Q] Quit" ;

\ ------------------------------------------------------------
\ §3  Screen 1: Chunk View
\ ------------------------------------------------------------
\ Detailed view of the current chunk's geometry (layer 0).

: DRAW-CHUNK-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." Chunk View — ("
  current-player @ PL-RX@ .
  ." ,"
  current-player @ PL-RY@ .
  ." ) Layer 0"
  NO-INV ;

: DRAW-CHUNK-GEO  ( slot# -- )
  >R
  \ Draw 16×16 grid of layer 0
  CHUNK-H 0 DO
    2 I 3 + AT-XY
    CHUNK-W 0 DO
      \ Check if player is at this cell
      current-player @ PL-LX@ I =
      current-player @ PL-LY@ J = AND IF
        5 FG BOLD [CHAR] @ EMIT RESET-COLOR
      ELSE
        I J 0 R@ CELL-MAT@ DUP MAT-COLOR MAT-CHAR EMIT RESET-COLOR
      THEN
    LOOP
  LOOP
  R> DROP ;

: DRAW-CHUNK-INFO  ( slot# -- )
  >R
  22 3 AT-XY  ." Flags: "
  R@ HDR-FLAGS@ DUP CHF-PUBLISHED AND IF 2 FG ." PUB " RESET-COLOR THEN
  DUP CHF-VERIFIED AND IF 6 FG ." VER " RESET-COLOR THEN
  CHF-LOCKED AND IF 1 FG ." LOCK " RESET-COLOR THEN
  22 4 AT-XY  ." ChunkID: "
  R@ HDR-CHUNKID@ 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL ." ..."
  22 5 AT-XY  ." RecipeID: "
  R@ HDR-RECIPEID@ 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL
  \ Count materials
  22 7 AT-XY  ." Materials (L0):"
  0 0 0 0  \ void solid fluid gas counts
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J 0 R@ CELL-MAT@ CASE
        MAT-VOID  OF ROT 1+ -ROT          ENDOF
        MAT-SOLID OF >R SWAP 1+ SWAP R>   ENDOF
        MAT-FLUID OF SWAP 1+ SWAP         ENDOF
        MAT-GAS   OF 1+                   ENDOF
      ENDCASE
    LOOP
  LOOP
  22 8 AT-XY   ." Void: "  . ."  Solid: " . ."  Fluid: " . ."  Gas: " .
  R> DROP ;

: DRAW-CHUNK-FOOTER  ( -- )
  1 21 AT-XY  HLINE
  1 22 AT-XY  ." [WASD] Move player  [L] Layer +/-  [Tab] Next screen" ;

\ ------------------------------------------------------------
\ §4  Screen 2: Build Mode
\ ------------------------------------------------------------
\ Recipe editor: select recipe class, set parameters, preview.

VARIABLE build-recipe-class  RC-TILE-GRID build-recipe-class !

: DRAW-BUILD-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." Build Mode — Recipe Editor"
  NO-INV ;

: DRAW-RECIPE-LIST  ( -- )
  3 3 AT-XY  ." Recipe Classes:"
  3 4 AT-XY  build-recipe-class @ RC-TILE-GRID = IF INVERSE THEN
  ." 1: Tile Grid" NO-INV
  3 5 AT-XY  build-recipe-class @ RC-PERLIN = IF INVERSE THEN
  ." 2: Perlin Terrain" NO-INV
  3 6 AT-XY  build-recipe-class @ RC-CAVE = IF INVERSE THEN
  ." 3: Cave Automata" NO-INV
  3 7 AT-XY  build-recipe-class @ RC-DUNGEON = IF INVERSE THEN
  ." 4: Dungeon Graph" NO-INV
  3 8 AT-XY  build-recipe-class @ RC-LSYSTEM = IF INVERSE THEN
  ." 5: L-System" NO-INV
  3 9 AT-XY  build-recipe-class @ RC-CSG = IF INVERSE THEN
  ." 6: CSG Primitives" NO-INV
  3 10 AT-XY  build-recipe-class @ RC-FLOW = IF INVERSE THEN
  ." 7: Flow Field" NO-INV ;

: DRAW-RECIPE-PARAMS  ( -- )
  35 3 AT-XY  ." Current Parameters:"
  35 4 AT-XY  ." Class:    " RCP-CLASS@ .
  35 5 AT-XY  ." Seed:     " RCP-SEED@ .
  35 6 AT-XY  ." Density:  " RCP-DENSITY@ .
  35 7 AT-XY  ." Rough:    " RCP-ROUGH@ .
  35 8 AT-XY  ." Symmetry: " RCP-SYMMETRY@ .
  35 9 AT-XY  ." Mat A:    " RCP-MAT-A@ .
  35 10 AT-XY ." Mat B:    " RCP-MAT-B@ .
  35 11 AT-XY ." Iters:    " RCP-ITERS@ .
  35 13 AT-XY ." Build Energy: "
  current-player @ PL-BUILD-E@ .
  ." / cost: "
  current-player @ PL-RX@ current-player @ PL-RY@ REGION-COST . ;

: DRAW-BUILD-FOOTER  ( -- )
  1 17 AT-XY  HLINE
  1 18 AT-XY  ." [1-7] Select recipe  [D/F] Density +/-  [R] Roughness +/-"
  1 19 AT-XY  ." [S] Seed random  [G] Generate preview  [Enter] Build"
  1 20 AT-XY  ." [Tab] Next screen" ;

\ ------------------------------------------------------------
\ §5  Screen 3: Validation Report
\ ------------------------------------------------------------

: DRAW-VALID-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." Validation Report"
  NO-INV ;

: DRAW-VALID-STAGES  ( -- )
  3 3 AT-XY   ." Stage 0 (Bounds):    "
  VR-PASSMASK@ 1 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 4 AT-XY   ." Stage 1 (Boundary):  "
  VR-PASSMASK@ 2 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 5 AT-XY   ." Stage 2 (Manifold):  "
  VR-PASSMASK@ 4 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 6 AT-XY   ." Stage 3 (Pathable):  "
  VR-PASSMASK@ 8 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 7 AT-XY   ." Stage 4 (Collision): "
  VR-PASSMASK@ 16 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 8 AT-XY   ." Stage 5 (Flow):      "
  VR-PASSMASK@ 32 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 9 AT-XY   ." Stage 6 (Budget):    "
  VR-PASSMASK@ 64 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 10 AT-XY  ." Stage 7 (Cert):      "
  VR-PASSMASK@ 128 AND IF 2 FG ." PASS" ELSE 1 FG ." ---" THEN RESET-COLOR
  3 12 AT-XY  ." Overall: "
  VR-PASSED? IF
    2 FG BOLD ." ALL PASSED" RESET-COLOR
  ELSE
    1 FG BOLD ." FAILED at stage "
    VR-ADDR VR.FAILSTAGE + C@ .
    ."  code=" VR-ADDR VR.FAILCODE + W@ HEX . DECIMAL
    RESET-COLOR
  THEN
  3 13 AT-XY ." Cycles: " VR-ADDR VR.CYCLES + @ . ;

: DRAW-VALID-FOOTER  ( -- )
  1 17 AT-XY  HLINE
  1 18 AT-XY  ." [V] Re-validate  [P] Publish (if passed)  [Tab] Next screen" ;

\ ------------------------------------------------------------
\ §6  Screen 4: Economy / Leaderboard
\ ------------------------------------------------------------

: DRAW-ECON-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." Economy & Leaderboard"
  NO-INV ;

: DRAW-ECON  ( -- )
  3 3 AT-XY  ." Total chunks: " MAP-COUNT .
  3 4 AT-XY  ." World value:  " WORLD-VALUE .
  3 6 AT-XY  ." Top Chunks by Value:"
  \ Show top 5
  3 7 AT-XY  ." Region       Conn  Trav  Eff  Adopt  Value"
  3 8 AT-XY  HLINE
  0 \ shown count
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF
      DUP 5 < IF
        3 DUP 9 + AT-XY
        ." (" I MAP-RX@ 4 .R ." ," I MAP-RY@ 4 .R ." )"
        I CM-CONN@ 6 .R
        I CM-TRAV@ 6 .R
        I CM-EFF@  5 .R
        I CM-ADOPT@ 7 .R
        I CM-VALUE@ 7 .R
        1+
      THEN
    THEN
  LOOP
  DROP
  3 16 AT-XY  ." Player Scores:"
  MAX-PLAYERS 0 DO
    I PL-HEALTH@ 0> IF
      3 17 I + AT-XY
      ."   Player " I . ." : " I PL-SCORE@ 8 .R
    THEN
  LOOP ;

: DRAW-ECON-FOOTER  ( -- )
  1 21 AT-XY  HLINE
  1 22 AT-XY  ." [U] Update economy  [Tab] Next screen" ;

\ ------------------------------------------------------------
\ §7  Screen 5: Ledger / Provenance
\ ------------------------------------------------------------

: DRAW-LEDGER-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." World Ledger — Provenance Chain"
  NO-INV ;

: DRAW-LEDGER  ( -- )
  3 3 AT-XY  ." Total entries: " ledger-count @ .
  3 4 AT-XY  ." Chain hash: "
  ledger-hash 8 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL ." ..."
  3 6 AT-XY  ." Last entries:"
  3 7 AT-XY  ." Tick   Type  ChunkID     Actor"
  3 8 AT-XY  HLINE
  ledger-count @ 10 MIN 0 DO
    ledger-head @ I 1+ - LEDGER-ENTRIES + LEDGER-ENTRIES MOD
    LEDGER-ENTRY-ADDR >R
    3 9 I + AT-XY
    R@ LE.TICK + @ 6 .R ."   "
    R@ LE.TYPE + C@ CASE
      LET-PUBLISH    OF ." PUB " ENDOF
      LET-TRANSFER   OF ." XFR " ENDOF
      LET-REVOKE     OF ." REV " ENDOF
      LET-CHECKPOINT OF ." CKP " ENDOF
      ." ??? "
    ENDCASE
    R@ LE.CHUNKID + 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL
    ."   "
    R@ LE.ACTOR + 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL
    R> DROP
  LOOP ;

: DRAW-LEDGER-FOOTER  ( -- )
  1 21 AT-XY  HLINE
  1 22 AT-XY  ." [C] Show checkpoint  [Tab] Next screen" ;

\ ------------------------------------------------------------
\ §8  Screen 6: System Status
\ ------------------------------------------------------------

: DRAW-STATUS-HEADER  ( -- )
  1 1 AT-XY  INVERSE
  ." System Status — Geochunk Worlds"
  NO-INV ;

: DRAW-STATUS  ( -- )
  3 3 AT-XY  ." World tick:    " world-tick @ .
  3 4 AT-XY  ." HBW memory:   " hbw-ok @ IF ." HBW allocated" ELSE ." fallback" THEN
  3 5 AT-XY  ." Heap free:     " HEAP-FREE-BYTES .
  3 6 AT-XY  ." Map slots:     " MAP-COUNT . ." / " MAP-SLOTS .
  3 7 AT-XY  ." Cache slots:   " MAX-LOADED .
  3 8 AT-XY  ." Players:       " active-players @ . ." / " MAX-PLAYERS .
  3 9 AT-XY  ." Capabilities:  " cap-count @ . ." / " MAX-CAPS .
  3 10 AT-XY ." Ledger entries:" ledger-count @ . ." / " LEDGER-ENTRIES .
  3 11 AT-XY ." Last ckpt:     " last-ckpt-tick @ .
  3 12 AT-XY ." Network:       " gcw-running @ IF 2 FG ." RUNNING" ELSE 1 FG ." STOPPED" THEN RESET-COLOR
  3 13 AT-XY ." Clients:       " gcw-client-count @ .
  3 15 AT-XY ." Core assignment:"
  3 16 AT-XY ."   Full 0: Main loop + TUI"
  3 17 AT-XY ."   Full 1: Chunk compiler"
  3 18 AT-XY ."   Full 2: World services"
  3 19 AT-XY ."   Full 3: Network I/O"
  3 20 AT-XY ."   uCluster 0: Recipe execution"
  3 21 AT-XY ."   uCluster 1: Constraint checks"
  3 22 AT-XY ."   uCluster 2: Background tasks" ;

: DRAW-STATUS-FOOTER  ( -- )
  1 24 AT-XY  HLINE
  1 25 AT-XY  ." [N] Toggle network  [Tab] Next screen  [Q] Quit" ;

\ ------------------------------------------------------------
\ §9  Screen Dispatcher
\ ------------------------------------------------------------

: DRAW-SCREEN  ( -- )
  CLS
  gcw-screen @ CASE
    0 OF DRAW-MAP-HEADER DRAW-MAP DRAW-MAP-FOOTER ENDOF
    1 OF
      DRAW-CHUNK-HEADER
      current-player @ PL-RX@
      current-player @ PL-RY@
      CACHE-GET DUP inspect-slot !
      DUP DRAW-CHUNK-GEO
      DRAW-CHUNK-INFO
      DRAW-CHUNK-FOOTER
    ENDOF
    2 OF DRAW-BUILD-HEADER DRAW-RECIPE-LIST
         DRAW-RECIPE-PARAMS DRAW-BUILD-FOOTER ENDOF
    3 OF DRAW-VALID-HEADER DRAW-VALID-STAGES DRAW-VALID-FOOTER ENDOF
    4 OF DRAW-ECON-HEADER DRAW-ECON DRAW-ECON-FOOTER ENDOF
    5 OF DRAW-LEDGER-HEADER DRAW-LEDGER DRAW-LEDGER-FOOTER ENDOF
    6 OF DRAW-STATUS-HEADER DRAW-STATUS DRAW-STATUS-FOOTER ENDOF
  ENDCASE ;

: NEXT-SCREEN  ( -- )
  gcw-screen @ 1+ 7 MOD gcw-screen ! ;

\ ------------------------------------------------------------
\ §10  Input Handler
\ ------------------------------------------------------------

: HANDLE-MAP-INPUT  ( key -- )
  CASE
    [CHAR] w OF current-player @ 0 SWAP PLAYER-TURN
               current-player @ PLAYER-MOVE ENDOF
    [CHAR] s OF current-player @ 4 SWAP PL-HEADING!
               current-player @ PLAYER-MOVE ENDOF
    [CHAR] a OF current-player @ 6 SWAP PL-HEADING!
               current-player @ PLAYER-MOVE ENDOF
    [CHAR] d OF current-player @ 2 SWAP PL-HEADING!
               current-player @ PLAYER-MOVE ENDOF
  ENDCASE ;

: HANDLE-BUILD-INPUT  ( key -- )
  CASE
    [CHAR] 1 OF RC-TILE-GRID build-recipe-class !
               RC-TILE-GRID RCP-CLASS! ENDOF
    [CHAR] 2 OF RC-PERLIN build-recipe-class !
               RC-PERLIN RCP-CLASS! ENDOF
    [CHAR] 3 OF RC-CAVE build-recipe-class !
               RC-CAVE RCP-CLASS! ENDOF
    [CHAR] 4 OF RC-DUNGEON build-recipe-class !
               RC-DUNGEON RCP-CLASS! ENDOF
    [CHAR] 5 OF RC-LSYSTEM build-recipe-class !
               RC-LSYSTEM RCP-CLASS! ENDOF
    [CHAR] 6 OF RC-CSG build-recipe-class !
               RC-CSG RCP-CLASS! ENDOF
    [CHAR] 7 OF RC-FLOW build-recipe-class !
               RC-FLOW RCP-CLASS! ENDOF
    [CHAR] g OF  \ Generate preview
      current-player @ PL-RX@
      current-player @ PL-RY@
      CACHE-GET RECIPE-DISPATCH DROP
    ENDOF
    13        OF  \ Enter: build (consume energy)
      current-player @ PL-RX@
      current-player @ PL-RY@
      2DUP REGION-COST
      current-player @ PL-BUILD-E@ OVER >= IF
        current-player @ PL-BUILD-E@ SWAP -
        current-player @ PL-BUILD-E!
        CACHE-GET RECIPE-DISPATCH DROP
      ELSE
        2DROP DROP
      THEN
    ENDOF
  ENDCASE ;

: HANDLE-INPUT  ( -- flag )   \ flag: 0=quit -1=continue
  KEY? 0= IF -1 EXIT THEN
  KEY
  DUP 9 = IF DROP NEXT-SCREEN -1 EXIT THEN   \ Tab
  DUP [CHAR] q = IF DROP 0 EXIT THEN         \ q = quit
  gcw-screen @ CASE
    0 OF HANDLE-MAP-INPUT ENDOF
    2 OF HANDLE-BUILD-INPUT ENDOF
    3 OF
      DUP [CHAR] v = IF DROP
        inspect-slot @ VALIDATE-CHUNK DROP
      THEN
      DUP [CHAR] p = IF DROP
        VR-PASSED? IF
          \ Publish chunk
          inspect-slot @ COMPUTE-CHUNK-ID
          current-player @ PL-ID@
          LEDGER-PUBLISH
        THEN
      THEN
    ENDOF
    4 OF DUP [CHAR] u = IF DROP ECON-UPDATE THEN ENDOF
    6 OF DUP [CHAR] n = IF DROP
      gcw-running @ IF GCW-NET-STOP ELSE GCW-NET-START THEN
    THEN ENDOF
  ENDCASE
  DROP -1 ;

\ ============================================================
\ End of tui.f
\ ============================================================
