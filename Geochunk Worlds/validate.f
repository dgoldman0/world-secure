\ ============================================================
\ Geochunk Worlds: Geometry Validation Pipeline
\ ============================================================
\ Math-heavy validation layer enforcing constraints on chunks.
\ Each stage checks a specific invariant.  All must pass for
\ a chunk to be published.
\
\ Requires world.f, recipe.f to be loaded first.
\ Load via:  S" validate.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Validation Result
\ ------------------------------------------------------------

\ Result field offsets (16 bytes)
0  CONSTANT VR.PASSMASK     \ u8 — bit per stage
1  CONSTANT VR.FAILSTAGE    \ u8 — first failing stage (0xFF=all pass)
2  CONSTANT VR.FAILCODE     \ u16 — stage-specific error
4  CONSTANT VR.FAILDETAIL   \ u32 — cell index / count / etc.
8  CONSTANT VR.CYCLES       \ u32 — total cycles used
12 CONSTANT VR.RESERVED     \ 4 bytes

: VR-ADDR  ( -- addr )  valid-result ;

: VR-CLEAR  ( -- )  VR-ADDR 16 ERASE  0xFF VR-ADDR VR.FAILSTAGE + C! ;

: VR-PASS!  ( stage -- )
  1 SWAP LSHIFT  VR-ADDR VR.PASSMASK + C@  OR
  VR-ADDR VR.PASSMASK + C! ;

: VR-FAIL!  ( stage code detail -- )
  VR-ADDR VR.FAILDETAIL + !
  VR-ADDR VR.FAILCODE + W!
  DUP VR-ADDR VR.FAILSTAGE + C@ 0xFF = IF
    VR-ADDR VR.FAILSTAGE + C!
  ELSE
    DROP
  THEN ;

: VR-PASSED?  ( -- flag )
  VR-ADDR VR.FAILSTAGE + C@ 0xFF = ;

: VR-PASSMASK@  ( -- mask )  VR-ADDR VR.PASSMASK + C@ ;

\ Budget tracking
VARIABLE val-cycle-start

: VAL-BEGIN  ( -- )  CYCLES val-cycle-start ! ;

: VAL-END  ( -- )
  CYCLES val-cycle-start @ -
  VR-ADDR VR.CYCLES + @ +
  VR-ADDR VR.CYCLES + ! ;

\ ------------------------------------------------------------
\ §2  Stage 0: Bounds Validation
\ ------------------------------------------------------------
\ Every cell has material ∈ [0, MAT-MAX],
\ height ∈ [0, 255], flags use only defined bits.
\ No void adjacent to fluid without containment.

\ Error codes for bounds
0x0001 CONSTANT VBE-BAD-MAT
0x0002 CONSTANT VBE-BAD-FLAGS
0x0003 CONSTANT VBE-FLUID-LEAK

