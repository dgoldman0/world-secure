\ ============================================================
\ World-Secure: Network Server
\ ============================================================
\ TCP control server + UDP spectator broadcaster.
\ Requires arena.f to be loaded first.
\
\ Load via:  S" net.f" FSLOAD
\ Start:    NET-START
\ Stop:     NET-STOP
\ ============================================================

\ ------------------------------------------------------------
\ §1  Protocol Constants
\ ------------------------------------------------------------

0x5753  CONSTANT WS-MAGIC      \ "WS" little-endian
1       CONSTANT WS-VERSION
7764    CONSTANT CTRL-PORT      \ TCP control
7765    CONSTANT SPEC-PORT      \ UDP spectator
4096    CONSTANT MAX-BOT-CODE   \ max bot upload bytes
8       CONSTANT MAX-NET-BOTS   \ max bots in registry
3       CONSTANT MAX-CLIENTS    \ 4 TCB slots - 1 listener
8       CONSTANT WS-HDR-SIZE   \ header size
16      CONSTANT NAME-LEN      \ name field width

\ Message types — client → server
0x01 CONSTANT MSG-HELLO
0x02 CONSTANT MSG-BOT-SUBMIT
0x03 CONSTANT MSG-BOT-LIST
0x04 CONSTANT MSG-MATCH-REQ
0x05 CONSTANT MSG-SPECTATE
0x06 CONSTANT MSG-STATUS
0x07 CONSTANT MSG-LEADERBOARD
0x08 CONSTANT MSG-RECEIPT
0x09 CONSTANT MSG-CHALLENGE
0x0F CONSTANT MSG-BYE

\ Message types — server → client
0x81 CONSTANT MSG-WELCOME
0x82 CONSTANT MSG-BOT-ACK
0x83 CONSTANT MSG-BOT-LIST-R
0x84 CONSTANT MSG-MATCH-START
0x85 CONSTANT MSG-MATCH-RESULT
0x86 CONSTANT MSG-SPEC-ACK
0x87 CONSTANT MSG-STATUS-R
0x88 CONSTANT MSG-LB-R
0x89 CONSTANT MSG-RECEIPT-R
0x8A CONSTANT MSG-CHALLENGE-R
0xFF CONSTANT MSG-ERROR

\ UDP spectator message types
0xC0 CONSTANT MSG-TICK-STATE
0xC1 CONSTANT MSG-TICK-COMPACT
0xC2 CONSTANT MSG-EVENT
0xC3 CONSTANT MSG-MATCH-END

\ Error codes
0x01 CONSTANT ERR-UNKNOWN-MSG
0x02 CONSTANT ERR-BAD-VERSION
0x03 CONSTANT ERR-BOT-FULL
0x04 CONSTANT ERR-BOT-TOO-BIG
0x05 CONSTANT ERR-BOT-NOT-FOUND
0x06 CONSTANT ERR-MATCH-ACTIVE
0x07 CONSTANT ERR-BAD-BOT-ID
0x08 CONSTANT ERR-NO-MATCH
0x09 CONSTANT ERR-SERVER-FULL
0x0A CONSTANT ERR-CHALLENGE-REJ
0x0B CONSTANT ERR-PARSE

\ ------------------------------------------------------------
\ §2  Network Buffers & State
\ ------------------------------------------------------------

\ Send/receive scratch buffers (tile-aligned)
0 1 4104 BUFFER net-rxbuf       \ 8 hdr + 4096 payload max
0 1 4104 BUFFER net-txbuf       \ outgoing frame
0 1 1120 BUFFER spec-txbuf      \ UDP spectator frame

\ Client table: 3 slots × 32 bytes each
\ +0  socket(8)  +8 name(16)  +24 state(1)  +25 flags(1)  +26 pad(6)
CREATE client-table  96 ALLOT   \ 3 × 32

\ Client states
0 CONSTANT CL-FREE
1 CONSTANT CL-CONNECTED
2 CONSTANT CL-SPECTATING

