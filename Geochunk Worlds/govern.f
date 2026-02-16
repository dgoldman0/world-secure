\ ============================================================
\ Geochunk Worlds: Capabilities, Governance & Economy
\ ============================================================
\ Signed capabilities for building/editing/delegation.
\ Region governance policies.  Interface-based value economy.
\
\ Requires world.f, provenance.f to be loaded first.
\ Load via:  S" govern.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Capability Store
\ ------------------------------------------------------------
\ Capabilities are unforgeable tokens (MAC-based) granting rights
\ over world regions.

\ Capability structure (32 bytes)
0  CONSTANT CP.TYPE          \ u8
1  CONSTANT CP.RX            \ i16 (0xFFFF = wildcard)
3  CONSTANT CP.RY            \ i16
5  CONSTANT CP.GRANTOR       \ 8 bytes
13 CONSTANT CP.GRANTEE       \ 8 bytes
21 CONSTANT CP.EXPIRY        \ u32 (0 = never)
25 CONSTANT CP.FLAGS         \ u8 (bit 0: transferable, bit 1: revocable)
26 CONSTANT CP.SIG           \ 6 bytes (truncated HMAC-SHA3)

32 CONSTANT CAP-SIZE
64 CONSTANT MAX-CAPS

CREATE cap-store  MAX-CAPS CAP-SIZE * ALLOT
VARIABLE cap-count  0 cap-count !

\ --- Capability accessors ---
: CAP-ADDR  ( idx -- addr )  CAP-SIZE * cap-store + ;

: CAP-TYPE@    ( idx -- type )   CAP-ADDR CP.TYPE + C@ ;
: CAP-RX@      ( idx -- rx )     CAP-ADDR CP.RX + W@ ;
: CAP-RY@      ( idx -- ry )     CAP-ADDR CP.RY + W@ ;
: CAP-GRANTOR@ ( idx -- addr )   CAP-ADDR CP.GRANTOR + ;
: CAP-GRANTEE@ ( idx -- addr )   CAP-ADDR CP.GRANTEE + ;
: CAP-EXPIRY@  ( idx -- tick )   CAP-ADDR CP.EXPIRY + @ ;
: CAP-FLAGS@   ( idx -- flags )  CAP-ADDR CP.FLAGS + C@ ;
: CAP-SIG@     ( idx -- addr )   CAP-ADDR CP.SIG + ;

: CAP-TYPE!    ( type idx -- )   CAP-ADDR CP.TYPE + C! ;
: CAP-RX!      ( rx idx -- )     CAP-ADDR CP.RX + W! ;
: CAP-RY!      ( ry idx -- )     CAP-ADDR CP.RY + W! ;
: CAP-EXPIRY!  ( tick idx -- )   CAP-ADDR CP.EXPIRY + ! ;
: CAP-FLAGS!   ( flags idx -- )  CAP-ADDR CP.FLAGS + C! ;

\ --- Capability operations ---

: CAP-INIT  ( -- )
  cap-store MAX-CAPS CAP-SIZE * ERASE
  0 cap-count ! ;

\ Find free capability slot
: CAP-ALLOC  ( -- idx | -1 )
  MAX-CAPS 0 DO
    I CAP-ADDR C@ 0= I CAP-ADDR 1+ C@ 0= AND IF
      \ Check if slot is empty (type=0 and rx=0)
      I CAP-ADDR CAP-SIZE 0 DO
        DUP I + C@ 0<> IF DROP -2 LEAVE THEN
      LOOP
      DUP -2 <> IF DROP I UNLOOP EXIT THEN
      DROP
    THEN
  LOOP
  -1 ;

\ Check if capability idx is still valid (not expired)
: CAP-VALID?  ( idx -- flag )
  DUP CAP-EXPIRY@ DUP 0= IF
    2DROP -1 EXIT        \ expiry=0 means never expires
  THEN
  world-tick @ <= NIP ;

\ Check if player has capability for a region
: HAS-CAP?  ( player-id-addr cap-type rx ry -- idx | -1 )
  >R >R >R >R
  cap-count @ 0 DO
    I CAP-VALID? IF
      I CAP-TYPE@ R@ 3 PICK = IF
        I CAP-RX@ DUP 0xFFFF = IF   \ wildcard
          DROP
        ELSE
          R@ 2 PICK <> IF 0 THEN
        THEN
        I CAP-RY@ DUP 0xFFFF = IF
          DROP
        ELSE
          R@ 1 PICK <> IF DROP 0 THEN
        THEN
        \ Check grantee matches player
        I CAP-GRANTEE@  5 PICK  8 VERIFY IF
          R> R> R> R> 2DROP 2DROP
          I UNLOOP EXIT
        THEN
      THEN
    THEN
  LOOP
  R> R> R> R> 2DROP 2DROP
  -1 ;