: VAL-BOUNDS  ( slot# -- )
  VAL-BEGIN
  >R
  CHUNK-LAYERS 0 DO
    CHUNK-H 0 DO
      CHUNK-W 0 DO
        \ Check material range
        I J K R@ CELL-MAT@ DUP MAT-MAX > IF
          0 VBE-BAD-MAT
          K CHUNK-W CHUNK-H * *  J CHUNK-W * +  I +
          VR-FAIL!
          DROP R> DROP VAL-END EXIT
        THEN
        DROP
        \ Check flags (only bits 0–3 defined)
        I J K R@ CELL-FLAGS@ 0x0F INVERT AND 0<> IF
          0 VBE-BAD-FLAGS
          K CHUNK-W CHUNK-H * *  J CHUNK-W * +  I +
          VR-FAIL!
          R> DROP VAL-END EXIT
        THEN
      LOOP
    LOOP
  LOOP
  \ Fluid containment check (layer 0 only)
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J 0 R@ CELL-MAT@ MAT-FLUID = IF
        \ Check 4-neighbors for containment
        I 0= J 0= OR I CHUNK-W 1- = OR J CHUNK-H 1- = OR IF
          \ Edge cell: fluid is contained by chunk boundary (OK)
        ELSE
          \ Interior: check at least one axis has solid neighbor
          I 1- J 0 R@ CELL-MAT@ MAT-VOID =
          I 1+ J 0 R@ CELL-MAT@ MAT-VOID = AND
          J 1- I SWAP 0 R@ CELL-MAT@ MAT-VOID =  AND
          J 1+ I SWAP 0 R@ CELL-MAT@ MAT-VOID =  AND IF
            \ Surrounded by void on all 4 sides → leak
            0 VBE-FLUID-LEAK
            J CHUNK-W * I +
            VR-FAIL!
            R> DROP VAL-END EXIT
          THEN
        THEN
      THEN
    LOOP
  LOOP
  0 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §3  Stage 1: Boundary Compatibility
\ ------------------------------------------------------------
\ Verify chunk boundary matches neighbor boundaries.

0x0101 CONSTANT VBE-BND-MISMATCH

: VAL-BOUNDARY  ( slot# -- )
  VAL-BEGIN
  >R
  \ Extract boundary from current geometry
  R@ BND-EXTRACT
  \ Check neighbors if they exist in cache
  R@ CACHE-SLOT-RX@  R@ CACHE-SLOT-RY@ 1-  CACHE-FIND  \ north neighbor
  DUP -1 <> IF
    R@ 0  SWAP 2  BND-COMPATIBLE? 0= IF
      1 VBE-BND-MISMATCH 0 VR-FAIL!
      R> DROP VAL-END EXIT
    THEN
  ELSE DROP THEN
  R@ CACHE-SLOT-RX@ 1+  R@ CACHE-SLOT-RY@  CACHE-FIND  \ east neighbor
  DUP -1 <> IF
    R@ 1  SWAP 3  BND-COMPATIBLE? 0= IF
      1 VBE-BND-MISMATCH 1 VR-FAIL!
      R> DROP VAL-END EXIT
    THEN
  ELSE DROP THEN
  R@ CACHE-SLOT-RX@  R@ CACHE-SLOT-RY@ 1+  CACHE-FIND  \ south neighbor
  DUP -1 <> IF
    R@ 2  SWAP 0  BND-COMPATIBLE? 0= IF
      1 VBE-BND-MISMATCH 2 VR-FAIL!
      R> DROP VAL-END EXIT
    THEN
  ELSE DROP THEN
  R@ CACHE-SLOT-RX@ 1-  R@ CACHE-SLOT-RY@  CACHE-FIND  \ west neighbor
  DUP -1 <> IF
    R@ 3  SWAP 1  BND-COMPATIBLE? 0= IF
      1 VBE-BND-MISMATCH 3 VR-FAIL!
      R> DROP VAL-END EXIT
    THEN
  ELSE DROP THEN
  1 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §4  Stage 2: Manifold/Topology
\ ------------------------------------------------------------
\ No floating solids without support (unless climbable).
\ Connected components count check.
\ Uses flood fill on layer 0.

0x0201 CONSTANT VBE-FLOATING
0x0202 CONSTANT VBE-TOO-MANY-CC

\ Flood-fill visited bitmap (256 bits = 32 bytes for layer 0)
CREATE ff-visited  32 ALLOT

: FF-CLEAR  ( -- )  ff-visited 32 ERASE ;
: FF-BIT    ( x y -- byte-off bit-mask )
  CHUNK-W * +     \ linear index
  DUP 3 RSHIFT    \ byte offset
  SWAP 7 AND 1 SWAP LSHIFT  ;   \ bit mask

: FF-VISITED?  ( x y -- flag )
  FF-BIT  ff-visited + C@ AND 0<> ;

: FF-MARK  ( x y -- )
  FF-BIT  ff-visited + DUP C@ ROT OR SWAP C! ;

\ BFS queue (max 256 entries for 16×16)
CREATE ff-queue  512 ALLOT   \ 256 × 2 bytes (x, y)
VARIABLE ff-qhead
VARIABLE ff-qtail

: FF-ENQUEUE  ( x y -- )
  ff-qtail @ 2 * ff-queue + >R
  R@ 1+ C!  R@ C!
  R> DROP
  1 ff-qtail +!
  ff-qtail @ 256 = IF 0 ff-qtail ! THEN ;

: FF-DEQUEUE  ( -- x y )
  ff-qhead @ 2 * ff-queue + >R
  R@ C@  R@ 1+ C@
  R> DROP
  1 ff-qhead +!
  ff-qhead @ 256 = IF 0 ff-qhead ! THEN ;

: FF-EMPTY?  ( -- flag )  ff-qhead @ ff-qtail @ = ;

\ Flood fill from (x,y), counting cells.  Only considers non-void layer 0.
: FLOOD-FILL  ( x y slot# -- count )
  >R
  0 >R             \ count on return stack
  0 ff-qhead !  0 ff-qtail !
  2DUP FF-MARK
  FF-ENQUEUE
  BEGIN FF-EMPTY? 0= WHILE
    FF-DEQUEUE
    R> 1+ >R       \ increment count
    \ Check 4 neighbors
    DUP 0> IF       \ north: (x, y-1)
      OVER OVER 1-
      2DUP FF-VISITED? 0= IF
        2DUP 0 3 PICK CELL-MAT@ MAT-VOID <> IF
          2DUP FF-MARK  2DUP FF-ENQUEUE
        THEN
      THEN
      2DROP
    THEN
    DUP CHUNK-H 1- < IF  \ south: (x, y+1)
      OVER OVER 1+
      2DUP FF-VISITED? 0= IF
        2DUP 0 3 PICK CELL-MAT@ MAT-VOID <> IF
          2DUP FF-MARK  2DUP FF-ENQUEUE
        THEN
      THEN
      2DROP
    THEN
    OVER 0> IF       \ west: (x-1, y)
      OVER 1- OVER
      2DUP FF-VISITED? 0= IF
        2DUP 0 3 PICK CELL-MAT@ MAT-VOID <> IF
          2DUP FF-MARK  2DUP FF-ENQUEUE
        THEN
      THEN
      2DROP
    THEN
    OVER CHUNK-W 1- < IF  \ east: (x+1, y)
      OVER 1+ OVER
      2DUP FF-VISITED? 0= IF
        2DUP 0 3 PICK CELL-MAT@ MAT-VOID <> IF
          2DUP FF-MARK  2DUP FF-ENQUEUE
        THEN
      THEN
      2DROP
    THEN
    2DROP
  REPEAT
  R> R> DROP ;    \ count, drop slot

\ Count connected components of non-void cells (layer 0)
: COUNT-COMPONENTS  ( slot# -- n )
  >R
  FF-CLEAR
  0           \ component count
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J FF-VISITED? 0= IF
        I J 0 R@ CELL-MAT@ MAT-VOID <> IF
          I J R@ FLOOD-FILL DROP   \ side-effect: marks visited
          1+                        \ increment component count
        THEN
      THEN
    LOOP
  LOOP
  R> DROP ;

: VAL-MANIFOLD  ( slot# -- )
  VAL-BEGIN
  >R
  \ Check for floating solids: any solid cell at layer > 0
  \ must have solid below or be flagged climbable
  CHUNK-LAYERS 1 DO       \ layers 1..3
    CHUNK-H 0 DO
      CHUNK-W 0 DO
        I J K R@ CELL-MAT@ MAT-SOLID = IF
          I J K 1- R@ CELL-MAT@ MAT-SOLID <> IF
            I J K R@ CELL-FLAGS@ CF-CLIMBABLE AND 0= IF
              2 VBE-FLOATING
              K CHUNK-W CHUNK-H * *  J CHUNK-W * +  I +
              VR-FAIL!
              R> DROP VAL-END EXIT
            THEN
          THEN
        THEN
      LOOP
    LOOP
  LOOP
  \ Check connected component count
  R@ COUNT-COMPONENTS DUP 4 > IF
    2 VBE-TOO-MANY-CC SWAP VR-FAIL!
    R> DROP VAL-END EXIT
  THEN
  DROP
  2 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §5  Stage 3: Pathability
\ ------------------------------------------------------------
\ At least one walkable path from each boundary entry to
\ at least one other boundary entry.

0x0301 CONSTANT VBE-NO-PATH
0x0302 CONSTANT VBE-TRAPPED

\ Find walkable boundary entry points
CREATE bnd-entries  64 ALLOT   \ max 64: x,y pairs (32 entries)
VARIABLE bnd-entry-count

: FIND-BND-ENTRIES  ( slot# -- )
  >R
  0 bnd-entry-count !
  \ North edge (y=0)
  CHUNK-W 0 DO
    I 0 0 R@ CELL-FLAGS@ CF-WALKABLE AND IF
      I bnd-entries bnd-entry-count @ 2 * + C!
      0 bnd-entries bnd-entry-count @ 2 * + 1+ C!
      1 bnd-entry-count +!
    THEN
  LOOP
  \ South edge (y=15)
  CHUNK-W 0 DO
    I CHUNK-H 1- 0 R@ CELL-FLAGS@ CF-WALKABLE AND IF
      I bnd-entries bnd-entry-count @ 2 * + C!
      CHUNK-H 1- bnd-entries bnd-entry-count @ 2 * + 1+ C!
      1 bnd-entry-count +!
    THEN
  LOOP
  \ East edge (x=15)
  CHUNK-H 0 DO
    CHUNK-W 1- I 0 R@ CELL-FLAGS@ CF-WALKABLE AND IF
      CHUNK-W 1- bnd-entries bnd-entry-count @ 2 * + C!
      I bnd-entries bnd-entry-count @ 2 * + 1+ C!
      1 bnd-entry-count +!
    THEN
  LOOP
  \ West edge (x=0)
  CHUNK-H 0 DO
    0 I 0 R@ CELL-FLAGS@ CF-WALKABLE AND IF
      0 bnd-entries bnd-entry-count @ 2 * + C!
      I bnd-entries bnd-entry-count @ 2 * + 1+ C!
      1 bnd-entry-count +!
    THEN
  LOOP
  R> DROP ;

: VAL-PATHABLE  ( slot# -- )
  VAL-BEGIN
  >R
  R@ FIND-BND-ENTRIES
  bnd-entry-count @ 0= IF
    \ No walkable boundary entries — fail
    3 VBE-NO-PATH 0 VR-FAIL!
    R> DROP VAL-END EXIT
  THEN
  bnd-entry-count @ 1 = IF
    \ Only one entry — technically traversable (dead end OK for now)
    3 VR-PASS!
    R> DROP VAL-END EXIT
  THEN
  \ Check first entry can reach at least one other entry via flood fill
  FF-CLEAR
  bnd-entries C@ bnd-entries 1+ C@  R@ FLOOD-FILL DROP
  \ Now check if any other entry was reached
  0   \ reached-other flag
  bnd-entry-count @ 1 DO
    bnd-entries I 2 * + C@  bnd-entries I 2 * + 1+ C@
    FF-VISITED? IF DROP -1 LEAVE THEN
  LOOP
  0= IF
    3 VBE-TRAPPED 1 VR-FAIL!
    R> DROP VAL-END EXIT
  THEN
  3 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §6  Stage 4: Collision Validity
\ ------------------------------------------------------------
\ Solid cells form valid collision volumes.
\ No zero-thickness walls.

0x0401 CONSTANT VBE-THIN-WALL

: VAL-COLLISION  ( slot# -- )
  VAL-BEGIN
  >R
  \ Check: every solid cell has at least 1 solid neighbor in
  \ same layer (no isolated single-cell walls that break collision)
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J 0 R@ CELL-MAT@ MAT-SOLID = IF
        0   \ neighbor count
        I 0> IF
          I 1- J 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        I CHUNK-W 1- < IF
          I 1+ J 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        J 0> IF
          I J 1- 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        J CHUNK-H 1- < IF
          I J 1+ 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        \ Single isolated solid with no neighbors → thin wall
        0= IF
          \ Allow if it's a 1-cell pillar (support marking)
          I J 0 R@ CELL-FLAGS@ CF-DESTRUCTIBLE AND 0= IF
            4 VBE-THIN-WALL J CHUNK-W * I + VR-FAIL!
            R> DROP VAL-END EXIT
          THEN
        THEN
      THEN
    LOOP
  LOOP
  4 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §7  Stage 5: Flow/Stability
\ ------------------------------------------------------------
\ Fluid containment + structural support check.

0x0501 CONSTANT VBE-FLUID-UNCONTAINED
0x0502 CONSTANT VBE-OVERHANG

3 CONSTANT MAX-OVERHANG   \ max unsupported cantilever

: VAL-FLOW  ( slot# -- )
  VAL-BEGIN
  >R
  \ Fluid containment: every fluid cell must have solid or
  \ chunk edge on at least 2 sides (simple containment)
  CHUNK-H 0 DO
    CHUNK-W 0 DO
      I J 0 R@ CELL-MAT@ MAT-FLUID = IF
        0   \ containment count
        I 0= IF 1+ THEN
        I CHUNK-W 1- = IF 1+ THEN
        J 0= IF 1+ THEN
        J CHUNK-H 1- = IF 1+ THEN
        I 0> IF
          I 1- J 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        I CHUNK-W 1- < IF
          I 1+ J 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        J 0> IF
          I J 1- 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        J CHUNK-H 1- < IF
          I J 1+ 0 R@ CELL-MAT@ MAT-SOLID = IF 1+ THEN
        THEN
        2 < IF
          5 VBE-FLUID-UNCONTAINED J CHUNK-W * I + VR-FAIL!
          R> DROP VAL-END EXIT
        THEN
      THEN
    LOOP
  LOOP
  \ Structural overhang check (layers 1+)
  \ A solid cell at layer L with no support within MAX-OVERHANG
  \ cells horizontally at layer L-1 fails.
  CHUNK-LAYERS 1 DO
    CHUNK-H 0 DO
      CHUNK-W 0 DO
        I J K R@ CELL-MAT@ MAT-SOLID = IF
          I J K R@ CELL-FLAGS@ CF-CLIMBABLE AND 0= IF
            \ Check for support: solid at same (x,y) layer below
            I J K 1- R@ CELL-MAT@ MAT-SOLID <> IF
              \ No direct support — check horizontal neighbors below
              0   \ found-support flag
              MAX-OVERHANG NEGATE MAX-OVERHANG 1+ DO
                MAX-OVERHANG NEGATE MAX-OVERHANG 1+ DO
                  I J + 0 MAX CHUNK-W 1- MIN
                  J K + 0 MAX CHUNK-H 1- MIN
                  OVER OVER K 1- R@ CELL-MAT@ MAT-SOLID = IF
                    DROP DROP -1  \ found support
                    LEAVE
                  THEN
                  2DROP
                LOOP
                IF LEAVE THEN
              LOOP
              0= IF
                5 VBE-OVERHANG
                K CHUNK-W CHUNK-H * *  J CHUNK-W * +  I +
                VR-FAIL!
                R> DROP VAL-END EXIT
              THEN
            THEN
          THEN
        THEN
      LOOP
    LOOP
  LOOP
  5 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §8  Stage 6: Budget Limits
\ ------------------------------------------------------------
\ Resource budget enforcement.

0x0601 CONSTANT VBE-SOLID-OVER
0x0602 CONSTANT VBE-FLUID-OVER
0x0603 CONSTANT VBE-EMISSIVE-OVER
0x0604 CONSTANT VBE-COMPLEXITY

\ Budget thresholds (configurable)
CHUNK-CELLS 75 100 */  CONSTANT SOLID-BUDGET    \ 75% = 768 cells
CHUNK-CELLS 25 100 */  CONSTANT FLUID-BUDGET    \ 25% = 256 cells
16                     CONSTANT EMISSIVE-BUDGET  \ max emissive cells
16                     CONSTANT NAV-LINK-BUDGET  \ max nav links
1024                   CONSTANT COMPLEXITY-BUDGET \ entropy × count

: VAL-BUDGET  ( slot# -- )
  VAL-BEGIN
  >R
  0 0 0   \ solid-count fluid-count emissive-count
  CHUNK-LAYERS 0 DO
    CHUNK-H 0 DO
      CHUNK-W 0 DO
        I J K R@ CELL-MAT@ CASE
          MAT-SOLID OF ROT 1+ -ROT ENDOF
          MAT-FLUID OF SWAP 1+ SWAP ENDOF
        ENDCASE
        I J K R@ CELL-FLAGS@ CF-EMISSIVE AND IF
          1+
        THEN
      LOOP
    LOOP
  LOOP
  \ Check emissive budget
  DUP EMISSIVE-BUDGET > IF
    6 VBE-EMISSIVE-OVER ROT VR-FAIL!
    2DROP R> DROP VAL-END EXIT
  THEN
  DROP
  \ Check fluid budget
  DUP FLUID-BUDGET > IF
    6 VBE-FLUID-OVER SWAP VR-FAIL!
    DROP R> DROP VAL-END EXIT
  THEN
  DROP
  \ Check solid budget
  DUP SOLID-BUDGET > IF
    6 VBE-SOLID-OVER SWAP VR-FAIL!
    R> DROP VAL-END EXIT
  THEN
  DROP
  6 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §9  Stage 7: Certificate Generation
\ ------------------------------------------------------------
\ If all prior stages pass, compute chunk ID and sign certificate.

: VAL-CERTIFICATE  ( slot# -- )
  VAL-BEGIN
  >R
  \ Check all prior stages passed (bits 0–6 set)
  VR-PASSMASK@ 0x7F AND 0x7F <> IF
    \ Not all stages passed — skip certificate
    R> DROP VAL-END EXIT
  THEN
  \ Compute chunk_id = SHA-3(recipe_id || params || geometry)
  SHA3-INIT
  R@ HDR-RECIPEID@ 8 SHA3-UPDATE     \ recipe ID
  RCP-ADDR 64 SHA3-UPDATE             \ recipe params
  R@ CHUNK-GEO CHUNK-GEO-SZ SHA3-UPDATE  \ geometry
  R@ HDR-CHUNKID@ SHA3-FINAL          \ write 32-byte hash
  \ Compute boundary hash
  SHA3-INIT
  R@ CHUNK-BND CHUNK-BND-SZ SHA3-UPDATE
  R@ CHUNK-CERT 49 + SHA3-FINAL       \ boundary_hash at cert+49
  \ Build certificate fields
  R@ CHUNK-CERT >R
  0 R@ C!                             \ cert_type = publish
  R> DROP
  \ Copy chunk_id into cert+1
  2 PICK HDR-CHUNKID@ R@ CHUNK-CERT 1+ 32 CMOVE
  \ Copy recipe_id into cert+33
  2 PICK HDR-RECIPEID@ R@ CHUNK-CERT 33 + 8 CMOVE
  \ Ruleset ID (SHA-3 of validation version — fixed for now)
  R@ CHUNK-CERT 41 + 8 ERASE
  \ Owner capability hash at cert+81
  R@ HDR-OWNER@ R@ CHUNK-CERT 81 + 8 CMOVE
  \ Timestamp
  world-tick @ R@ CHUNK-CERT 89 + !
  \ Signature: SHA-3(cert fields || zero for now — no private key in v1)
  SHA3-INIT
  R@ CHUNK-CERT 93 SHA3-UPDATE
  R@ CHUNK-CERT 93 + SHA3-FINAL      \ 32 bytes, but we store in cert field
  \ Mark chunk as published + verified
  R@ HDR-FLAGS@ CHF-PUBLISHED OR CHF-VERIFIED OR
  R@ HDR-FLAGS!
  7 VR-PASS!
  R> DROP
  VAL-END ;

\ ------------------------------------------------------------
\ §10  Full Validation Pipeline
\ ------------------------------------------------------------

8 PIPELINE validate-pipe

: VALIDATE-INIT  ( -- )
  ' VAL-BOUNDS      validate-pipe P.ADD
  ' VAL-BOUNDARY    validate-pipe P.ADD
  ' VAL-MANIFOLD    validate-pipe P.ADD
  ' VAL-PATHABLE    validate-pipe P.ADD
  ' VAL-COLLISION   validate-pipe P.ADD
  ' VAL-FLOW        validate-pipe P.ADD
  ' VAL-BUDGET      validate-pipe P.ADD
  ' VAL-CERTIFICATE validate-pipe P.ADD ;

\ Run full validation on a cached chunk
: VALIDATE-CHUNK  ( slot# -- flag )
  VR-CLEAR
  DUP VAL-BOUNDS
  VR-PASSED? 0= IF DROP 0 EXIT THEN
  DUP VAL-BOUNDARY
  VR-PASSED? 0= IF DROP 0 EXIT THEN
  DUP VAL-MANIFOLD
  DUP VAL-PATHABLE
  DUP VAL-COLLISION
  DUP VAL-FLOW
  DUP VAL-BUDGET
  VR-PASSMASK@ 0x7F AND 0x7F = IF
    VAL-CERTIFICATE
    VR-PASSED? EXIT
  THEN
  DROP 0 ;

\ Print validation result
: .VALIDATION  ( -- )
  CR ." Validation result:" CR
  ."   Pass mask: " VR-PASSMASK@ HEX . DECIMAL CR
  VR-PASSED? IF
    2 FG ."   ALL STAGES PASSED" RESET-COLOR CR
  ELSE
    1 FG
    ."   Failed at stage " VR-ADDR VR.FAILSTAGE + C@ . CR
    ."   Error code: "     VR-ADDR VR.FAILCODE + W@ HEX . DECIMAL CR
    ."   Detail: "         VR-ADDR VR.FAILDETAIL + @ . CR
    RESET-COLOR
  THEN
  ."   Cycles used: " VR-ADDR VR.CYCLES + @ . CR ;

\ ============================================================
\ End of validate.f
\ ============================================================