\ Bot registry: 8 slots × 64 bytes each
\ +0  id(1)  +1 name(16)  +17 status(1)  +18 hash(32)  +50 xt(8)  +58 pad(6)
CREATE bot-registry  512 ALLOT  \ 8 × 64

VARIABLE net-running           \ server loop flag
VARIABLE net-listener          \ listener socket descriptor
VARIABLE net-seq               \ outgoing sequence counter
VARIABLE client-count          \ active clients
VARIABLE spec-enabled          \ spectator broadcast flag
CREATE   match-id  16 ALLOT    \ current match ID (16 bytes for 2× 8-byte stores)
VARIABLE bot-count             \ registered bots
VARIABLE uptime-start          \ CYCLES at server start
VARIABLE matches-run           \ total matches completed

\ Spectator subscribers (store client IP for UDP target)
\ Up to 3 spectators, each 6 bytes: ip(4) + port(2)
CREATE spec-subs  18 ALLOT
VARIABLE spec-count

\ ------------------------------------------------------------
\ §3  Header Helpers
\ ------------------------------------------------------------

: WS-HDR!  ( type payload-len buf -- )
  >R
  WS-MAGIC   R@ W!              \ +0: magic
  WS-VERSION R@ 2 + C!          \ +2: version
  SWAP       R@ 3 + C!          \ +3: type
  net-seq @ DUP R@ 4 + W!       \ +4: seq
  1+ net-seq !
  R> 6 + W!                     \ +6: length
;

: WS-HDR-TYPE@  ( buf -- type )  3 + C@ ;
: WS-HDR-LEN@   ( buf -- len )   6 + W@ ;
: WS-HDR-MAGIC@ ( buf -- magic ) W@ ;
: WS-HDR-VER@   ( buf -- ver )   2 + C@ ;
: WS-HDR-SEQ@   ( buf -- seq )   4 + W@ ;

: WS-VALID?  ( buf -- flag )
  DUP WS-HDR-MAGIC@ WS-MAGIC = SWAP
  WS-HDR-VER@   WS-VERSION =  AND ;

\ Get payload pointer from buffer
: WS-PAYLOAD  ( buf -- addr )  WS-HDR-SIZE + ;

\ ------------------------------------------------------------
\ §4  Client Table
\ ------------------------------------------------------------

: CL-ADDR  ( idx -- addr )  5 LSHIFT client-table + ;
: CL-SD@   ( idx -- sd )    CL-ADDR @ ;
: CL-SD!   ( sd idx -- )    CL-ADDR ! ;
: CL-NAME  ( idx -- addr )  CL-ADDR 8 + ;
: CL-STATE@ ( idx -- st )   CL-ADDR 24 + C@ ;
: CL-STATE! ( st idx -- )   CL-ADDR 24 + C! ;

: CL-FIND-FREE  ( -- idx | -1 )
  MAX-CLIENTS 0 DO
    I CL-STATE@ CL-FREE = IF  I  UNLOOP EXIT  THEN
  LOOP  -1 ;

: CL-FIND-SD  ( sd -- idx | -1 )
  MAX-CLIENTS 0 DO
    I CL-STATE@ CL-FREE <> IF
      I CL-SD@ OVER = IF  DROP I  UNLOOP EXIT  THEN
    THEN
  LOOP  DROP -1 ;

: CL-DISCONNECT  ( idx -- )
  DUP CL-SD@ CLOSE
  CL-FREE SWAP CL-STATE!
  -1 client-count +! ;

: CL-CLEAR-ALL  ( -- )
  client-table 96 ERASE
  0 client-count ! ;

\ ------------------------------------------------------------
\ §5  Bot Registry
\ ------------------------------------------------------------

: BOT-REG-ADDR  ( idx -- addr )  6 LSHIFT bot-registry + ;
: BOT-REG-ID@   ( idx -- id )    BOT-REG-ADDR C@ ;
: BOT-REG-NAME  ( idx -- addr )  BOT-REG-ADDR 1 + ;
: BOT-REG-STAT@ ( idx -- st )    BOT-REG-ADDR 17 + C@ ;
: BOT-REG-HASH  ( idx -- addr )  BOT-REG-ADDR 18 + ;
: BOT-REG-XT@   ( idx -- xt )    BOT-REG-ADDR 50 + @ ;
: BOT-REG-XT!   ( xt idx -- )    BOT-REG-ADDR 50 + ! ;