\ Sign a capability with HMAC-SHA3 (simplified: hash with secret)
CREATE cap-secret  8 ALLOT    \ shared secret for v1
: CAP-SIGN  ( idx -- )
  CAP-ADDR >R
  SHA3-INIT
  cap-secret 8 SHA3-UPDATE
  R@ 26 SHA3-UPDATE           \ hash fields before sig
  CREATE cap-sig-tmp 32 ALLOT
  cap-sig-tmp SHA3-FINAL
  \ Copy first 6 bytes as truncated sig
  cap-sig-tmp  R@ CP.SIG +  6 CMOVE
  R> DROP ;

\ Verify capability signature
: CAP-VERIFY-SIG  ( idx -- flag )
  CAP-ADDR >R
  SHA3-INIT
  cap-secret 8 SHA3-UPDATE
  R@ 26 SHA3-UPDATE
  CREATE cap-vfy-tmp 32 ALLOT
  cap-vfy-tmp SHA3-FINAL
  cap-vfy-tmp  R@ CP.SIG +  6  COMPARE 0=
  R> DROP ;

\ Create a new capability
: CAP-CREATE  ( type rx ry grantor-addr grantee-addr expiry flags -- idx | -1 )
  CAP-ALLOC DUP -1 = IF
    NIP NIP NIP NIP NIP NIP NIP EXIT
  THEN
  >R
  R@ CAP-FLAGS!
  R@ CAP-EXPIRY!
  R@ CAP-GRANTEE@ 8 CMOVE
  R@ CAP-GRANTOR@ 8 CMOVE
  R@ CAP-RY!
  R@ CAP-RX!
  R@ CAP-TYPE!
  R@ CAP-SIGN
  1 cap-count +!
  R> ;

\ Revoke a capability
: CAP-REVOKE  ( idx -- flag )
  DUP 0 MAX-CAPS WITHIN 0= IF DROP 0 EXIT THEN
  CAP-ADDR CAP-SIZE ERASE
  -1 cap-count +!
  -1 ;

\ Delegate: create a sub-capability from an existing one
: CAP-DELEGATE  ( parent-idx new-type grantee-addr expiry -- idx | -1 )
  >R >R >R >R
  R@ CAP-TYPE@ CAP-DELEGATE = R@ CAP-TYPE@ CAP-OWN = OR IF
    R@ CAP-RX@  R@ CAP-RY@
    R@ CAP-GRANTEE@    \ grantor = original grantee
    R> DROP R> R> R>    \ new-type grantee expiry
    >R SWAP >R SWAP >R
    R> R> R>
    1                   \ flags: transferable
    CAP-CREATE
  ELSE
    R> R> R> R> 2DROP 2DROP -1
  THEN ;

\ Print capability
: .CAP  ( idx -- )
  DUP CAP-ADDR >R
  ."   #" . ." : "
  R@ CP.TYPE + C@ CASE
    CAP-OWN      OF ." OWN"      ENDOF
    CAP-BUILD    OF ." BUILD"    ENDOF
    CAP-EDIT     OF ." EDIT"     ENDOF
    CAP-DELEGATE OF ." DELEGATE" ENDOF
    CAP-ADMIN    OF ." ADMIN"    ENDOF
    ." ???"
  ENDCASE
  ."  ("
  R@ CP.RX + W@ DUP 0xFFFF = IF DROP ." *" ELSE . THEN
  ." ,"
  R@ CP.RY + W@ DUP 0xFFFF = IF DROP ." *" ELSE . THEN
  ." ) "
  R@ CP.EXPIRY + @ DUP 0= IF DROP ." no-exp" ELSE ." exp=" . THEN
  R@ CP.FLAGS + C@ 1 AND IF ."  [xfer]" THEN
  CR
  R> DROP ;

: .CAPS  ( -- )
  CR ." Capabilities (" cap-count @ . ." ):" CR
  MAX-CAPS 0 DO
    I CAP-ADDR CAP-SIZE 0 DO
      DUP I + C@ 0<> IF DROP -1 LEAVE THEN
    LOOP
    DUP -1 = IF DROP I .CAP THEN
  LOOP ;

