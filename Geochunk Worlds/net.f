\ ============================================================
\ Geochunk Worlds: MMO Networking Layer
\ ============================================================
\ TCP control server + UDP world state broadcaster.
\ Handles player connections, chunk exchange, and live state sync.
\
\ Requires world.f, provenance.f, govern.f to be loaded first.
\ Load via:  S" net.f" FSLOAD
\ Start:    GCW-NET-START
\ Stop:     GCW-NET-STOP
\ ============================================================

\ ------------------------------------------------------------
\ §1  Protocol Constants
\ ------------------------------------------------------------

0x4757  CONSTANT GW-MAGIC      \ "GW" little-endian
1       CONSTANT GW-VERSION
7770    CONSTANT GW-CTRL-PORT   \ TCP control
7771    CONSTANT GW-WORLD-PORT  \ UDP world state
8       CONSTANT GW-HDR-SIZE
16      CONSTANT GW-NAME-LEN
4096    CONSTANT MAX-UPLOAD-SZ

\ --- Client → Server message types ---
0x01 CONSTANT GM-HELLO
0x02 CONSTANT GM-PLAYER-REG
0x10 CONSTANT GM-CHUNK-UPLOAD
0x11 CONSTANT GM-CHUNK-DOWNLOAD
0x12 CONSTANT GM-CHUNK-LIST
0x13 CONSTANT GM-PUBLISH-REQ
0x14 CONSTANT GM-VALIDATE-REQ
0x15 CONSTANT GM-CHALLENGE
0x16 CONSTANT GM-TRANSFER
0x17 CONSTANT GM-DELEGATE
0x18 CONSTANT GM-REVOKE
0x19 CONSTANT GM-RECIPE-QUERY
0x20 CONSTANT GM-PLAYER-MOVE
0x30 CONSTANT GM-WORLD-STATUS
0x31 CONSTANT GM-LEADERBOARD
0x32 CONSTANT GM-LEDGER-QUERY
0x33 CONSTANT GM-CKPT-QUERY
0x0F CONSTANT GM-BYE

\ --- Server → Client message types ---
0x81 CONSTANT GM-WELCOME
0x82 CONSTANT GM-PLAYER-ACK
0x90 CONSTANT GM-CHUNK-DATA
0x91 CONSTANT GM-CHUNK-LIST-R
0x92 CONSTANT GM-VALID-RESULT
0x93 CONSTANT GM-PUBLISH-ACK
0x94 CONSTANT GM-CHALLENGE-R
0x95 CONSTANT GM-TRANSFER-ACK
0x96 CONSTANT GM-DELEGATE-ACK
0x97 CONSTANT GM-RECIPE-INFO
0xB0 CONSTANT GM-WORLD-STATUS-R
0xB1 CONSTANT GM-LEADERBOARD-R
0xB2 CONSTANT GM-LEDGER-R
0xB3 CONSTANT GM-CKPT-R
0xC0 CONSTANT GM-EVENT
0xFF CONSTANT GM-ERROR

\ --- UDP broadcast types ---
0xD0 CONSTANT GM-WORLD-STATE
0xD1 CONSTANT GM-CHUNK-UPDATE
0xD2 CONSTANT GM-PLAYER-EVENT
0xD3 CONSTANT GM-WORLD-EVENT

\ --- Error codes ---
0x01 CONSTANT GE-UNKNOWN-MSG
0x02 CONSTANT GE-BAD-VERSION
0x03 CONSTANT GE-PLAYER-FULL
0x04 CONSTANT GE-CHUNK-BIG
0x05 CONSTANT GE-REGION-404
0x06 CONSTANT GE-VALID-FAIL
0x07 CONSTANT GE-NO-CAP
0x08 CONSTANT GE-REGION-LOCKED
0x09 CONSTANT GE-SERVER-FULL
0x0A CONSTANT GE-CHALLENGE-CD
0x0B CONSTANT GE-BAD-RECIPE
0x0C CONSTANT GE-NO-ENERGY
0x0D CONSTANT GE-DUPLICATE
0x0E CONSTANT GE-TARGET-404
0x0F CONSTANT GE-CAP-EXPIRED