: BOT-REG-INIT  ( -- )
  bot-registry 512 ERASE
  0 bot-count ! ;

: BOT-FIND-FREE  ( -- idx | -1 )
  MAX-NET-BOTS 0 DO
    I BOT-REG-ADDR C@ 0= IF  I  UNLOOP EXIT  THEN
  LOOP  -1 ;

\ Register a bot: store name, hash code, assign ID
: BOT-REGISTER  ( name-addr code-addr code-len -- bot-id | -1 )
  BOT-FIND-FREE DUP -1 = IF
    2DROP DROP -1 EXIT
  THEN
  >R
  \ Hash the code
  2DUP R@ BOT-REG-HASH SHA3
  \ Copy name (16 bytes)
  ROT R@ BOT-REG-NAME NAME-LEN CMOVE
  \ Set ID = slot + 1
  DROP                           \ drop code-len
  R@ 1+  R@ BOT-REG-ADDR C!     \ ID
  1 R@ BOT-REG-ADDR 17 + C!     \ status = active
  1 bot-count +!
  R> 1+                          \ return bot-id (1-based)
;

\ ------------------------------------------------------------
\ §6  Send Helpers
\ ------------------------------------------------------------

\ Send a complete frame over TCP
: NET-SEND  ( sd type payload-addr payload-len -- )
  DUP >R                        \ save payload-len
  net-txbuf B.DATA >R            \ R: plen txbuf
  \ Build header
  2 PICK  3 PICK  R@ WS-HDR!    \ type, plen → header
  DROP                           \ drop type from original stack
  \ Copy payload after header
  SWAP  R@ WS-PAYLOAD  2 PICK CMOVE   \ copy payload
  \ Send: sd buf total-len
  R> R> WS-HDR-SIZE +  ROT -ROT  \ ( sd buf total )
  TCP-SEND
;

\ Send an error
: NET-SEND-ERROR  ( sd err-code message-addr message-len -- )
  \ Build error payload: code(1) + message(up to 64)
  net-txbuf B.DATA WS-PAYLOAD >R
  ROT R@ C!                     \ error code at +0
  64 MIN  R@ 1+ SWAP CMOVE     \ message at +1 (max 64)
  DROP                           \ drop original msg-addr
  \ Send
  MSG-ERROR  R> 65  NET-SEND    \ send 65-byte error payload (always fixed)
;

\ Send a zero-payload response
: NET-SEND-EMPTY  ( sd type -- )
  SWAP                           \ ( type sd )
  net-txbuf B.DATA >R
  OVER 0 R@ WS-HDR!             \ header with len=0
  R> WS-HDR-SIZE  ROT -ROT      \ ( sd buf 8 )
  TCP-SEND
  DROP                           \ drop type
;

\ ------------------------------------------------------------
\ §7  Message Handlers
\ ------------------------------------------------------------

\ --- HELLO → WELCOME ---
: HANDLE-HELLO  ( sd payload len -- )
  \ Payload: name[16] version[2]
  DROP                           \ ignore len
  \ Check version
  DUP 16 + W@ WS-VERSION <> IF
    DROP
    ERR-BAD-VERSION S" Bad protocol version" NET-SEND-ERROR
    EXIT
  THEN
  \ Find/assign client slot
  CL-FIND-FREE DUP -1 = IF
    DROP DROP
    ERR-SERVER-FULL S" Server full" NET-SEND-ERROR
    EXIT
  THEN
  >R
  \ Register client
  OVER R@ CL-SD!
  SWAP R@ CL-NAME NAME-LEN CMOVE
  CL-CONNECTED R@ CL-STATE!
  1 client-count +!
  \ Build WELCOME payload: name[16] version[2] max_bots[1] max_bot_size[2] max_clients[1]
  net-txbuf B.DATA WS-PAYLOAD >R
  S" World-Secure" R@ NAME-LEN CMOVE   \ server name
  WS-VERSION R@ 16 + W!
  MAX-NET-BOTS R@ 18 + C!
  MAX-BOT-CODE R@ 19 + W!
  MAX-CLIENTS  R@ 21 + C!
  \ Send WELCOME
  R> DROP  R> CL-SD@
  MSG-WELCOME  net-txbuf B.DATA WS-PAYLOAD  22  NET-SEND