\ ------------------------------------------------------------
\ §2  Region Governance
\ ------------------------------------------------------------
\ Per-region configuration controlling who can build.

\ Region config (16 bytes)
0  CONSTANT RG.RX         \ i16
2  CONSTANT RG.RY         \ i16
4  CONSTANT RG.OWNER      \ 8 bytes
12 CONSTANT RG.POLICY     \ u8 (0=open, 1=permissioned, 2=locked)
13 CONSTANT RG.COST       \ u8 (build energy cost)
14 CONSTANT RG.RESERVED   \ 2 bytes

16 CONSTANT REGION-CFG-SZ
64 CONSTANT MAX-REGIONS

CREATE region-configs  MAX-REGIONS REGION-CFG-SZ * ALLOT
VARIABLE region-count  0 region-count !

: REGION-ADDR  ( idx -- addr )  REGION-CFG-SZ * region-configs + ;

: REGION-INIT  ( -- )
  region-configs MAX-REGIONS REGION-CFG-SZ * ERASE
  0 region-count ! ;

\ Find region config, or -1
: REGION-FIND  ( rx ry -- idx | -1 )
  region-count @ 0 DO
    OVER I REGION-ADDR RG.RX + W@ = IF
      DUP  I REGION-ADDR RG.RY + W@ = IF
        2DROP I UNLOOP EXIT
      THEN
    THEN
  LOOP
  2DROP -1 ;

\ Get region policy (default: open)
: REGION-POLICY  ( rx ry -- policy )
  REGION-FIND DUP -1 = IF
    DROP 0     \ open by default
  ELSE
    REGION-ADDR RG.POLICY + C@
  THEN ;

\ Get build cost for region (default: 50 energy)
: REGION-COST  ( rx ry -- cost )
  REGION-FIND DUP -1 = IF
    DROP 50
  ELSE
    REGION-ADDR RG.COST + C@
    DUP 0= IF DROP 50 THEN
  THEN ;

\ Create or update region config
: REGION-SET  ( rx ry owner-addr policy cost -- )
  >R >R >R
  2DUP REGION-FIND DUP -1 = IF
    DROP  \ not found — create new
    region-count @  MAX-REGIONS >= IF
      2DROP R> R> R> DROP DROP DROP EXIT
    THEN
    region-count @ REGION-ADDR >R
    OVER R@ RG.RX + W!
    DUP  R@ RG.RY + W!
    R> R> SWAP R> SWAP R>
    >R >R
    R@ REGION-ADDR RG.OWNER + 8 CMOVE
    R> R@ REGION-ADDR RG.POLICY + C!
    R> R@ REGION-ADDR RG.COST + C!
    1 region-count +!
    R> DROP
  ELSE
    >R
    2DROP   \ rx ry already stored
    R> R> R@ REGION-ADDR RG.OWNER + 8 CMOVE
    R> R@ REGION-ADDR RG.POLICY + C!
    R> R@ REGION-ADDR RG.COST + C!
    R> DROP
  THEN ;

\ Check if player can build in region
: CAN-BUILD?  ( player-id-addr rx ry -- flag )
  2DUP REGION-POLICY CASE
    0 OF  2DROP DROP -1 EXIT ENDOF    \ open: anyone can build
    1 OF                             \ permissioned: need capability
      ROT CAP-BUILD ROT ROT HAS-CAP? -1 <> EXIT
    ENDOF
    2 OF  2DROP DROP 0 EXIT ENDOF    \ locked: nobody
    DROP 2DROP DROP 0 EXIT
  ENDCASE ;

\ ------------------------------------------------------------
\ §3  Economy — Value Computation
\ ------------------------------------------------------------
\ Value accrues to chunks based on connectivity, usage,
\ efficiency, and adoption.

\ Per-chunk metrics (8 bytes) stored alongside map slots.
\ We reuse extended map data.  For prototype, use a parallel array.

CREATE chunk-metrics  MAP-SLOTS 8 * ALLOT
\ Per slot (8 bytes):
\   +0  connections   u8
\   +1  traversals    u16
\   +3  efficiency    u8
\   +4  adoptions     u16
\   +6  value_score   u16

0 CONSTANT CM.CONN
1 CONSTANT CM.TRAV
3 CONSTANT CM.EFF
4 CONSTANT CM.ADOPT
6 CONSTANT CM.VALUE

: CM-ADDR  ( map-idx -- addr )  8 * chunk-metrics + ;

