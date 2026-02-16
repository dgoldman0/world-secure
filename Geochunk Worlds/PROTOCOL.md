# Geochunk Worlds Network Protocol v1

Binary protocol for the persistent worldcraft MMO running on Megapad-64.
Players connect from PCs, other Megapads, or dedicated servers.

## Transport

| Channel | Transport | Port | Purpose |
|---------|-----------|------|---------|
| Control | TCP | 7770 | Player login, chunk exchange, governance ops |
| World | UDP | 7771 | Live world state, player position broadcast |

**Connection limits**: KDOS supports 4 TCP slots.  1 for listener,
leaving **3 concurrent players** per device.

---

## Wire Format

All messages share an 8-byte header (same structure as Codefuse Arena
for ecosystem consistency):

```
Offset  Size  Field    Description
──────  ────  ───────  ────────────────────────────
+0      2     magic    0x4757 ("GW") — little-endian
+2      1     version  Protocol version (1)
+3      1     type     Message type code
+4      2     seq      Sequence number (LE)
+6      2     length   Payload byte count (LE), max 4096
+8      ...   payload  Variable-length body
```

All multi-byte integers are **little-endian** (MP64 native order).

---

## Message Types

### Client → Server (TCP)

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| HELLO | 0x01 | `player_name[16] version[2]` | Handshake |
| PLAYER-REGISTER | 0x02 | `name[16] pub_key_hash[8]` | Register new player identity |
| CHUNK-UPLOAD | 0x10 | `region_x[2] region_y[2] recipe_params[64] geometry[4096]` | Upload chunk for validation |
| CHUNK-DOWNLOAD | 0x11 | `region_x[2] region_y[2]` | Request chunk data |
| CHUNK-LIST | 0x12 | `center_x[2] center_y[2] radius[1]` | List chunks in area |
| PUBLISH-REQUEST | 0x13 | `region_x[2] region_y[2] cert[128]` | Request chunk publication |
| VALIDATE-REQUEST | 0x14 | `region_x[2] region_y[2]` | Request validation of staged chunk |
| CHALLENGE | 0x15 | `region_x[2] region_y[2] reason[1]` | Challenge published chunk validity |
| TRANSFER | 0x16 | `region_x[2] region_y[2] new_owner[8] cap[32]` | Transfer chunk ownership |
| DELEGATE | 0x17 | `cap_type[1] region_x[2] region_y[2] grantee[8] expiry[4] sig[6]` | Delegate capability |
| REVOKE | 0x18 | `cap_hash[8]` | Revoke capability |
| RECIPE-QUERY | 0x19 | `class_id[1]` | Query available recipe info |
| PLAYER-MOVE | 0x20 | `heading[1] action[1] param[2]` | Player action (also sent via UDP) |
| WORLD-STATUS | 0x30 | *(empty)* | Query world status |
| LEADERBOARD | 0x31 | *(empty)* | Get value leaderboard |
| LEDGER-QUERY | 0x32 | `start_tick[4] count[1]` | Query provenance ledger entries |
| CHECKPOINT-QUERY | 0x33 | `tick[4]` | Query checkpoint at or before tick |
| BYE | 0x0F | *(empty)* | Disconnect |

### Server → Client (TCP)

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| WELCOME | 0x81 | `world_name[16] version[2] world_tick[4] players[1] chunks_published[2]` | Handshake response |
| PLAYER-ACK | 0x82 | `player_id[8] status[1]` | Registration result |
| CHUNK-DATA | 0x90 | `region_x[2] region_y[2] header[64] geometry[4096] boundary[64]` | Full chunk data |
| CHUNK-LIST-RESP | 0x91 | `count[1] entries[count × 8]` | Each: `rx[2] ry[2] flags[1] connections[1] value[2]` |
| VALIDATION-RESULT | 0x92 | `region_x[2] region_y[2] result[16]` | Validation pass/fail with detail |
| PUBLISH-ACK | 0x93 | `region_x[2] region_y[2] chunk_id[32] status[1]` | Publication result |
| CHALLENGE-RESULT | 0x94 | `region_x[2] region_y[2] valid[1] detail[4]` | Challenge outcome |
| TRANSFER-ACK | 0x95 | `region_x[2] region_y[2] new_owner[8] status[1]` | Transfer result |
| DELEGATE-ACK | 0x96 | `cap_hash[8] status[1]` | Delegation result |
| RECIPE-INFO | 0x97 | `class_id[1] name[16] desc_len[1] desc[64] param_spec[32]` | Recipe class details |
| WORLD-STATUS-RESP | 0xB0 | `uptime[4] world_tick[4] chunks[2] players[1] heap_free[4]` | World status |
| LEADERBOARD-RESP | 0xB1 | `count[1] entries[count × 12]` | Each: `player_id[8] score[4]` |
| LEDGER-RESP | 0xB2 | `count[1] entries[count × 32]` | Provenance ledger entries |
| CHECKPOINT-RESP | 0xB3 | `tick[4] map_hash[32] ledger_hash[32] chunk_count[2] econ_hash[32]` | Checkpoint data |
| EVENT | 0xC0 | `world_tick[4] event_type[1] data[16]` | World event notification |
| ERROR | 0xFF | `code[1] message[64]` | Error response |

