\ ============================================================
\ World-Secure: Extended TUI Screens
\ ============================================================
\ Additional screens beyond the basic arena viewer in arena.f.
\ Uses KDOS SCREENS framework + ANSI escape codes.
\
\ Requires arena.f to be loaded first.
\ Load via:  S" tui.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Screen State
\ ------------------------------------------------------------

VARIABLE current-screen  0 current-screen !
\ Screen IDs:
\   0 = Arena (grid + sidebar) — handled by arena.f
\   1 = Bot Detail
\   2 = Event Log
\   3 = System Status / Debug
\   4 = Replay Controls (when replay.f loaded)

VARIABLE detail-bot      0 detail-bot !   \ which bot to show in detail
VARIABLE log-scroll      0 log-scroll !   \ event log scroll offset

\ ANSI helpers (extend KDOS primitives)
: CLS     PAGE ;
: BOX-H   ( width -- )  0 DO [CHAR] - EMIT LOOP ;
: BOX-TOP ( col row width -- )
  >R  AT-XY  [CHAR] + EMIT  R@ 2 - BOX-H  [CHAR] + EMIT  R> DROP ;
: BOX-BOT ( col row width -- )  BOX-TOP ;
: BOX-ROW ( col row -- )
  AT-XY  [CHAR] | EMIT ;