;

\ --- BOT-SUBMIT → BOT-ACK ---
: HANDLE-BOT-SUBMIT  ( sd payload len -- )
  \ Payload: name[16] code_len[2] code[...]
  DROP                           \ ignore len (we use code_len)
  DUP 16 + W@ >R                \ R: code_len
  R@ MAX-BOT-CODE > IF
    R> DROP DROP
    ERR-BOT-TOO-BIG S" Bot code too large" NET-SEND-ERROR
    EXIT
  THEN
  \ Register bot
  DUP  DUP 18 +  R@  BOT-REGISTER   \ ( sd payload bot-id )
  DUP -1 = IF
    DROP R> DROP DROP
    ERR-BOT-FULL S" Bot registry full" NET-SEND-ERROR
    EXIT
  THEN
  \ Save bot code to MP64FS
  \ (In production: MKFILE + FWRITE.  For prototype, just register.)
  \ Build BOT-ACK: bot_id[1] code_hash[32] status[1]
  >R                             \ R: bot-id
  net-txbuf B.DATA WS-PAYLOAD >R
  R@ 1- BOT-REG-ADDR >R         \ R: reg-addr  (bot-id is 1-based)
  \ Wait — clean up the stack.
  \ We need: sd, bot-id, to build ACK
  R> R> R>                       \ ( sd reg-addr txpayload bot-id )
  3 PICK C!                      \ bot_id at +0
  SWAP                           \ ( sd reg-addr txpayload )
  SWAP 18 +                      \ ( sd txpayload hash-addr )
  OVER 1+ 32 CMOVE              \ copy hash to +1..+32
  0 OVER 33 + C!                 \ status=0 (ok)
  \ Send BOT-ACK
  DROP                           \ drop txpayload
  MSG-BOT-ACK  net-txbuf B.DATA WS-PAYLOAD  34  NET-SEND
;

\ --- STATUS → STATUS-RESP ---
: HANDLE-STATUS  ( sd payload len -- )
  2DROP                          \ ignore payload
  net-txbuf B.DATA WS-PAYLOAD >R
  \ uptime[4] matches_run[2] bots_loaded[1] clients[1] heap_free[4] match_active[1]
  CYCLES uptime-start @ -  R@ !         \ +0: uptime (cycles)
  matches-run @              R@ 4 + W!  \ +4: matches run
  bot-count @                R@ 6 + C!  \ +6: bots loaded
  client-count @             R@ 7 + C!  \ +7: clients
  HEAP-FREE-BYTES            R@ 8 + !   \ +8: heap free
  match-running @            R@ 12 + C! \ +12: match active?
  R> DROP
  MSG-STATUS-R  net-txbuf B.DATA WS-PAYLOAD  13  NET-SEND
;

\ --- LEADERBOARD → LEADERBOARD-RESP ---
: HANDLE-LEADERBOARD  ( sd payload len -- )
  2DROP
  net-txbuf B.DATA WS-PAYLOAD >R
  bot-count @ DUP R@ C!         \ count at +0
  R@ 1+ SWAP 0 DO              \ build entries
    \ Each entry: bot_id[1] name[8] wins[1] losses[1] draws[1]
    I BOT-REG-ADDR C@  OVER C!  1+            \ bot_id
    I BOT-REG-NAME OVER 8 CMOVE  8 +          \ name (first 8 chars)
    I LB-WINS@   OVER C!  1+                  \ wins
    I LB-LOSSES@ OVER C!  1+                  \ losses
    I LB-DRAWS@  OVER C!  1+                  \ draws
  LOOP
  DROP  R> DROP
  bot-count @ 12 *  1+          \ total payload size
  MSG-LB-R  net-txbuf B.DATA WS-PAYLOAD  ROT  NET-SEND