\ ------------------------------------------------------------
\ §2  Network Buffers & State
\ ------------------------------------------------------------

0 1 4104 BUFFER gcw-rxbuf      \ 8 hdr + 4096 payload max
0 1 4104 BUFFER gcw-txbuf      \ outgoing frame
0 1 1200 BUFFER gcw-udpbuf     \ UDP broadcast frame

\ Client table: 3 slots × 32 bytes each
\ +0 socket(8)  +8 name(16)  +24 player#(1)  +25 state(1)  +26 pad(6)
CREATE gcw-clients  96 ALLOT    \ 3 × 32

\ Client states
0 CONSTANT GCL-FREE
1 CONSTANT GCL-CONNECTED
2 CONSTANT GCL-PLAYING

\ World server name
CREATE gcw-world-name  16 ALLOT
S" GeochunkWorld" gcw-world-name SWAP CMOVE

VARIABLE gcw-running        0 gcw-running !
VARIABLE gcw-listener       0 gcw-listener !
VARIABLE gcw-seq            0 gcw-seq !
VARIABLE gcw-client-count   0 gcw-client-count !
VARIABLE gcw-uptime-start   0 gcw-uptime-start !

\ Spectator broadcast targets (up to 3 UDP endpoints)
CREATE gcw-udp-targets  30 ALLOT   \ 3 × 10 (ip[4] port[2] active[1] pad[3])
VARIABLE gcw-udp-count  0 gcw-udp-count !

\ ------------------------------------------------------------
\ §3  Wire Helpers
\ ------------------------------------------------------------

: GW-HDR-WRITE  ( type payload-len buf -- )
  >R
  R@ 6 + W!                   \ length
  gcw-seq @ R@ 4 + W!         \ seq
  GW-VERSION R@ 2 + C!        \ version
  R@ 3 + C!                   \ type
  GW-MAGIC R@ W!              \ magic
  1 gcw-seq +!
  R> DROP ;

: GW-HDR-VALID?  ( buf -- flag )
  DUP W@ GW-MAGIC = SWAP 2 + C@ GW-VERSION = AND ;

: GW-HDR-TYPE  ( buf -- type )  3 + C@ ;
: GW-HDR-LEN   ( buf -- len )   6 + W@ ;
: GW-PAYLOAD   ( buf -- addr )  GW-HDR-SIZE + ;

\ Send message via TCP
: GW-TCP-SEND  ( type payload-len fd -- )
  >R
  gcw-txbuf B.DATA GW-HDR-WRITE
  gcw-txbuf B.DATA  GW-HDR-SIZE OVER 6 + W@ +  R> FWRITE ;

\ Send error response
: GW-SEND-ERROR  ( error-code fd -- )
  >R >R
  R@ gcw-txbuf B.DATA GW-PAYLOAD C!
  gcw-txbuf B.DATA GW-PAYLOAD 1+ 64 ERASE
  GM-ERROR 65 R> DROP gcw-txbuf B.DATA GW-HDR-WRITE
  gcw-txbuf B.DATA GW-HDR-SIZE 65 + R> FWRITE ;

\ ------------------------------------------------------------
\ §4  Client Management
\ ------------------------------------------------------------

: GCL-ADDR  ( idx -- addr )  32 * gcw-clients + ;

