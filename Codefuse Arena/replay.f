\ ============================================================
\ World-Secure: Match Replay System
\ ============================================================
\ Deterministic replay from saved receipts + seeds.
\ Verification: re-run match with same seed, compare state roots.
\
\ Requires arena.f to be loaded first.
\ Load via:  S" replay.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Replay State
\ ------------------------------------------------------------

VARIABLE replay-mode     0 replay-mode !   \ 0=off 1=step 2=run
VARIABLE replay-tick                        \ current replay tick
VARIABLE replay-speed    1 replay-speed !   \ ticks per frame (1=slow, 10=fast)
VARIABLE replay-paused   0 replay-paused !
VARIABLE replay-verified 0 replay-verified !

\ Saved receipt for currently loaded replay
0 1 256 BUFFER replay-receipt
0 1 32  BUFFER replay-seed

\ Expected state root from receipt (32 bytes at offset +108)
CREATE expected-root 32 ALLOT

\ Computed state root for verification
CREATE computed-root 32 ALLOT

\ ------------------------------------------------------------
\ §2  Receipt Parsing
\ ------------------------------------------------------------

\ Receipt layout (from arena.f §17):
\   +0:  match-seed (32 bytes)
\   +32: seed-commit (32 bytes)
\   +64: tick count (u16)
\   +66: winner (u8)
\   +67: alive-count (u8)
\   +68: bot scores (4 × u16 = 8 bytes)
\   +76: event hash chain (32 bytes)
\   +108: state root (32 bytes)

