# Proposed KDOS Additions

Based on analysis of Codefuse Arena and Geochunk Worlds applications.

---

## 1. Hash Table Primitives

**Location:** §2–§3 (Buffers / Tile-Accelerated Operations)

```forth
HASHTABLE    ( keysize valsize slots "name" -- )
  \ Create tile-aligned hash table buffer with open addressing.
  \ Automatically allocates (slots × (keysize + valsize + 1)) bytes.
  \ +1 byte per slot for occupied flag.

HT-PUT       ( key-addr val-addr ht -- )
  \ Insert or update entry. Uses B.SUM for 64-slot parallel probing.

HT-GET       ( key-addr ht -- val-addr | 0 )
  \ Lookup key. Returns pointer to value or 0 if not found.

HT-DEL       ( key-addr ht -- flag )
  \ Remove entry. Returns -1 if found and deleted, 0 if not present.

HT-EACH      ( xt ht -- )
  \ Iterate over occupied slots. Calls xt with ( key-addr val-addr ).

HT-COUNT     ( ht -- n )
  \ Number of occupied slots.
```

**Rationale:**  
Both applications build sparse hash tables from scratch (GCW world map: 256-slot open addressing, Arena client/bot lookups). The tile engine could accelerate hash probing by searching 64 slots per cycle with `B.SUM` — a capability no userland code can replicate. Every non-trivial application on this platform needs key→value lookup.

---

## 2. Ring Buffer Primitives

**Location:** §2 (Buffers)

```forth
RING         ( elem-size capacity "name" -- )
  \ Create ring buffer with automatic head/tail tracking.
  \ Allocates (capacity × elem-size) + 16 bytes for metadata.

RING-PUSH    ( elem-addr ring -- flag )
  \ Append element to tail. Returns 0 if full, -1 on success.
  \ Uses WITH-LOCK wrapper for multi-core safety.

RING-POP     ( elem-addr ring -- flag )
  \ Dequeue oldest element from head. Returns 0 if empty, -1 on success.

RING-PEEK    ( idx ring -- elem-addr | 0 )
  \ Read element at index without consuming (0 = oldest).
  \ Returns 0 if index out of range.

RING-COUNT   ( ring -- n )
  \ Current number of elements.

RING-FULL?   ( ring -- flag )
RING-EMPTY?  ( ring -- flag )
```

**Rationale:**  
Arena event log and GCW provenance ledger both implement ring buffers with head/tail/wrap logic. Both have subtle bugs in different places. A lock-aware primitive prevents every application from reinventing this common pattern incorrectly.

---

## 3. Non-Blocking Socket Readiness Check

**Location:** §17 (Network API)

```forth
SOCKET-READY?  ( sd -- flag )
  \ Returns -1 if data available to read without blocking, 0 otherwise.
  \ Uses select() or poll() internally with timeout=0.
```

**Rationale:**  
Both network servers poll sockets in main loops. KDOS provides `TCP-RECV` but no non-blocking readiness check. GCW net.f line 355 has explicit `\ TODO: non-blocking check for data available on socket`. Without this, applications must either block the main loop or busy-spin attempting reads. This is a critical gap for any networked application.

---

## 4. Missing Comparison Operator

**Location:** §2 (Arithmetic / Logic / Comparison)

```forth
0>=  ( x -- flag )
  \ Returns -1 if x ≥ 0, else 0.
  \ Natural complement to existing 0<, 0>, 0=, 0<>.
```

**Implementation:**
```forth
: 0>=  0< 0= ;
```

**Rationale:**  
Arena replay.f line 77 references `0>=` but KDOS reference only defines `0=`, `0<>`, `0<`, `0>`. Trivial 3-line addition for completeness and symmetry.

---

## 5. Load Buffer from File

**Location:** §7 (Filesystem)

```forth
LOAD-BUFFER  ( buf "name" -- )
  \ Load file contents into buffer (inverse of SAVE-BUFFER).
  \ File size must match B.BYTES or throws error.
```

**Rationale:**  
KDOS §7.1 provides `SAVE-BUFFER` but no inverse operation. Arena replay.f line 102 calls `LOAD-BUFFER` assuming symmetry. Natural complement for buffer persistence workflows.

---

## Priority Ranking

1. **SOCKET-READY?** — Critical gap. Every networked application needs this.
2. **HASHTABLE** — High impact. Tile-engine acceleration unlocks capabilities userland cannot replicate.
3. **RING** — Quality-of-life. Prevents common implementation bugs.
4. **0>=** — Trivial fix (one line).
5. **LOAD-BUFFER** — Symmetry and completeness.

---

### Multi-Core Safety

`RING-PUSH`, `RING-POP`, and `HT-PUT`/`HT-DEL` should use internal `WITH-LOCK` to ensure atomicity when accessed from multiple cores. Hash table reads (`HT-GET`, `HT-EACH`) can be lock-free for performance.

### Tile Engine Integration

`HASHTABLE` operations should leverage the tile engine for parallel probing when searching for keys. With 64-lane SIMD, the hash table can check 64 slots simultaneously rather than linear probing — a 20-60× speedup for large tables.
