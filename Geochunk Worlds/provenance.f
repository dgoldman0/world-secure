\ ============================================================
\ Geochunk Worlds: Provenance & Cryptographic Identity
\ ============================================================
\ Tamper-evident world history, chunk identity computation,
\ certificates, and checkpoint system.
\
\ Requires world.f to be loaded first.
\ Load via:  S" provenance.f" FSLOAD
\ ============================================================

\ ------------------------------------------------------------
\ §1  Ledger — Append-Only World History
\ ------------------------------------------------------------
\ Ring buffer of 128 × 32-byte entries with SHA-3 hash chain.
\ Every world mutation (publish, transfer, revoke) gets a ledger entry.

\ Ledger entry field offsets (32 bytes)
0  CONSTANT LE.TICK        \ u32 — world tick
4  CONSTANT LE.TYPE        \ u8  — entry type
5  CONSTANT LE.CHUNKID     \ 8 bytes (truncated)
13 CONSTANT LE.ACTOR       \ 8 bytes (capability hash)
21 CONSTANT LE.PREVHASH    \ 8 bytes (truncated)
29 CONSTANT LE.RESERVED    \ 3 bytes

VARIABLE ledger-head     0 ledger-head !   \ next write index
VARIABLE ledger-count    0 ledger-count !  \ total entries

\ Running hash chain
CREATE ledger-hash 32 ALLOT

: LEDGER-ENTRY-ADDR  ( idx -- addr )
  LEDGER-ENTRIES 1- AND
  LEDGER-ENTRY-SZ *
  world-ledger B.DATA + ;

: LEDGER-RESET  ( -- )
  world-ledger B.ZERO
  0 ledger-head !
  0 ledger-count !
  ledger-hash 32 ERASE ;

\ Append an entry to the ledger
: LEDGER-APPEND  ( type chunk-id-addr actor-addr -- )
  LEDGER-LOCK LOCK
  ledger-head @ LEDGER-ENTRY-ADDR >R
  \ Write tick
  world-tick @ R@ LE.TICK + !
  \ Write type
  R@ LE.TYPE + C!
  \ Write chunk ID (8 bytes)
  R@ LE.CHUNKID + 8 CMOVE
  \ Write actor capability hash (8 bytes)
  R@ LE.ACTOR + 8 CMOVE
  \ Write previous hash (truncated to 8 bytes)
  ledger-hash  R@ LE.PREVHASH +  8 CMOVE
  \ Clear reserved
  R@ LE.RESERVED + 3 ERASE
  \ Extend hash chain: hash_N = SHA-3(hash_{N-1} || entry_N)
  SHA3-INIT
  ledger-hash 32 SHA3-UPDATE
  R> LEDGER-ENTRY-SZ SHA3-UPDATE
  ledger-hash SHA3-FINAL
  \ Advance head
  1 ledger-head +!
  ledger-head @ LEDGER-ENTRIES = IF 0 ledger-head ! THEN
  1 ledger-count +!
  LEDGER-LOCK UNLOCK ;

\ Record a publish event
: LEDGER-PUBLISH  ( chunk-id-addr actor-addr -- )
  LET-PUBLISH -ROT LEDGER-APPEND ;

\ Record a transfer event
: LEDGER-TRANSFER  ( chunk-id-addr actor-addr -- )
  LET-TRANSFER -ROT LEDGER-APPEND ;

\ Record a revoke event
: LEDGER-REVOKE  ( chunk-id-addr actor-addr -- )
  LET-REVOKE -ROT LEDGER-APPEND ;

\ Record a checkpoint event (actor = world hash)
: LEDGER-CHECKPOINT  ( -- )
  LET-CHECKPOINT  world-hash B.DATA  world-hash B.DATA
  LEDGER-APPEND ;

\ Print ledger entry
: .LEDGER-ENTRY  ( idx -- )
  LEDGER-ENTRY-ADDR >R
  ."   Tick " R@ LE.TICK + @ 6 .R
  ."   Type " R@ LE.TYPE + C@ CASE
    LET-PUBLISH    OF ." PUB" ENDOF
    LET-TRANSFER   OF ." XFR" ENDOF
    LET-REVOKE     OF ." REV" ENDOF
    LET-CHECKPOINT OF ." CKP" ENDOF
    ." ???"
  ENDCASE
  ."   ChunkID " R@ LE.CHUNKID + 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL
  ."   Actor " R@ LE.ACTOR + 4 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL
  CR
  R> DROP ;