: CM-CONN@   ( idx -- n )  CM-ADDR CM.CONN + C@ ;
: CM-TRAV@   ( idx -- n )  CM-ADDR CM.TRAV + W@ ;
: CM-EFF@    ( idx -- n )  CM-ADDR CM.EFF + C@ ;
: CM-ADOPT@  ( idx -- n )  CM-ADDR CM.ADOPT + W@ ;
: CM-VALUE@  ( idx -- n )  CM-ADDR CM.VALUE + W@ ;

: CM-CONN!   ( n idx -- )  CM-ADDR CM.CONN + C! ;
: CM-TRAV!   ( n idx -- )  CM-ADDR CM.TRAV + W! ;
: CM-EFF!    ( n idx -- )  CM-ADDR CM.EFF + C! ;
: CM-ADOPT!  ( n idx -- )  CM-ADDR CM.ADOPT + W! ;
: CM-VALUE!  ( n idx -- )  CM-ADDR CM.VALUE + W! ;

: ECON-INIT  ( -- )  chunk-metrics MAP-SLOTS 8 * ERASE ;

\ Count connections for a map slot (how many occupied neighbors)
: COUNT-CONNECTIONS  ( map-idx -- n )
  DUP MAP-FLAGS@ MSF-OCCUPIED AND 0= IF DROP 0 EXIT THEN
  >R 0
  R@ MAP-RX@ 1+  R@ MAP-RY@     MAP-LOOKUP -1 <> IF 1+ THEN
  R@ MAP-RX@ 1-  R@ MAP-RY@     MAP-LOOKUP -1 <> IF 1+ THEN
  R@ MAP-RX@     R@ MAP-RY@ 1+  MAP-LOOKUP -1 <> IF 1+ THEN
  R@ MAP-RX@     R@ MAP-RY@ 1-  MAP-LOOKUP -1 <> IF 1+ THEN
  R> DROP ;

\ Compute value score for a chunk
: COMPUTE-VALUE  ( map-idx -- value )
  >R
  R@ CM-CONN@  64 *                    \ connections × 64
  R@ CM-TRAV@  1000 MIN  4 /  +        \ min(traversals,1000)/4
  255 R@ CM-EFF@ -  2 /  +            \ (255 - efficiency) / 2
  R@ CM-ADOPT@  500 MIN  2 /  +       \ min(adoptions,500) / 2
  R> DROP ;

\ Update all chunk values (periodic)
: ECON-UPDATE  ( -- )
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF
      I COUNT-CONNECTIONS I CM-CONN!
      I COMPUTE-VALUE I CM-VALUE!
    THEN
  LOOP ;

\ Record a traversal (player entering a chunk)
: RECORD-TRAVERSAL  ( rx ry -- )
  MAP-LOOKUP DUP -1 = IF DROP EXIT THEN
  DUP CM-TRAV@ 1+  0xFFFF MIN  SWAP CM-TRAV! ;

\ Record recipe adoption (when same recipe used at another location)
: RECORD-ADOPTION  ( map-idx -- )
  DUP CM-ADOPT@ 1+  0xFFFF MIN  SWAP CM-ADOPT! ;

\ Record validation efficiency (budget usage)
: RECORD-EFFICIENCY  ( cycles map-idx -- )
  >R
  VALID-BUDGET 256 */   255 MIN   R> CM-EFF! ;

\ Get total world value
: WORLD-VALUE  ( -- total )
  0
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF
      I CM-VALUE@ +
    THEN
  LOOP ;

\ Print economy summary
: .ECONOMY  ( -- )
  CR ." === Economy ===" CR
  ."   Published chunks: " MAP-COUNT . CR
  ."   Total world value: " WORLD-VALUE . CR
  ."   Top chunks:" CR
  \ Find top 5 by value
  5 0 DO
    0 0    \ best-val best-idx
    MAP-SLOTS 0 DO
      I MAP-FLAGS@ MSF-OCCUPIED AND IF
        I CM-VALUE@ OVER > IF
          NIP NIP  I CM-VALUE@ I
        THEN
      THEN
    LOOP
    DUP 0= IF 2DROP LEAVE THEN
    SWAP
    ."     (" OVER MAP-RX@ . ." ," OVER MAP-RY@ . ." ) val=" . CR
    DROP
  LOOP ;

\ Print player scores
: .SCORES  ( -- )
  CR ." === Player Scores ===" CR
  MAX-PLAYERS 0 DO
    I PL-HEALTH@ 0> IF
      ."   Player " I . ." : " I PL-SCORE@ . CR
    THEN
  LOOP ;

\ ============================================================
\ End of govern.f
\ ============================================================
