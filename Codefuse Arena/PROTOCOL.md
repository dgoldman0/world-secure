# World-Secure Network Protocol v1

Binary protocol for the World-Secure bot arena running on Megapad-64.
External clients (PC, server, other Megapads) connect to the arena device.

## Transport

| Channel | Transport | Port | Purpose |
|---------|-----------|------|---------|
| Control | TCP | 7764 | Bot upload, match setup, results, leaderboard |
| Spectator | UDP | 7765 | Live match state broadcast (lossy OK) |

**Connection limits**: KDOS supports 4 TCP slots.  1 for the listener,
leaving **3 concurrent clients** max.

---

## Wire Format

All messages share an 8-byte header:

```
Offset  Size  Field    Description
──────  ────  ───────  ────────────────────────────
+0      2     magic    0x5753 ("WS") — little-endian
+2      1     version  Protocol version (1)
+3      1     type     Message type code
+4      2     seq      Sequence number (LE)
+6      2     length   Payload byte count (LE), max 4096
+8      ...   payload  Variable-length body
```

All multi-byte integers are **little-endian** (matches MP64 native order).

---

## Message Types

### Client → Server (TCP)

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| HELLO | 0x01 | `name[16] version[2]` | Handshake |
| BOT-SUBMIT | 0x02 | `name[16] code_len[2] code[...]` | Upload bot |
| BOT-LIST | 0x03 | *(empty)* | List loaded bots |
| MATCH-REQUEST | 0x04 | `bot_ids[4] num_bots[1] max_ticks[2] flags[1]` | Request match |
| SPECTATE | 0x05 | `match_id[8]` (0=any current) | Request spectator stream |
| STATUS | 0x06 | *(empty)* | Query arena status |
| LEADERBOARD | 0x07 | *(empty)* | Get leaderboard |
| RECEIPT | 0x08 | `match_id[8]` | Fetch match receipt |
| CHALLENGE | 0x09 | `my_bot[1] target_ip[4] target_port[2] ticks[2]` | Device-to-device challenge |
| BYE | 0x0F | *(empty)* | Disconnect |

### Server → Client (TCP)

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| WELCOME | 0x81 | `name[16] version[2] max_bots[1] max_bot_size[2] max_clients[1]` | Handshake response |
| BOT-ACK | 0x82 | `bot_id[1] code_hash[32] status[1]` | Bot accepted (status: 0=ok, 1=full, 2=too-large, 3=parse-error) |
| BOT-LIST-RESP | 0x83 | `count[1] entries[count × 18]` | Bot list (each: `id[1] name[16] status[1]`) |
| MATCH-STARTED | 0x84 | `match_id[8] seed_commit[32] num_bots[1] bot_ids[4] max_ticks[2]` | Match beginning |
| MATCH-RESULT | 0x85 | `match_id[8] winner[1] ticks[2] scores[4×2] receipt_len[2] receipt[...]` | Match ended |
| SPECTATE-ACK | 0x86 | `match_id[8] udp_port[2] grid_w[1] grid_h[1] num_bots[1]` | Spectator stream starting |
| STATUS-RESP | 0x87 | `uptime[4] matches_run[2] bots_loaded[1] clients[1] heap_free[4] match_active[1]` | Arena status |
| LEADERBOARD-RESP | 0x88 | `count[1] entries[count × 12]` | Each: `bot_id[1] name[8] wins[1] losses[1] draws[1]` |
| RECEIPT-RESP | 0x89 | `match_id[8] receipt[256]` | Full match receipt |
| CHALLENGE-RESP | 0x8A | `accepted[1] match_id[8]` | Challenge accepted/rejected |
| ERROR | 0xFF | `code[1] message[64]` | Error response |

### Server → Spectators (UDP)

All UDP datagrams are self-contained (no fragmentation, no ordering guarantee).
Spectators tolerate dropped packets — the next TICK-STATE is a full snapshot.

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| TICK-STATE | 0xC0 | `match_id[8] tick[2] alive[1] grid[1024] bots[64]` | Full world snapshot |
| TICK-COMPACT | 0xC1 | `match_id[8] tick[2] alive[1] bots[64] changed_cells[n×3]` | Delta: only changed grid cells (col, row, val) |
| EVENT | 0xC2 | `match_id[8] tick[2] bot_id[1] event_type[1] data[4]` | Game event |
| MATCH-END | 0xC3 | `match_id[8] tick[2] winner[1] scores[4×2]` | Match concluded |

**TICK-STATE** is ~1107 bytes per datagram — well within UDP MTU (1472 on Ethernet).
**TICK-COMPACT** is smaller but requires clients to maintain state.

Spectator stream rate: configurable, default = every tick (3600 per match).
For bandwidth saving, send every Nth tick or use TICK-COMPACT.

---

## Protocol Flows

### Bot Upload

