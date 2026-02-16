\ ============================================================
\ Geochunk Worlds: Main Entry Point
\ ============================================================
\ Top-level bootstrap, tick pipeline, demo word.
\
\ Load order enforced here.
\ Entry:  GCW-DEMO  (offline demo)
\         GCW-START (full MMO server)
\ ============================================================

\ ------------------------------------------------------------
\ §1  Load Order
\ ------------------------------------------------------------
\ Each file uses FSLOAD.  Dependencies resolved by order.

: GCW-LOAD  ( -- )
  CR ." [GCW] Loading Geochunk Worlds..." CR
  S" world.f"      FSLOAD  CR ." [GCW]  world.f      loaded"
  S" recipe.f"     FSLOAD  CR ." [GCW]  recipe.f     loaded"
  S" validate.f"   FSLOAD  CR ." [GCW]  validate.f   loaded"
  S" provenance.f" FSLOAD  CR ." [GCW]  provenance.f loaded"
  S" govern.f"     FSLOAD  CR ." [GCW]  govern.f     loaded"
  S" tui.f"        FSLOAD  CR ." [GCW]  tui.f        loaded"
  S" net.f"        FSLOAD  CR ." [GCW]  net.f        loaded"
  CR ." [GCW] All modules loaded." CR ;

\ ------------------------------------------------------------
\ §2  World Tick Pipeline
\ ------------------------------------------------------------
\ Per-tick processing executed on each main-loop iteration.
\ Uses KDOS PIPELINE for structured multi-stage tick.
\
\ Pipeline stages:
\   0  Input processing  (TUI key handling)
\   1  Player tick        (energy regen, status)
\   2  Economy update     (periodic recompute)
\   3  Network poll       (accept, dispatch, broadcast)
\   4  Provenance check   (checkpoint if due)
\   5  Render             (redraw current screen)

VARIABLE gcw-quit  0 gcw-quit !

: STAGE-INPUT  ( -- )
  HANDLE-INPUT 0= IF -1 gcw-quit ! THEN ;

: STAGE-PLAYER-TICK  ( -- )
  WORLD-TICK ;

: STAGE-ECON-TICK  ( -- )
  \ Update economy every 64 ticks
  world-tick @ 63 AND 0= IF
    ECON-UPDATE
  THEN ;

: STAGE-NET-TICK  ( -- )
  gcw-running @ IF
    GCW-NET-POLL
  THEN ;

: STAGE-PROVENANCE-TICK  ( -- )
  world-tick @ CHECKPOINT? IF
    MAKE-CHECKPOINT
  THEN ;

: STAGE-RENDER  ( -- )
  DRAW-SCREEN ;

\ Create pipeline for world tick
6 PIPELINE gcw-pipeline
' STAGE-INPUT         0 gcw-pipeline PIPELINE-STAGE!
' STAGE-PLAYER-TICK   1 gcw-pipeline PIPELINE-STAGE!
' STAGE-ECON-TICK     2 gcw-pipeline PIPELINE-STAGE!
' STAGE-NET-TICK      3 gcw-pipeline PIPELINE-STAGE!
' STAGE-PROVENANCE-TICK 4 gcw-pipeline PIPELINE-STAGE!
' STAGE-RENDER        5 gcw-pipeline PIPELINE-STAGE!

\ Execute one full world tick
: GCW-TICK  ( -- )
  gcw-pipeline PIPELINE-RUN
  1 world-tick +! ;

\ ------------------------------------------------------------
\ §3  Micro-Core Dispatch
\ ------------------------------------------------------------
\ Offload compute-heavy operations to micro-cores.

: GCW-SETUP-UCORES  ( -- )
  \ uCluster 0: Recipe execution sandbox
  0 UCORE-CLUSTER!
  ' RECIPE-DISPATCH 0 UCORE-ENTRY!
  1024 0 UCORE-BUDGET!
  0 UCORE-SANDBOX!

  \ uCluster 1: Constraint validation sandbox
  1 UCORE-CLUSTER!
  ' VALIDATE-CHUNK 1 UCORE-ENTRY!
  2048 1 UCORE-BUDGET!
  1 UCORE-SANDBOX!

  CR ." [GCW] Micro-cores configured." CR ;

\ ------------------------------------------------------------
\ §4  Initialisation
\ ------------------------------------------------------------

: GCW-INIT  ( -- )
  CR
  ." ======================================" CR
  ."   Geochunk Worlds v0.1" CR
  ."   Persistent Worldcraft MMO" CR
  ."   for Megapad-64 / KDOS v1.1" CR
  ." ======================================" CR
  CR
  WORLD-INIT
  VALIDATE-INIT
  LEDGER-INIT
  CAP-INIT
  ECON-INIT
  RCP-INIT
  0 gcw-quit !
  0 gcw-screen !
  CR ." [GCW] Systems initialised." CR ;

\ ------------------------------------------------------------
\ §5  Demo Mode (offline, single-player)
\ ------------------------------------------------------------

: GCW-DEMO  ( -- )
  GCW-INIT
  CR ." [GCW] Seeding origin chunk..." CR
  12345 WORLD-SEED
  CR ." [GCW] Spawning player 0..." CR
  0 PLAYER-SPAWN
  0 current-player !
  \ Generate initial chunk with cave automata
  RC-CAVE RCP-CLASS!
  42 RCP-SEED!
  128 RCP-DENSITY!
  5 RCP-ITERS!
  MAT-SOLID RCP-MAT-A!
  MAT-VOID  RCP-MAT-B!
  0 0 CACHE-GET RECIPE-DISPATCH DROP
  \ Validate the origin chunk
  0 0 CACHE-GET VALIDATE-CHUNK DROP
  CR ." [GCW] Demo ready. Entering main loop..." CR
  CR ." [GCW] Tab=switch screens  WASD=move  Q=quit" CR
  BEGIN
    GCW-TICK
    gcw-quit @
  UNTIL
  CLS
  ." [GCW] Goodbye." CR ;

\ ------------------------------------------------------------
\ §6  Full Server Mode (MMO)
\ ------------------------------------------------------------

: GCW-START  ( -- )
  GCW-INIT
  12345 WORLD-SEED
  0 PLAYER-SPAWN
  0 current-player !
  \ Setup micro-cores
  GCW-SETUP-UCORES
  \ Start networking
  GCW-NET-START
  CR ." [GCW] Server mode active on TCP 7770 / UDP 7771" CR
  CR ." [GCW] Tab=switch  WASD=move  Q=quit" CR
  BEGIN
    GCW-TICK
    gcw-quit @
  UNTIL
  GCW-NET-STOP
  CLS
  ." [GCW] Server shutdown." CR ;

\ ============================================================
\ End of main.f
\ ============================================================