;

\ --- SPECTATE → SPECTATE-ACK + register subscriber ---
: HANDLE-SPECTATE  ( sd payload len -- )
  2DROP
  \ For now, spectate any current match
  match-running @ 0= IF
    ERR-NO-MATCH S" No match running" NET-SEND-ERROR
    EXIT
  THEN
  \ Register spectator
  \ (Simplified: we just broadcast to all — no per-client tracking in UDP)
  1 spec-enabled !
  \ Find the client slot
  DUP CL-FIND-SD DUP -1 <> IF
    CL-SPECTATING SWAP CL-STATE!
  ELSE DROP THEN
  \ Build SPECTATE-ACK: match_id[8] udp_port[2] grid_w[1] grid_h[1] num_bots[1]
  net-txbuf B.DATA WS-PAYLOAD >R
  match-id R@ 8 CMOVE           \ match_id
  SPEC-PORT R@ 8 + W!           \ udp_port
  GRID-W    R@ 10 + C!          \ grid_w
  GRID-H    R@ 11 + C!          \ grid_h
  num-bots @  R@ 12 + C!        \ num_bots
  R> DROP
  MSG-SPEC-ACK  net-txbuf B.DATA WS-PAYLOAD  13  NET-SEND
;

\ --- MATCH-REQUEST → MATCH-STARTED + run match + MATCH-RESULT ---
VARIABLE match-req-sd
: HANDLE-MATCH-REQ  ( sd payload len -- )
  DROP                           \ ignore len
  \ Payload: bot_ids[4] num_bots[1] max_ticks[2] flags[1]
  match-running @ IF
    DROP ERR-MATCH-ACTIVE S" Match already running" NET-SEND-ERROR
    EXIT
  THEN
  \ Save sd and parse request
  SWAP match-req-sd !            \ ( payload )
  DUP 4 + C@                    \ num_bots
  OVER 5 + W@                   \ max_ticks
  ROT DROP                       \ drop payload  ( num_bots max_ticks )
  \ Generate match ID
  RANDOM match-id !
  RANDOM match-id 4 + !
  \ Send MATCH-STARTED with seed commitment (before match runs)
  net-txbuf B.DATA WS-PAYLOAD >R
  match-id   R@ 8 CMOVE         \ +0: match_id
  seed-commit B.DATA  R@ 8 +  32 CMOVE   \ +8: seed commitment
  OVER R@ 40 + C!               \ +40: num_bots
  DUP  R@ 41 + W!               \ +41: max_ticks
  R> DROP
  match-req-sd @
  MSG-MATCH-START  net-txbuf B.DATA WS-PAYLOAD  43  NET-SEND
  \ Run the match  ( num_bots max_ticks )
  SWAP RUN-MATCH                 \ ( winner )
  1 matches-run +!
  \ Build MATCH-RESULT with seed reveal
  net-txbuf B.DATA WS-PAYLOAD >R
  match-id R@ 8 CMOVE           \ +0: match_id
  R@ 8 + C!                     \ +8: winner
  match-tick @ R@ 9 + W!        \ +9: ticks
  MAX-BOTS 0 DO
    I BOT-SCORE@  R@ 11 +  I 2* +  W!
  LOOP
  match-seed B.DATA  R@ 19 +  32 CMOVE   \ +19: seed reveal
  256 R@ 51 + W!                \ +51: receipt_len
  match-receipt B.DATA  R@ 53 +  256 CMOVE  \ +53: receipt
  R> DROP
  match-req-sd @
  MSG-MATCH-RESULT  net-txbuf B.DATA WS-PAYLOAD  309  NET-SEND
;

\ --- BYE → disconnect ---
: HANDLE-BYE  ( sd payload len -- )
  2DROP
  CL-FIND-SD DUP -1 <> IF
    CL-DISCONNECT
  ELSE DROP THEN ;