```
Client                         Arena (Megapad)
  │                                │
  ├── TCP connect :7764 ──────────>│
  ├── HELLO ──────────────────────>│
  │<────────────────────── WELCOME ┤
  │                                │
  ├── BOT-SUBMIT (code) ─────────>│  Arena: save to MP64FS,
  │<──────────────────── BOT-ACK  ┤  SHA-3 hash, assign ID
  │                                │
  ├── BYE ────────────────────────>│
  │           (TCP close)          │
```

### Match Request

```
Client                         Arena
  │                                │
  ├── HELLO ──────────────────────>│
  │<────────────────────── WELCOME ┤
  ├── MATCH-REQUEST ──────────────>│  Arena: validate bot IDs,
  │<────────────────── MATCH-STARTED┤  start match task
  │                                │
  │       ... match runs ...       │
  │                                │
  │<───────────────── MATCH-RESULT ┤  Arena: sends receipt
  │                                │
```

### Spectating

```
Spectator                      Arena
  │                                │
  ├── TCP HELLO ──────────────────>│
  │<────────────────────── WELCOME ┤
  ├── SPECTATE ───────────────────>│
  │<──────────────── SPECTATE-ACK  ┤  includes UDP port
  │                                │
  │  ┌── UDP :7765 ───────────────>│
  │  │<──── TICK-STATE (per tick) ─┤  full grid + bots
  │  │<──── EVENT (as they occur) ─┤  kills, pickups, etc.
  │  │<──── MATCH-END ────────────>┤  final result
  │  └─────────────────────────────│
  │                                │
  ├── BYE ────────────────────────>│
```

### Device-to-Device Challenge

```
Megapad A                      Megapad B
  │                                │
  ├── TCP connect :7764 ──────────>│
  ├── HELLO ──────────────────────>│
  │<────────────────────── WELCOME ┤
  ├── CHALLENGE ──────────────────>│  A says: "I want to fight
  │<──────────────── CHALLENGE-RESP┤   your bot X with my bot Y"
  │                                │
  │  If accepted, B hosts match:   │
  │                                │
  │  A auto-spectates via UDP      │
  │<──── TICK-STATE (UDP) ─────────┤
  │       ...                      │
  │<──── MATCH-RESULT (TCP) ───────┤  receipt sent to both
  │                                │
```

---

## Error Codes

| Code | Meaning |
|------|---------|
| 0x01 | Unknown message type |
| 0x02 | Bad version |
| 0x03 | Bot registry full |
| 0x04 | Bot code too large (max 4096 bytes) |
| 0x05 | Bot not found |
| 0x06 | Match already in progress |
| 0x07 | Invalid bot ID in match request |
| 0x08 | No match running (spectate/receipt) |
| 0x09 | Server full (max clients) |
| 0x0A | Challenge rejected |
| 0x0B | Parse error in bot code |

---

## Constraints

| Resource | Limit | Reason |
|----------|-------|--------|
| Max TCP clients | 3 | 4 KDOS TCB slots − 1 listener |
| Max bot code size | 4096 B | 8 disk sectors, RAM budget |
| Max bots loaded | 8 | Filename slots + RAM |
| Max concurrent matches | 1 | Prototype: single arena |
| UDP datagram size | 1107 B | TICK-STATE payload + 8B header |
| Bot name length | 15 chars | MP64FS filename limit |
| Client name length | 16 chars | Protocol field size |
| Match ID | 8 bytes | TRNG-generated per match |

---

## Security Notes

- **No auth in v1**: any client can connect and submit bots.
  Future: TLS client certs, or a simple shared-secret HMAC handshake.
- **Bot code is untrusted**: bots run as regular Forth words (prototype).
  Bot code is hashed (SHA-3) and the hash is recorded in the match receipt.
- **Seed commitment**: match seed is committed (SHA-3) before bots run,
  revealed in the receipt — prevents arena from biasing the RNG.
- **Receipts are tamper-evident**: SHA-3 hash chain + state root.
  Anyone can replay the match from the receipt to verify.
- **TLS upgrade path**: KDOS has TLS 1.3.  A future `HELLO` flag could
  negotiate upgrade to TLS after the initial handshake.

---

## Implementation Plan

### Server-side (arena.f / net.f)

1. **Listener task**: `TASK` on TCP :7764, accepts connections
2. **Client handler**: per-connection dispatch loop (parse header → handle type)
3. **Spectator broadcaster**: periodic UDP send of TICK-STATE during active match
4. **Match integration**: MATCH-REQUEST triggers `RUN-MATCH`, result pushed to client
5. **Bot storage**: BOT-SUBMIT → save to MP64FS, register in bot table

### Client-side (external)

Python reference client for testing:
- `arena-cli.py submit <file>` — upload bot
- `arena-cli.py match <bot1> <bot2>` — request match
- `arena-cli.py watch` — spectate live
- `arena-cli.py status` — query arena
- `arena-cli.py leaderboard` — get standings