: GCL-SOCKET@  ( idx -- sd )     GCL-ADDR @ ;
: GCL-STATE@   ( idx -- state )  GCL-ADDR 25 + C@ ;
: GCL-PLAYER@  ( idx -- p# )    GCL-ADDR 24 + C@ ;

: GCL-SOCKET!  ( sd idx -- )    GCL-ADDR ! ;
: GCL-STATE!   ( state idx -- ) GCL-ADDR 25 + C! ;
: GCL-PLAYER!  ( p# idx -- )   GCL-ADDR 24 + C! ;

: GCL-INIT  ( -- )
  gcw-clients 96 ERASE
  0 gcw-client-count ! ;

: GCL-FIND-FREE  ( -- idx | -1 )
  MAX-PLAYERS 0 DO
    I GCL-STATE@ GCL-FREE = IF I UNLOOP EXIT THEN
  LOOP
  -1 ;

: GCL-FIND-SD  ( sd -- idx | -1 )
  MAX-PLAYERS 0 DO
    I GCL-STATE@ GCL-FREE <> IF
      I GCL-SOCKET@ OVER = IF DROP I UNLOOP EXIT THEN
    THEN
  LOOP
  DROP -1 ;

\ ------------------------------------------------------------
\ §5  Message Handlers
\ ------------------------------------------------------------

: HANDLE-HELLO  ( rxbuf fd -- )
  >R >R
  \ Send WELCOME: world_name[16] version[2] world_tick[4] players[1] chunks[2]
  gcw-txbuf B.DATA GW-PAYLOAD >R
  gcw-world-name R@ 16 CMOVE
  GW-VERSION R@ 16 + W!
  world-tick @ R@ 18 + !
  active-players @ R@ 22 + C!
  MAP-COUNT R@ 23 + W!
  R> DROP
  GM-WELCOME 25 R> DROP R> FWRITE
  \ Actually send via helper
  ;

: HANDLE-PLAYER-REG  ( rxbuf fd client-idx -- )
  >R >R >R
  \ Spawn a player
  PLAYER-SPAWN DUP -1 = IF
    DROP GE-PLAYER-FULL R> DROP R> GW-SEND-ERROR
    R> DROP EXIT
  THEN
  DUP R> GCL-PLAYER!
  GCL-PLAYING R> GCL-STATE!
  \ Send PLAYER-ACK
  gcw-txbuf B.DATA GW-PAYLOAD >R
  DUP PL-ID@ R@ 8 CMOVE
  0 R@ 8 + C!              \ status = ok
  R> DROP
  GM-PLAYER-ACK 9 R> FWRITE
  DROP ;

: HANDLE-WORLD-STATUS  ( fd -- )
  gcw-txbuf B.DATA GW-PAYLOAD >R
  CYCLES gcw-uptime-start @ -  R@ !        \ uptime
  world-tick @ R@ 4 + !                     \ world_tick
  MAP-COUNT R@ 8 + W!                       \ chunks
  active-players @ R@ 10 + C!               \ players
  HEAP-FREE-BYTES R@ 11 + !                 \ heap_free
  R> DROP
  GM-WORLD-STATUS-R 15 SWAP FWRITE
  DROP ;

: HANDLE-CHUNK-LIST  ( rxbuf fd -- )
  >R >R
  \ Parse: center_x[2] center_y[2] radius[1]
  R@ GW-PAYLOAD >R
  R@ W@ R@ 2 + W@ R@ 4 + C@   \ cx cy radius
  R> DROP
  \ Build response: count + entries
  gcw-txbuf B.DATA GW-PAYLOAD >R
  0 R@ C!                      \ count starts at 0
  R@ 1+ >R                    \ entry pointer
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF
      I MAP-RX@  4 PICK -  ABS  3 PICK <= IF
        I MAP-RY@  3 PICK -  ABS  2 PICK <= IF
          \ In range — add entry
          I MAP-RX@ R@ W!
          I MAP-RY@ R@ 2 + W!
          I MAP-FLAGS@ R@ 4 + C!
          I CM-CONN@ R@ 5 + C!
          I CM-VALUE@ R@ 6 + W!
          8 R> + >R
          gcw-txbuf B.DATA GW-PAYLOAD C@ 1+
          gcw-txbuf B.DATA GW-PAYLOAD C!
        THEN
      THEN
    THEN
  LOOP
  R> DROP R> DROP
  2DROP DROP    \ cx cy radius
  gcw-txbuf B.DATA GW-PAYLOAD C@ 8 * 1+   \ total payload size
  GM-CHUNK-LIST-R SWAP R> FWRITE
  DROP ;

: HANDLE-CHUNK-DOWNLOAD  ( rxbuf fd -- )
  >R >R
  R@ GW-PAYLOAD >R
  R@ W@ R@ 2 + W@   \ rx ry
  R> DROP
  2DUP MAP-LOOKUP -1 = IF
    2DROP GE-REGION-404 R> DROP R> GW-SEND-ERROR EXIT
  THEN
  DROP
  \ Load chunk into cache
  CACHE-GET >R
  \ Send chunk data
  gcw-txbuf B.DATA GW-PAYLOAD >R
  2 PICK R@ W!               \ rx
  1 PICK R@ 2 + W!           \ ry
  \ Copy header
  R> DROP R@ CHUNK-HDR
  gcw-txbuf B.DATA GW-PAYLOAD 4 + CHUNK-HDR-SZ CMOVE
  \ Copy geometry
  R@ CHUNK-GEO
  gcw-txbuf B.DATA GW-PAYLOAD 4 + CHUNK-HDR-SZ + CHUNK-GEO-SZ CMOVE
  \ Copy boundary
  R@ CHUNK-BND
  gcw-txbuf B.DATA GW-PAYLOAD 4 + CHUNK-HDR-SZ + CHUNK-GEO-SZ + CHUNK-BND-SZ CMOVE
  R> DROP
  4 CHUNK-HDR-SZ + CHUNK-GEO-SZ + CHUNK-BND-SZ +
  GM-CHUNK-DATA SWAP R> DROP R> FWRITE
  2DROP ;

\ ------------------------------------------------------------
\ §6  UDP Broadcast
\ ------------------------------------------------------------

\ Broadcast world state to all registered UDP targets
: GW-BROADCAST  ( -- )
  gcw-udp-count @ 0= IF EXIT THEN
  \ Build WORLD-STATE datagram
  gcw-udpbuf B.DATA >R
  GM-WORLD-STATE GW-HDR-SIZE active-players @ 8 * 5 +
  R@ GW-HDR-WRITE
  world-tick @  R@ GW-PAYLOAD !
  active-players @ R@ GW-PAYLOAD 4 + C!
  \ Pack player positions
  R@ GW-PAYLOAD 5 + >R
  MAX-PLAYERS 0 DO
    I PL-HEALTH@ 0> IF
      I PL-ID@ W@  R@ W!            \ player_id (truncated)
      I PL-RX@     R@ 2 + W!
      I PL-RY@     R@ 4 + W!
      I PL-LX@     R@ 6 + C!
      I PL-LY@     R@ 7 + C!
      8 R> + >R
    THEN
  LOOP
  R> DROP R> DROP
  \ Send to each target
  gcw-udp-count @ 0 DO
    gcw-udp-targets I 10 * + >R
    R@ 6 + C@ IF    \ active
      R@ @          \ ip
      R@ 4 + W@     \ port
      GW-WORLD-PORT \ src port
      gcw-udpbuf B.DATA
      GW-HDR-SIZE active-players @ 8 * 5 + +
      UDP-SEND
    THEN
    R> DROP
  LOOP ;

\ Broadcast chunk update event
: GW-BROADCAST-CHUNK-UPDATE  ( rx ry update-type -- )
  gcw-udpbuf B.DATA >R
  GM-CHUNK-UPDATE 11 R@ GW-HDR-WRITE
  world-tick @ R@ GW-PAYLOAD !
  ROT R@ GW-PAYLOAD 4 + W!    \ rx
  SWAP R@ GW-PAYLOAD 6 + W!   \ ry
  R@ GW-PAYLOAD 8 + C!         \ update_type
  R> DROP
  gcw-udp-count @ 0 DO
    gcw-udp-targets I 10 * + >R
    R@ 6 + C@ IF
      R@ @ R@ 4 + W@ GW-WORLD-PORT
      gcw-udpbuf B.DATA  GW-HDR-SIZE 11 +  UDP-SEND
    THEN
    R> DROP
  LOOP ;

\ ------------------------------------------------------------
\ §7  Server Main Loop
\ ------------------------------------------------------------

: GCW-NET-INIT  ( -- )
  GCL-INIT
  gcw-udp-targets 30 ERASE
  0 gcw-udp-count !
  0 gcw-seq !
  CYCLES gcw-uptime-start ! ;

: GCW-NET-START  ( -- )
  GCW-NET-INIT
  \ Open TCP listener
  0 SOCKET  gcw-listener !    \ SOCK_STREAM
  gcw-listener @ GW-CTRL-PORT BIND
  gcw-listener @ 3 LISTEN
  1 gcw-running !
  CR ." GCW network server started on port " GW-CTRL-PORT . CR ;

: GCW-NET-STOP  ( -- )
  0 gcw-running !
  \ Close all client connections
  MAX-PLAYERS 0 DO
    I GCL-STATE@ GCL-FREE <> IF
      I GCL-SOCKET@ CLOSE
      GCL-FREE I GCL-STATE!
    THEN
  LOOP
  gcw-listener @ CLOSE
  CR ." GCW network server stopped." CR ;

\ Accept new connections
: GCW-NET-ACCEPT  ( -- )
  gcw-client-count @ MAX-PLAYERS >= IF EXIT THEN
  gcw-listener @ DUP SOCKET-READY? IF
    ACCEPT DUP 0= IF DROP EXIT THEN
    GCL-FIND-FREE DUP -1 = IF
      DROP CLOSE EXIT    \ no free slot
    THEN
    >R
    R@ GCL-SOCKET!
    GCL-CONNECTED R@ GCL-STATE!
    1 gcw-client-count +!
    R> DROP
  ELSE
    DROP
  THEN ;

\ Process one incoming message from a client
: GCW-PROCESS-MSG  ( client-idx -- )
  >R
  R@ GCL-SOCKET@
  gcw-rxbuf B.DATA GW-HDR-SIZE OVER FREAD
  GW-HDR-SIZE < IF
    \ Disconnected
    R@ GCL-PLAYER@ PLAYER-REMOVE
    GCL-FREE R@ GCL-STATE!
    -1 gcw-client-count +!
    R> DROP EXIT
  THEN
  gcw-rxbuf B.DATA GW-HDR-VALID? 0= IF
    GE-BAD-VERSION R@ GCL-SOCKET@ GW-SEND-ERROR
    R> DROP EXIT
  THEN
  \ Read payload
  gcw-rxbuf B.DATA GW-HDR-LEN DUP 0> IF
    R@ GCL-SOCKET@
    gcw-rxbuf B.DATA GW-PAYLOAD ROT FREAD DROP
  ELSE DROP THEN
  \ Dispatch by message type
  gcw-rxbuf B.DATA GW-HDR-TYPE CASE
    GM-HELLO          OF gcw-rxbuf B.DATA R@ GCL-SOCKET@ HANDLE-HELLO ENDOF
    GM-PLAYER-REG     OF gcw-rxbuf B.DATA R@ GCL-SOCKET@ R@ HANDLE-PLAYER-REG ENDOF
    GM-WORLD-STATUS   OF R@ GCL-SOCKET@ HANDLE-WORLD-STATUS ENDOF
    GM-CHUNK-LIST     OF gcw-rxbuf B.DATA R@ GCL-SOCKET@ HANDLE-CHUNK-LIST ENDOF
    GM-CHUNK-DOWNLOAD OF gcw-rxbuf B.DATA R@ GCL-SOCKET@ HANDLE-CHUNK-DOWNLOAD ENDOF
    GM-BYE            OF
      R@ GCL-PLAYER@ PLAYER-REMOVE
      R@ GCL-SOCKET@ CLOSE
      GCL-FREE R@ GCL-STATE!
      -1 gcw-client-count +!
    ENDOF
    \ Unknown message type
    GE-UNKNOWN-MSG R@ GCL-SOCKET@ GW-SEND-ERROR
  ENDCASE
  R> DROP ;

\ Poll all clients for incoming data
: GCW-NET-POLL  ( -- )
  gcw-running @ 0= IF EXIT THEN
  GCW-NET-ACCEPT
  MAX-PLAYERS 0 DO
    I GCL-STATE@ GCL-FREE <> IF
      I GCL-SOCKET@ SOCKET-READY? IF
        I GCW-PROCESS-MSG
      THEN
    THEN
  LOOP
  \ Periodic UDP broadcast (every 4 ticks)
  world-tick @ 3 AND 0= IF GW-BROADCAST THEN ;

\ ============================================================
\ End of net.f
\ ============================================================