: RECEIPT-SEED   ( -- addr )  replay-receipt B.DATA ;
: RECEIPT-COMMIT ( -- addr )  replay-receipt B.DATA 32 + ;
: RECEIPT-TICKS  ( -- n )     replay-receipt B.DATA 64 + W@ ;
: RECEIPT-WINNER ( -- n )     replay-receipt B.DATA 66 + C@ ;
: RECEIPT-ALIVE  ( -- n )     replay-receipt B.DATA 67 + C@ ;
: RECEIPT-SCORE  ( bot# -- n ) 2* replay-receipt B.DATA 68 + + W@ ;
: RECEIPT-EVHASH ( -- addr )  replay-receipt B.DATA 76 + ;
: RECEIPT-ROOT   ( -- addr )  replay-receipt B.DATA 108 + ;

\ Verify seed commitment: SHA-3(seed) == commit
CREATE vc-tmp 32 ALLOT

: VERIFY-COMMITMENT  ( -- flag )
  RECEIPT-SEED 32  vc-tmp SHA3
  RECEIPT-COMMIT  vc-tmp  32 VERIFY ;

\ ------------------------------------------------------------
\ §3  Replay Initialization
\ ------------------------------------------------------------

\ Load replay from last match receipt
: REPLAY-LOAD-LAST  ( -- )
  match-receipt B.DATA  replay-receipt B.DATA  256 CMOVE
  RECEIPT-SEED  replay-seed B.DATA  32 CMOVE
  RECEIPT-ROOT  expected-root  32 CMOVE
  0 replay-tick !
  0 replay-verified !
  CR ." Replay loaded from last match." CR
  ."   Ticks: " RECEIPT-TICKS . CR
  ."   Winner: "
  RECEIPT-WINNER DUP 0>= IF [CHAR] A + EMIT ELSE DROP ." Draw" THEN CR
  ."   Seed commitment valid: " VERIFY-COMMITMENT IF ." YES" ELSE ." NO" THEN CR ;

\ Load replay from filesystem
: REPLAY-LOAD  ( filename-addr filename-len -- )
  \ Read receipt file into replay-receipt buffer
  2DUP replay-receipt LOAD-BUFFER
  DROP DROP
  RECEIPT-SEED  replay-seed B.DATA  32 CMOVE
  RECEIPT-ROOT  expected-root  32 CMOVE
  0 replay-tick !
  0 replay-verified ! ;

\ Initialize match from replay seed (deterministic rebuild)
: REPLAY-INIT  ( -- )
  \ Copy replay seed into match-seed for PRNG
  replay-seed B.DATA  match-seed B.DATA  32 CMOVE
  \ Initialize match with same parameters
  4 RECEIPT-TICKS INIT-MATCH
  1 replay-mode !
  0 replay-paused !
  0 replay-tick ! ;

\ ------------------------------------------------------------
\ §4  Replay Execution
\ ------------------------------------------------------------

\ Run one replay tick (identical to TICK but without network hooks)
: REPLAY-TICK  ( -- )
  GEN-ALL-OBS
  ACTIONS-CLEAR
  DISPATCH-ALL-BOTS
  match-tick @ RESOLVE-ACTIONS
  match-tick @ ADVANCE-PROJECTILES
  DECAY-SHIELDS
  REGEN-ENERGY
  20 PRNG-RANGE 0= IF CELL-HP PLACE-POWERUP THEN
  30 PRNG-RANGE 0= IF CELL-EP PLACE-POWERUP THEN
  match-tick @ CKPT-INTERVAL MOD 0= IF
    match-tick @ CHECKPOINT
  THEN
  scan-flags MAX-BOTS ERASE
  1 match-tick +!
  1 replay-tick +! ;

\ Step one tick in replay mode
: REPLAY-STEP  ( -- )
  replay-mode @ 0= IF
    CR ." No replay loaded. Use REPLAY-LOAD-LAST first." CR EXIT
  THEN
  replay-tick @  RECEIPT-TICKS >= IF
    CR ." Replay complete." CR
    0 replay-mode !  EXIT
  THEN
  REPLAY-TICK
  match-tick @ DRAW-ARENA
  35 13 AT-XY ." [REPLAY] Tick " replay-tick @ .
  ." / " RECEIPT-TICKS . ;

\ Run replay at speed (auto-advance)
: REPLAY-RUN  ( -- )
  replay-mode @ 0= IF
    CR ." No replay loaded." CR EXIT
  THEN
  2 replay-mode !
  0 replay-paused !
  BEGIN
    replay-paused @ 0= IF
      replay-speed @ 0 DO
        replay-tick @  RECEIPT-TICKS >= IF  LEAVE  THEN
        REPLAY-TICK
      LOOP
      match-tick @ DRAW-ARENA
      35 13 AT-XY ." [REPLAY] Tick " replay-tick @ .
      ." / " RECEIPT-TICKS .
    THEN
    \ Check for key input
    KEY? IF
      KEY
      DUP [CHAR] p = IF  DROP  replay-paused @ INVERT replay-paused !  THEN
      DUP [CHAR] + = IF  DROP  replay-speed @ 2* 32 MIN replay-speed !  THEN
      DUP [CHAR] - = IF  DROP  replay-speed @ 2/ 1 MAX replay-speed !  THEN
      DUP 27       = IF  DROP  0 replay-mode !  EXIT  THEN
      DROP
    THEN
    replay-tick @  RECEIPT-TICKS >=
  UNTIL
  0 replay-mode ! ;

\ ------------------------------------------------------------
\ §5  Replay Verification
\ ------------------------------------------------------------

\ Compute state root from current world state
: COMPUTE-STATE-ROOT  ( -- )
  SHA3-INIT
  GRID-DATA GRID-CELLS SHA3-UPDATE
  BOTS-DATA MAX-BOTS BOT-REC * SHA3-UPDATE
  computed-root SHA3-FINAL ;

\ Verify: replay to completion, compare roots
: REPLAY-VERIFY  ( -- flag )
  REPLAY-INIT
  \ Run all ticks silently
  BEGIN
    replay-tick @  RECEIPT-TICKS <
  WHILE
    REPLAY-TICK
  REPEAT
  \ Compare state roots
  COMPUTE-STATE-ROOT
  computed-root  expected-root  32 VERIFY
  DUP replay-verified !
  DUP IF
    CR ." Verification PASSED — state roots match." CR
  ELSE
    CR ." Verification FAILED — state roots differ!" CR
  THEN
  \ Also compare event hash chain
  log-hash  RECEIPT-EVHASH  32 VERIFY IF
    ." Event hash chain: MATCH" CR
  ELSE
    ." Event hash chain: MISMATCH!" CR
  THEN
  \ Compare final scores
  ." Score comparison:" CR
  MAX-BOTS 0 DO
    ."   Bot " I [CHAR] A + EMIT ." : "
    ." replay=" I BOT-SCORE@ .
    ." receipt=" I RECEIPT-SCORE .
    I BOT-SCORE@ I RECEIPT-SCORE = IF ." [OK]" ELSE ." [DIFF]" THEN
    CR
  LOOP ;

\ Compare winner
: REPLAY-CHECK-WINNER  ( -- flag )
  CHECK-WIN  RECEIPT-WINNER = ;

\ ------------------------------------------------------------
\ §6  User Commands
\ ------------------------------------------------------------

: REPLAY-LAST  ( -- )
  REPLAY-LOAD-LAST
  REPLAY-INIT
  PAGE
  CR ." Replay controls:" CR
  ."   SPACE = step one tick" CR
  ."   r     = run continuously" CR
  ."   p     = pause/resume" CR
  ."   +/-   = speed up/down" CR
  ."   v     = verify integrity" CR
  ."   ESC   = exit replay" CR
  CR
  \ Interactive replay loop
  BEGIN
    KEY
    DUP 32 = IF         \ SPACE = step
      DROP REPLAY-STEP
    ELSE DUP [CHAR] r = IF
      DROP REPLAY-RUN
    ELSE DUP [CHAR] v = IF
      DROP REPLAY-VERIFY DROP
    ELSE DUP 27 = IF
      DROP  0 replay-mode !
      CR ." Replay ended." CR  EXIT
    ELSE
      DROP
    THEN THEN THEN THEN
    replay-mode @ 0=
  UNTIL ;

: REPLAY-STATUS  ( -- )
  CR ." === Replay Status ===" CR
  ." Mode: "
  replay-mode @
  CASE
    0 OF ." idle" ENDOF
    1 OF ." step" ENDOF
    2 OF ." running" ENDOF
  ENDCASE CR
  " Tick: " replay-tick @ . ." / " RECEIPT-TICKS . CR
  ." Speed: " replay-speed @ . ." ticks/frame" CR
  ." Verified: " replay-verified @ IF ." YES" ELSE ." NO" THEN CR ;

\ ============================================================
\ Comparison operator (KDOS now provides this)
\ ============================================================

: 0>=  ( x -- flag )  0< 0= ;

CR ." Replay module loaded." CR