\ --- BOT-LIST → BOT-LIST-RESP ---
: HANDLE-BOT-LIST  ( sd payload len -- )
  2DROP                          \ ignore payload
  net-txbuf B.DATA WS-PAYLOAD >R
  bot-count @ R@ C!              \ +0: count
  0  >R                          \ R: entry-offset (after count byte)
  MAX-NET-BOTS 0 DO
    I BOT-REG-ADDR C@ 0<> IF
      I 1+  net-txbuf B.DATA WS-PAYLOAD 1+ R@ +  C!     \ bot_id
      I BOT-REG-NAME  net-txbuf B.DATA WS-PAYLOAD 2 + R@ + NAME-LEN CMOVE
      I BOT-REG-STAT@  net-txbuf B.DATA WS-PAYLOAD 18 + R@ +  C!
      I BOT-REG-HASH  net-txbuf B.DATA WS-PAYLOAD 19 + R@ + 8 CMOVE
      R> 27 + >R                 \ advance offset
    THEN
  LOOP
  R> 1+                          \ total payload = offset + 1 (count byte)
  R> DROP                        \ drop initial R (old WS-PAYLOAD ptr)
  MSG-BOT-LIST-R  net-txbuf B.DATA WS-PAYLOAD  ROT  NET-SEND
;

\ --- RECEIPT → RECEIPT-RESP ---
: HANDLE-RECEIPT  ( sd payload len -- )
  2DROP
  net-txbuf B.DATA WS-PAYLOAD >R
  match-id R@ 8 CMOVE           \ +0: match_id
  256 R@ 8 + W!                 \ +8: receipt_len
  match-receipt B.DATA  R@ 10 +  256 CMOVE  \ +10: receipt data
  R> DROP
  MSG-RECEIPT-R  net-txbuf B.DATA WS-PAYLOAD  266  NET-SEND
;

\ --- CHALLENGE → CHALLENGE-RESP ---
: HANDLE-CHALLENGE  ( sd payload len -- )
  DROP                           \ ignore len
  \ Payload: challenger_name[16] bot_id[1] opponent_bot_id[1]
  match-running @ IF
    DROP ERR-MATCH-ACTIVE S" Match already running" NET-SEND-ERROR
    EXIT
  THEN
  \ Accept challenge — build response
  RANDOM match-id !  RANDOM match-id 4 + !
  DROP                           \ drop payload
  net-txbuf B.DATA WS-PAYLOAD >R
  0 R@ C!                       \ +0: status=0 (accepted)
  match-id R@ 1+ 8 CMOVE        \ +1: match_id
  R> DROP
  MSG-CHALLENGE-R  net-txbuf B.DATA WS-PAYLOAD  9  NET-SEND
;

\ ------------------------------------------------------------
\ §8  Message Dispatcher
\ ------------------------------------------------------------

: DISPATCH-MSG  ( sd -- )
  DUP >R
  \ Receive header + payload into rxbuf
  net-rxbuf B.DATA  4104  R@ -ROT TCP-RECV   \ ( len )
  DUP WS-HDR-SIZE < IF
    DROP R> DROP EXIT            \ too short, ignore
  THEN
  DROP                           \ drop received len
  net-rxbuf B.DATA DUP WS-VALID? 0= IF
    DROP R> DROP EXIT            \ bad magic/version
  THEN
  DUP WS-HDR-TYPE@ >R           \ R: sd type
  DUP WS-PAYLOAD SWAP WS-HDR-LEN@   \ ( payload plen )
  R> CASE                        \ dispatch on type
    MSG-HELLO      OF  2 PICK HANDLE-HELLO       ENDOF
    MSG-BOT-SUBMIT OF  2 PICK HANDLE-BOT-SUBMIT  ENDOF
    MSG-BOT-LIST   OF  2 PICK HANDLE-BOT-LIST     ENDOF
    MSG-MATCH-REQ  OF  2 PICK HANDLE-MATCH-REQ   ENDOF
    MSG-SPECTATE   OF  2 PICK HANDLE-SPECTATE    ENDOF
    MSG-STATUS     OF  2 PICK HANDLE-STATUS      ENDOF
    MSG-LEADERBOARD OF 2 PICK HANDLE-LEADERBOARD ENDOF
    MSG-RECEIPT    OF  2 PICK HANDLE-RECEIPT      ENDOF
    MSG-CHALLENGE  OF  2 PICK HANDLE-CHALLENGE    ENDOF
    MSG-BYE        OF  2 PICK HANDLE-BYE         ENDOF
    \ Unknown message
    2DROP R@  ERR-UNKNOWN-MSG S" Unknown message type"  NET-SEND-ERROR
  ENDCASE
  2DROP                          \ clean stack
  R> DROP                        \ drop sd