### Server → Clients (UDP)

All UDP datagrams are self-contained.  Clients tolerate dropped
packets — the next WORLD-STATE is a full positional snapshot.

| Type | Code | Payload | Description |
|------|------|---------|-------------|
| WORLD-STATE | 0xD0 | `world_tick[4] player_count[1] players[count × 8]` | Player positions (each: `id[2] rx[2] ry[2] lx[1] ly[1]`) |
| CHUNK-UPDATE | 0xD1 | `world_tick[4] region_x[2] region_y[2] update_type[1] data[...]` | Chunk modification broadcast |
| PLAYER-EVENT | 0xD2 | `world_tick[4] player_id[2] event[1] data[4]` | Player action/combat event |
| WORLD-EVENT | 0xD3 | `world_tick[4] event_type[1] region_x[2] region_y[2] data[8]` | Global world event |

---

## Protocol Flows

### Player Join

```
Client                         World Server (Megapad)
  │                                │
  ├── TCP connect :7770 ──────────>│
  ├── HELLO ──────────────────────>│
  │<────────────────────── WELCOME ┤  includes world_tick, player count
  │                                │
  ├── PLAYER-REGISTER ────────────>│  provide name + identity
  │<────────────────── PLAYER-ACK  ┤  assigned player_id
  │                                │
  │  ┌── UDP :7771 ───────────────>│
  │  │<── WORLD-STATE (periodic) ──┤  position snapshots
  │  └─────────────────────────────│
```

### Build + Publish Flow

```
Client                         World Server
  │                                │
  ├── CHUNK-UPLOAD ───────────────>│  provide recipe params + geometry
  │<──────────── VALIDATION-RESULT ┤  staged, pending validation
  │                                │
  ├── VALIDATE-REQUEST ───────────>│  trigger validation pipeline
  │      ... validation runs ...   │  (micro-cores + full cores)
  │<──────────── VALIDATION-RESULT ┤  pass/fail with detail
  │                                │
  │  If passed:                    │
  ├── PUBLISH-REQUEST ────────────>│  sign + publish
  │<──────────────── PUBLISH-ACK   ┤  chunk_id, status=published
  │                                │
  │  All connected clients:        │
  │<──── CHUNK-UPDATE (UDP) ───────┤  new chunk broadcast
```

### Challenge Flow

```
Challenger                     World Server
  │                                │
  ├── CHALLENGE ──────────────────>│  challenge chunk at (rx, ry)
  │      ... deterministic replay  │  re-run recipe + validate
  │<──────────── CHALLENGE-RESULT  ┤  valid=1: chunk stands
  │                                │  valid=0: chunk revoked
```

### Chunk Transfer

```
Owner                          World Server
  │                                │
  ├── TRANSFER ───────────────────>│  new_owner + capability proof
  │<──────────────── TRANSFER-ACK  ┤  status=ok → ledger entry
  │                                │
  │  Recipient notified:           │
  │        EVENT (ownership) ──────┤→ recipient
```

---

## Error Codes

| Code | Meaning |
|------|---------|
| 0x01 | Unknown message type |
| 0x02 | Bad version |
| 0x03 | Player registry full |
| 0x04 | Chunk too large |
| 0x05 | Region not found |
| 0x06 | Validation failed (detail in result) |
| 0x07 | Insufficient capability |
| 0x08 | Region locked |
| 0x09 | Server full |
| 0x0A | Challenge rejected (cooldown) |
| 0x0B | Invalid recipe class |
| 0x0C | Insufficient energy for action |
| 0x0D | Duplicate chunk (already published at region) |
| 0x0E | Transfer target not found |
| 0x0F | Capability expired or revoked |
| 0x10 | Ledger entry not found |
| 0x11 | Checkpoint not found |

---

## Constraints

| Resource | Limit | Reason |
|----------|-------|--------|
| Max TCP clients | 3 | 4 KDOS TCB slots − 1 listener |
| Max chunk geometry | 4096 B | 16×16×4 layers × 4 B/cell |
| Max chunks cached | 4 | HBW Bank 1 capacity |
| Max world map slots | 256 | Hash table in HBW Bank 3 |
| Max players per device | 3 | TCP limit |
| Max capabilities | 64 | RAM budget |
| Max ledger entries | 128 | Ring buffer |
| UDP datagram max | ~1200 B | Below typical MTU |
| Player name length | 15 chars | MP64FS filename compat |
| Recipe budget | 65536 cycles | Micro-core execution limit |
| Validation budget | 131072 cycles | Full pipeline limit |

---

## Security Notes

- **Identity**: Players have SHA-3 identity hashes; no full PKI in v1
- **Capabilities**: MAC-based (HMAC-SHA3), not public-key signatures
- **Dispute resolution**: Deterministic replay; same inputs always
  produce same validation result
- **Chunk integrity**: SHA-3 content-addressed; any modification
  changes the chunk ID
- **Anti-spam**: Energy budget limits publish rate; challenge cooldowns
  prevent griefing