\ Inverse video
: INVERSE    27 EMIT [CHAR] [ EMIT [CHAR] 7 EMIT [CHAR] m EMIT ;
: NO-INVERSE 27 EMIT [CHAR] [ EMIT [CHAR] 2 EMIT [CHAR] 7 EMIT [CHAR] m EMIT ;

\ ------------------------------------------------------------
\ §2  Bot Detail Screen
\ ------------------------------------------------------------

: DRAW-BOT-HEADER  ( bot# -- )
  1 1 AT-XY  INVERSE
  ." Bot " DUP [CHAR] A + EMIT ."  — Detail View"
  NO-INVERSE
  DROP ;

: DRAW-BOT-STATS  ( bot# -- )
  DUP >R
  3 3 AT-XY   ." Status:   "
  R@ BOT-STATUS@
  CASE
    0 OF 2 FG ." ALIVE" RESET-COLOR ENDOF
    1 OF 1 FG BOLD ." DEAD" RESET-COLOR ENDOF
    2 OF 3 FG ." TIMEOUT" RESET-COLOR ENDOF
  ENDCASE

  3 4 AT-XY   ." Position: (" R@ BOT-X@ . ." , " R@ BOT-Y@ . ." )"
  3 5 AT-XY   ." Heading:  " R@ BOT-HEADING@
  CASE
    0 OF ." N"  ENDOF  1 OF ." NE" ENDOF
    2 OF ." E"  ENDOF  3 OF ." SE" ENDOF
    4 OF ." S"  ENDOF  5 OF ." SW" ENDOF
    6 OF ." W"  ENDOF  7 OF ." NW" ENDOF
  ENDCASE

  3 7 AT-XY   ." Health:   "
  R@ BOT-HEALTH@ DUP 3 .R ." /100  "
  \ Health bar (20 chars wide)
  ." ["
  DUP 5 / 0 DO
    DUP I 5 * < IF  7 FG DIM [CHAR] . EMIT RESET-COLOR
    ELSE  2 FG [CHAR] = EMIT RESET-COLOR
    THEN
  20 +LOOP
  DROP ." ]"

  3 8 AT-XY   ." Energy:   " R@ BOT-ENERGY@ 3 .R ." /100  "
  ." ["
  R@ BOT-ENERGY@ 5 / 0 DO 6 FG [CHAR] = EMIT RESET-COLOR LOOP
  20 R@ BOT-ENERGY@ 5 / - 0 DO [CHAR] . EMIT LOOP
  ." ]"

  3 9 AT-XY   ." Shield:   " R@ BOT-SHIELD@ 3 .R
  R@ BOT-SHIELD@ 0> IF
    ."   " 4 FG
    R@ BOT-SHIELD@ 0 DO [CHAR] # EMIT LOOP
    RESET-COLOR
  THEN

  3 11 AT-XY  ." Score:    " R@ BOT-SCORE@ .
  3 12 AT-XY  ." Kills:    " R@ BOT-KILLS@ .

  R> DROP ;

: DRAW-BOT-OBS-HEX  ( bot# -- )
  >R
  3 14 AT-XY  ." Observation (hex dump):"
  R@ OBS-ADDR  OBS-SIZE  ( addr len )
  4 0 DO                         \ 4 rows of 16 bytes
    3 I 15 + AT-XY
    16 0 DO
      DUP C@
      DUP 16 < IF [CHAR] 0 EMIT THEN
      DUP 0 .R SPACE
      1+
    LOOP
  LOOP
  DROP
  R> DROP ;

: DRAW-BOT-LAST-ACTION  ( bot# -- )
  >R
  3 20 AT-XY  ." Last Action: "
  R@ ACTION@ DROP
  CASE
    ACT-WAIT   OF ." WAIT"                            ENDOF
    ACT-MOVE   OF ." MOVE (speed " R@ ACTION@ NIP . ." )" ENDOF
    ACT-TURNL  OF ." TURN-LEFT (steps " R@ ACTION@ NIP . ." )" ENDOF
    ACT-TURNR  OF ." TURN-RIGHT (steps " R@ ACTION@ NIP . ." )" ENDOF
    ACT-FIRE   OF ." FIRE (power " R@ ACTION@ NIP . ." )" ENDOF
    ACT-SHIELD OF ." SHIELD (str " R@ ACTION@ NIP . ." )" ENDOF
    ACT-SCAN   OF ." SCAN"                            ENDOF
    ." UNKNOWN (" DUP . ." )"
  ENDCASE
  R> DROP ;

: DRAW-BOT-RADAR  ( bot# -- )
  >R
  3 22 AT-XY  ." Radar:"
  4 0 DO
    5 I 23 + AT-XY
    R@ OBS-ADDR OB.RADAR + I 2* +
    DUP C@ DUP 255 = IF
      DROP ." —"
    ELSE
      ." dist=" . ."  hdg="
      1+ C@
      CASE
        0 OF ." N"  ENDOF  1 OF ." NE" ENDOF
        2 OF ." E"  ENDOF  3 OF ." SE" ENDOF
        4 OF ." S"  ENDOF  5 OF ." SW" ENDOF
        6 OF ." W"  ENDOF  7 OF ." NW" ENDOF
      ENDCASE
    THEN
    DROP   \ drop addr
  LOOP
  R> DROP ;

: DRAW-BOT-DETAIL  ( -- )
  CLS
  detail-bot @ DRAW-BOT-HEADER
  detail-bot @ DRAW-BOT-STATS
  detail-bot @ DRAW-BOT-OBS-HEX
  detail-bot @ DRAW-BOT-LAST-ACTION
  detail-bot @ DRAW-BOT-RADAR
  1 28 AT-XY  ." [A-D]=select bot  [ESC]=back to arena" ;

\ ------------------------------------------------------------
\ §3  Event Log Screen
\ ------------------------------------------------------------

: EVENT-TYPE-NAME  ( type -- )
  CASE
    EVT-ACTION     OF ." ACTION    " ENDOF
    EVT-DAMAGE     OF ." DAMAGE    " ENDOF
    EVT-KILL       OF ." KILL      " ENDOF
    EVT-SPAWN      OF ." SPAWN     " ENDOF
    EVT-PICKUP     OF ." PICKUP    " ENDOF
    EVT-TIMEOUT    OF ." TIMEOUT   " ENDOF
    EVT-COLLISION  OF ." COLLISION " ENDOF
    EVT-CHECKPOINT OF ." CHECKPOINT" ENDOF
    ." ???       "
  ENDCASE ;

: DRAW-LOG-ENTRY  ( idx row -- )
  >R
  LOG-ENTRY-ADDR >R
  1 R> AT-XY
  R@ W@ 5 .R  ."  "            \ tick
  R@ 2 + C@  [CHAR] A + EMIT  ."  "  \ bot
  R@ 3 + C@  EVENT-TYPE-NAME         \ type
  R@ 4 + @ 8 .R                      \ data
  R> DROP  R> DROP ;

: DRAW-EVENT-LOG  ( -- )
  CLS
  1 1 AT-XY  INVERSE  ." Event Log" NO-INVERSE
  1 2 AT-XY  ." Total events: " log-count @ .
  ."     Scroll: " log-scroll @ .
  1 3 AT-XY
  ."  Tick  Bot  Type        Data"
  1 4 AT-XY
  60 BOX-H
  \ Show 20 entries from scroll position
  20 0 DO
    log-scroll @ I +
    DUP log-count @ < IF
      DUP 512 MOD
      I 5 + DRAW-LOG-ENTRY
    ELSE DROP THEN
  LOOP
  1 26 AT-XY  ." [UP/DN]=scroll  [HOME]=top  [END]=bottom  [ESC]=back" ;

\ ------------------------------------------------------------
\ §4  System Status / Debug Screen
\ ------------------------------------------------------------

: DRAW-SYSTEM-STATUS  ( -- )
  CLS
  1 1 AT-XY  INVERSE  ." System Status" NO-INVERSE

  3 3 AT-XY   ." === Hardware ===" 
  3 4 AT-XY   ." Cores:    " NCORES .
  ." (Full: " N-FULL . ." + Micro: " NCORES N-FULL - . ." )"
  3 5 AT-XY   ." HBW:      "
  hbw-ok @ IF
    ." allocated"
  ELSE
    ." fallback (regular RAM)"
  THEN
  3 6 AT-XY   ." HBW Free: " HBW-FREE-BYTES .
  3 7 AT-XY   ." Micro-dispatch: "
  use-ucores @ IF ." enabled" ELSE ." disabled" THEN

  3 9 AT-XY   ." === Memory ===" 
  3 10 AT-XY  ." Heap free: " HEAP-FREE-BYTES . ." bytes"
  3 11 AT-XY  ." Grid:      " GRID-DATA . ." (" GRID-CELLS . ."  bytes)"
  3 12 AT-XY  ." Bot state: " BOTS-DATA . ." (" MAX-BOTS BOT-REC * . ."  bytes)"
  3 13 AT-XY  ." Obs bufs:  " OBS-DATA  . ." (" MAX-BOTS OBS-SIZE * . ."  bytes)"

  3 15 AT-XY  ." === Match State ===" 
  3 16 AT-XY  ." Running:   " match-running @ IF ." YES" ELSE ." NO" THEN
  3 17 AT-XY  ." Tick:      " match-tick @ . ." / " match-max-ticks @ .
  3 18 AT-XY  ." Alive:     " ALIVE-COUNT .
  3 19 AT-XY  ." Projs:     " PROJ-COUNT .
  3 20 AT-XY  ." Events:    " log-count @ .

  3 22 AT-XY  ." === PRNG State ===" 
  3 23 AT-XY  ." s[0]: " 0 PRNG-S@ .
  3 24 AT-XY  ." s[1]: " 1 PRNG-S@ .
  3 25 AT-XY  ." s[2]: " 2 PRNG-S@ .
  3 26 AT-XY  ." s[3]: " 3 PRNG-S@ .

  1 28 AT-XY  ." [ESC]=back" ;

\ ------------------------------------------------------------
\ §5  Screen Manager
\ ------------------------------------------------------------

: DRAW-CURRENT-SCREEN  ( -- )
  current-screen @
  CASE
    0 OF match-tick @ DRAW-ARENA ENDOF
    1 OF DRAW-BOT-DETAIL         ENDOF
    2 OF DRAW-EVENT-LOG          ENDOF
    3 OF DRAW-SYSTEM-STATUS      ENDOF
  ENDCASE ;

: SWITCH-SCREEN  ( n -- )
  DUP 0 >= OVER 3 <= AND IF
    current-screen !
    CLS
    DRAW-CURRENT-SCREEN
  ELSE DROP THEN ;

\ Process key input for TUI navigation
: TUI-KEY  ( key -- handled? )
  DUP [CHAR] 1 = IF  DROP  0 SWITCH-SCREEN  TRUE EXIT THEN
  DUP [CHAR] 2 = IF  DROP  1 SWITCH-SCREEN  TRUE EXIT THEN
  DUP [CHAR] 3 = IF  DROP  2 SWITCH-SCREEN  TRUE EXIT THEN
  DUP [CHAR] 4 = IF  DROP  3 SWITCH-SCREEN  TRUE EXIT THEN
  \ Bot detail shortcuts
  current-screen @ 1 = IF
    DUP [CHAR] A = OVER [CHAR] a = OR IF
      DROP  0 detail-bot !  DRAW-BOT-DETAIL  TRUE EXIT
    THEN
    DUP [CHAR] B = OVER [CHAR] b = OR IF
      DROP  1 detail-bot !  DRAW-BOT-DETAIL  TRUE EXIT
    THEN
    DUP [CHAR] C = OVER [CHAR] c = OR IF
      DROP  2 detail-bot !  DRAW-BOT-DETAIL  TRUE EXIT
    THEN
    DUP [CHAR] D = OVER [CHAR] d = OR IF
      DROP  3 detail-bot !  DRAW-BOT-DETAIL  TRUE EXIT
    THEN
  THEN
  \ Event log scrolling
  current-screen @ 2 = IF
    \ Up arrow (simplified: use 'k')
    DUP [CHAR] k = IF
      DROP  log-scroll @ 1- 0 MAX log-scroll !
      DRAW-EVENT-LOG  TRUE EXIT
    THEN
    \ Down arrow (simplified: use 'j')
    DUP [CHAR] j = IF
      DROP  log-scroll @ 1+
      log-count @ 20 - 0 MAX MIN  log-scroll !
      DRAW-EVENT-LOG  TRUE EXIT
    THEN
    \ Home
    DUP [CHAR] g = IF
      DROP  0 log-scroll !  DRAW-EVENT-LOG  TRUE EXIT
    THEN
    \ End
    DUP [CHAR] G = IF
      DROP  log-count @ 20 - 0 MAX log-scroll !
      DRAW-EVENT-LOG  TRUE EXIT
    THEN
  THEN
  \ ESC returns to arena
  DUP 27 = IF
    DROP  0 SWITCH-SCREEN  TRUE EXIT
  THEN
  DROP FALSE ;

\ ------------------------------------------------------------
\ §6  Status Bar (bottom of arena screen)
\ ------------------------------------------------------------

: DRAW-STATUS-BAR  ( -- )
  1 34 AT-XY  7 FG DIM
  ." [1]Arena [2]BotDetail [3]Log [4]System  [ESC]Quit"
  RESET-COLOR ;

\ Override arena's DRAW-ARENA to include status bar
: DRAW-ARENA-EXT  ( tick -- )
  current-screen @ 0= IF
    DRAW-ARENA
    DRAW-STATUS-BAR
  ELSE
    DROP
    DRAW-CURRENT-SCREEN
  THEN ;

CR ." TUI module loaded.  Screens: [1]Arena [2]Bot [3]Log [4]System" CR