;

\ ------------------------------------------------------------
\ §9  UDP Spectator Broadcaster
\ ------------------------------------------------------------

VARIABLE spec-udp-sd            \ UDP socket for broadcast

: SPEC-INIT  ( -- )
  17 SOCKET spec-udp-sd !       \ UDP socket (proto 17)
  spec-udp-sd @ SPEC-PORT BIND
  0 spec-count !
  spec-subs 18 ERASE ;

: SPEC-BROADCAST-TICK  ( -- )
  spec-enabled @ 0= IF EXIT THEN
  match-running @ 0= IF EXIT THEN
  \ Build TICK-STATE: match_id[8] tick[2] alive[1] grid[1024] bots[64]
  spec-txbuf B.DATA >R
  MSG-TICK-STATE  1099  R@ WS-HDR!   \ header
  R@ WS-PAYLOAD >R
  match-id R@ 8 CMOVE               \ +0: match_id
  match-tick @ R@ 8 + W!            \ +8: tick
  ALIVE-COUNT  R@ 10 + C!           \ +10: alive
  GRID-DATA  R@ 11 + 1024 CMOVE   \ +11: grid
  BOTS-DATA  R@ 1035 + 64 CMOVE   \ +1035: bot-state
  R> DROP
  \ Send to broadcast (255.255.255.255) on spec port
  \ Using UDP-SEND: ( dst-ip dst-port src-port buf len -- )
  0xFFFFFFFF                     \ broadcast IP
  SPEC-PORT SPEC-PORT           \ dst=src=7765
  R> 1107 WS-HDR-SIZE +         \ total frame size
  UDP-SEND
;