\ Print last N ledger entries
: .LEDGER  ( n -- )
  CR ." World Ledger (last " DUP . ." entries):" CR
  ledger-count @ OVER MIN >R
  R@ 0 DO
    ledger-head @ I 1+ - LEDGER-ENTRIES + LEDGER-ENTRIES MOD
    .LEDGER-ENTRY
  LOOP
  R> DROP ;

\ ------------------------------------------------------------
\ §2  Chunk Identity Computation
\ ------------------------------------------------------------
\ chunk_id = SHA-3(recipe_id || recipe_params || geometry)
\ This is content-addressed: changing any byte changes the ID.

CREATE computed-chunk-id  32 ALLOT

: COMPUTE-CHUNK-ID  ( slot# -- addr )
  >R
  SHA3-INIT
  R@ HDR-RECIPEID@  8           SHA3-UPDATE
  RCP-ADDR          64          SHA3-UPDATE
  R@ CHUNK-GEO      CHUNK-GEO-SZ SHA3-UPDATE
  computed-chunk-id SHA3-FINAL
  R> DROP
  computed-chunk-id ;

\ Verify chunk ID matches stored hash
: VERIFY-CHUNK-ID  ( slot# -- flag )
  DUP COMPUTE-CHUNK-ID
  SWAP HDR-CHUNKID@
  32 VERIFY ;

\ ------------------------------------------------------------
\ §3  Boundary Hash
\ ------------------------------------------------------------
\ boundary_hash = SHA-3(boundary contract)

CREATE computed-bnd-hash 32 ALLOT

: COMPUTE-BND-HASH  ( slot# -- addr )
  CHUNK-BND CHUNK-BND-SZ
  computed-bnd-hash SHA3
  computed-bnd-hash ;

\ ------------------------------------------------------------
\ §4  World State Root
\ ------------------------------------------------------------
\ Hash of all occupied map slots, for global state commitment.

CREATE world-state-root 32 ALLOT

: COMPUTE-WORLD-ROOT  ( -- addr )
  SHA3-INIT
  MAP-SLOTS 0 DO
    I MAP-FLAGS@ MSF-OCCUPIED AND IF
      I MAP-SLOT-ADDR MAP-SLOT-SZ SHA3-UPDATE
    THEN
  LOOP
  world-state-root SHA3-FINAL
  world-state-root ;

\ ------------------------------------------------------------
\ §5  Checkpoints
\ ------------------------------------------------------------
\ Periodic snapshot for fast verification / state recovery.
\
\ Checkpoint structure (128 bytes):
\   +0   world_tick     4 B
\   +4   map_hash       32 B — SHA-3 of world map
\   +36  ledger_hash    32 B — current ledger chain value
\   +68  chunk_count    2 B
\   +70  player_count   1 B
\   +71  econ_hash      32 B — economy state hash (simplified)
\   +103 crc            4 B  — CRC32 of loaded chunk data
\   +107 reserved       21 B

0  CONSTANT CK.TICK
4  CONSTANT CK.MAPHASH
36 CONSTANT CK.LEDGERHASH
68 CONSTANT CK.CHUNKCOUNT
70 CONSTANT CK.PLAYERCOUNT
71 CONSTANT CK.ECONHASH
103 CONSTANT CK.CRC
107 CONSTANT CK.RESERVED

VARIABLE last-ckpt-tick   0 last-ckpt-tick !

: CHECKPOINT  ( -- )
  ckpt-buf B.DATA >R
  R@ 128 ERASE
  \ Tick
  world-tick @  R@ CK.TICK + !
  \ Map hash
  COMPUTE-WORLD-ROOT  R@ CK.MAPHASH + 32 CMOVE
  \ Ledger hash
  ledger-hash  R@ CK.LEDGERHASH + 32 CMOVE
  \ Chunk count
  MAP-COUNT R@ CK.CHUNKCOUNT + W!
  \ Player count
  active-players @  R@ CK.PLAYERCOUNT + C!
  \ Economy hash (placeholder — hash of zero for now)
  R@ CK.ECONHASH + 32 ERASE
  \ CRC of loaded chunks
  CHUNKS-BASE MAX-LOADED CHUNK-TOTAL *  CRC32
  R@ CK.CRC + !
  \ Record checkpoint in ledger
  LEDGER-CHECKPOINT
  world-tick @ last-ckpt-tick !
  R> DROP ;

\ Check if checkpoint is due
: CHECKPOINT?  ( -- flag )
  world-tick @ last-ckpt-tick @ -
  CKPT-INTERVAL >= ;

\ Print checkpoint info
: .CHECKPOINT  ( -- )
  ckpt-buf B.DATA >R
  CR ." Checkpoint:" CR
  ."   Tick: "         R@ CK.TICK + @ . CR
  ."   Chunks: "       R@ CK.CHUNKCOUNT + W@ . CR
  ."   Players: "      R@ CK.PLAYERCOUNT + C@ . CR
  ."   Map hash: "     R@ CK.MAPHASH +  8 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL CR
  ."   Ledger hash: "  R@ CK.LEDGERHASH + 8 0 DO DUP I + C@ HEX 0 .R LOOP DROP DECIMAL CR
  ."   CRC: "          R@ CK.CRC + @ HEX . DECIMAL CR
  R> DROP ;

\ Save checkpoint to filesystem
: SAVE-CHECKPOINT  ( -- )
  ckpt-buf S" gcw-ckpt" SAVE-BUFFER ;

\ ------------------------------------------------------------
\ §6  Certificate Verification
\ ------------------------------------------------------------
\ Verify a chunk certificate's internal consistency.

: VERIFY-CERT  ( cert-addr -- flag )
  >R
  \ Recompute signature: SHA-3(cert fields before signature)
  SHA3-INIT
  R@ 93 SHA3-UPDATE          \ hash first 93 bytes
  CREATE vc-sig-tmp 32 ALLOT
  vc-sig-tmp SHA3-FINAL
  \ Compare with stored signature at offset 93
  R@ 93 +  vc-sig-tmp  32 VERIFY
  R> DROP ;

\ Verify chunk matches its certificate
: VERIFY-CHUNK-CERT  ( slot# -- flag )
  DUP CHUNK-CERT >R
  \ Check cert chunk_id matches computed chunk_id
  DUP COMPUTE-CHUNK-ID    \ computed
  R@ 1+                   \ cert's chunk_id
  32 VERIFY 0= IF
    DROP R> DROP 0 EXIT
  THEN
  \ Check cert signature
  R> VERIFY-CERT
  NIP ;

\ ------------------------------------------------------------
\ §7  Dispute / Challenge Replay
\ ------------------------------------------------------------
\ Deterministic replay: re-run recipe with original params,
\ re-validate, compare chunk_id.

VARIABLE challenge-in-progress  0 challenge-in-progress !

: CHALLENGE-CHUNK  ( slot# -- flag )
  challenge-in-progress @ IF DROP 0 EXIT THEN
  1 challenge-in-progress !
  >R
  \ Save existing chunk_id for comparison
  R@ HDR-CHUNKID@ >R    \ saved chunk_id addr on return stack
  \ Re-run recipe into compile workspace
  \ Copy recipe params from the chunk (assume stored in header vicinity)
  \ For now: use current recipe-params buffer (caller must set it up)
  \ Run recipe on a temporary slot (compile workspace)
  COMPILE-WS CHUNK-TOTAL ERASE
  \ ... in production this would dispatch to micro-core and compare
  \ For prototype: just re-validate the existing chunk
  R> DROP     \ drop saved chunk_id
  R@ VALIDATE-CHUNK
  0 challenge-in-progress !
  R> DROP ;

\ Print challenge result
: .CHALLENGE  ( flag -- )
  CR IF
    2 FG ." Challenge FAILED: chunk is valid." RESET-COLOR
  ELSE
    1 FG ." Challenge SUCCEEDED: chunk revoked!" RESET-COLOR
  THEN CR ;

\ ============================================================
\ End of provenance.f
\ ============================================================