: SPEC-BROADCAST-EVENT  ( tick bot# type data -- )
  spec-enabled @ 0= IF 2DROP 2DROP EXIT THEN
  spec-txbuf B.DATA >R
  MSG-EVENT 16 R@ WS-HDR!       \ 16-byte payload
  R@ WS-PAYLOAD >R
  match-id R@ 8 CMOVE           \ +0: match_id
  3 PICK  R@ 8 + W!             \ +8: tick
  2 PICK  R@ 10 + C!            \ +10: bot_id
  OVER    R@ 11 + C!            \ +11: event_type
  R@ 12 + !                     \ +12: data
  R> DROP
  0xFFFFFFFF SPEC-PORT SPEC-PORT
  R> 24 UDP-SEND
  2DROP DROP                     \ clean remaining stack
;

: SPEC-BROADCAST-END  ( winner -- )
  spec-enabled @ 0= IF DROP EXIT THEN
  spec-txbuf B.DATA >R
  MSG-MATCH-END 19 R@ WS-HDR!
  R@ WS-PAYLOAD >R
  match-id R@ 8 CMOVE
  match-tick @ R@ 8 + W!
  SWAP R@ 10 + C!               \ winner
  MAX-BOTS 0 DO
    I BOT-SCORE@  R@ 11 +  I 2* +  W!
  LOOP
  R> DROP
  0xFFFFFFFF SPEC-PORT SPEC-PORT
  R> 27 UDP-SEND
;

\ ------------------------------------------------------------
\ §10  Server Main Loop
\ ------------------------------------------------------------

: NET-ACCEPT-CHECK  ( -- )
  \ Try to accept a new connection on the listener
  client-count @ MAX-CLIENTS >= IF EXIT THEN
  net-listener @ DUP SOCKET-READY? IF
    ACCEPT          \ ( sd' | 0 )
    DUP 0= IF DROP EXIT THEN
    \ New connection — don't register yet, wait for HELLO
    \ The dispatch loop will handle HELLO → client registration
    DISPATCH-MSG
  ELSE
    DROP
  THEN ;
;

: NET-POLL-CLIENTS  ( -- )
  \ Poll each connected client for incoming data
  MAX-CLIENTS 0 DO
    I CL-STATE@ CL-FREE <> IF
      I CL-SD@ DUP SOCKET-READY? IF
        DISPATCH-MSG
      ELSE
        DROP
      THEN
    THEN
  LOOP ;

: NET-SERVER-LOOP  ( -- )
  BEGIN
    NET-ACCEPT-CHECK
    NET-POLL-CLIENTS
    YIELD?                       \ cooperate with scheduler
    net-running @
  0= UNTIL ;

\ ------------------------------------------------------------
\ §11  Start / Stop
\ ------------------------------------------------------------

: NET-INIT  ( -- )
  CL-CLEAR-ALL
  BOT-REG-INIT
  0 net-seq !
  0 client-count !
  0 spec-enabled !
  0 matches-run !
  CYCLES uptime-start !
  match-id 8 ERASE ;

: NET-START  ( -- )
  NET-INIT
  SPEC-INIT
  \ Create TCP listener
  6 SOCKET net-listener !       \ TCP socket (proto 6)
  net-listener @ CTRL-PORT BIND
  net-listener @ LISTEN
  1 net-running !
  CR ." World-Secure server listening on TCP:" CTRL-PORT . CR
  ."   Spectator broadcast on UDP:" SPEC-PORT . CR
  ." Max clients: " MAX-CLIENTS . CR
  ." Max bots: " MAX-NET-BOTS . CR
  \ Run server as a background task
  ['] NET-SERVER-LOOP BG
;

: NET-STOP  ( -- )
  0 net-running !
  0 spec-enabled !
  \ Close all client connections
  MAX-CLIENTS 0 DO
    I CL-STATE@ CL-FREE <> IF  I CL-DISCONNECT  THEN
  LOOP
  \ Close listener and UDP socket
  net-listener @ CLOSE
  spec-udp-sd  @ CLOSE
  CR ." Server stopped." CR ;

: NET-STATUS  ( -- )
  CR ." === Network Status ===" CR
  ." Server: " net-running @ IF ." RUNNING" ELSE ." STOPPED" THEN CR
  ." Clients: " client-count @ . ." / " MAX-CLIENTS . CR
  ." Bots loaded: " bot-count @ . CR
  ." Matches run: " matches-run @ . CR
  ." Spectator: " spec-enabled @ IF ." ON" ELSE ." OFF" THEN CR
  MAX-CLIENTS 0 DO
    I CL-STATE@ CL-FREE <> IF
      ."   Client " I . ." : "
      I CL-NAME NAME-LEN TYPE
      I CL-STATE@ CL-SPECTATING = IF ."  [spectating]" THEN
      CR
    THEN
  LOOP ;

\ Help
: NET-HELP  ( -- )
  CR ." World-Secure Network Commands:" CR
  ."   NET-START     — Start TCP+UDP server" CR
  ."   NET-STOP      — Stop server" CR
  ."   NET-STATUS    — Show connections + stats" CR
  ."   NET-HELP      — This message" CR
  CR ." Protocol: TCP:" CTRL-PORT .
  ."  UDP:" SPEC-PORT . CR ;

\ ------------------------------------------------------------
\ §12  Hook into arena.f
\ ------------------------------------------------------------

\ Patch arena tick & match-end hooks
' SPEC-BROADCAST-TICK  tick-hook !
' SPEC-BROADCAST-END   match-end-hook !

CR ." Network module loaded.  Type NET-HELP for commands." CR
