#!/usr/bin/env python3
"""Turn a campaign list (CSV) into an AgentDrop Merkle root and claim file.

Standard library only (keccak-256 is implemented below, since Python's
hashlib only has the different SHA3-256). The tree matches OpenZeppelin's
MerkleProof: each leaf is keccak256(keccak256(abi.encode(address, amount))),
pairs are hashed in sorted order.

  python3 airdrop/build_list.py airdrop/lists/campaign-1.csv --drop 0 --name "Launch repost"

CSV columns: address,amount   (amount in whole AGENX, decimals allowed)

Writes site/drops/drop-<id>.json, which the Airdrop page reads to find a
wallet's proof, and prints the root and total to pass to addDrop through
the timelock.
"""

import argparse
import csv
import json
import os
import re
import sys
from decimal import Decimal

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# ------------------------------------------------------------- keccak-256

_RC = [
    0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
    0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
    0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
]
_ROT = [[0, 36, 3, 41, 18], [1, 44, 10, 45, 2], [62, 6, 43, 15, 61], [28, 55, 25, 21, 56], [27, 20, 39, 8, 14]]
_M = (1 << 64) - 1


def _rol(x, n):
    return ((x << n) | (x >> (64 - n))) & _M if n else x


def _keccak_f(a):
    for rc in _RC:
        c = [a[x][0] ^ a[x][1] ^ a[x][2] ^ a[x][3] ^ a[x][4] for x in range(5)]
        d = [c[(x - 1) % 5] ^ _rol(c[(x + 1) % 5], 1) for x in range(5)]
        a = [[a[x][y] ^ d[x] for y in range(5)] for x in range(5)]
        b = [[0] * 5 for _ in range(5)]
        for x in range(5):
            for y in range(5):
                b[y][(2 * x + 3 * y) % 5] = _rol(a[x][y], _ROT[x][y])
        a = [[b[x][y] ^ ((~b[(x + 1) % 5][y]) & b[(x + 2) % 5][y]) for y in range(5)] for x in range(5)]
        a[0][0] ^= rc
    return a


def keccak256(data: bytes) -> bytes:
    rate = 136
    msg = bytearray(data) + b"\x01"
    msg += b"\x00" * (-len(msg) % rate)
    msg[-1] |= 0x80
    a = [[0] * 5 for _ in range(5)]
    for off in range(0, len(msg), rate):
        block = msg[off:off + rate]
        for i in range(rate // 8):
            x, y = i % 5, i // 5
            a[x][y] ^= int.from_bytes(block[8 * i:8 * i + 8], "little")
        a = _keccak_f(a)
    out = b"".join(a[i % 5][i // 5].to_bytes(8, "little") for i in range(4))
    return out


# ------------------------------------------------------------- the tree


def leaf(address: str, amount: int) -> bytes:
    encoded = bytes(12) + bytes.fromhex(address[2:]) + amount.to_bytes(32, "big")
    return keccak256(keccak256(encoded))


def hash_pair(a: bytes, b: bytes) -> bytes:
    return keccak256(a + b) if a < b else keccak256(b + a)


def build(leaves):
    """Return (root, proofs) for leaves in the given order, OpenZeppelin-compatible."""
    if not leaves:
        raise SystemExit("empty list")
    levels = [list(leaves)]
    while len(levels[-1]) > 1:
        cur, nxt = levels[-1], []
        for i in range(0, len(cur), 2):
            nxt.append(hash_pair(cur[i], cur[i + 1]) if i + 1 < len(cur) else cur[i])
        levels.append(nxt)
    proofs = []
    for i in range(len(leaves)):
        p, idx = [], i
        for level in levels[:-1]:
            sib = idx ^ 1
            if sib < len(level):
                p.append(level[sib])
            idx //= 2
        proofs.append(p)
    return levels[-1][0], proofs


def verify(proof, root, lf):
    h = lf
    for p in proof:
        h = hash_pair(h, p)
    return h == root


# ------------------------------------------------------------- cli


def read_csv(path):
    rows, seen = [], set()
    with open(path, newline="") as fh:
        for n, row in enumerate(csv.reader(fh), 1):
            if not row or row[0].strip().lower() in ("address", "") or row[0].startswith("#"):
                continue
            addr, amt = row[0].strip(), row[1].strip()
            if not re.fullmatch(r"0x[0-9a-fA-F]{40}", addr):
                raise SystemExit(f"line {n}: not an address: {addr}")
            if addr.lower() in seen:
                raise SystemExit(f"line {n}: {addr} listed twice")
            seen.add(addr.lower())
            wei = int(Decimal(amt) * Decimal(10) ** 18)
            if wei <= 0:
                raise SystemExit(f"line {n}: amount must be positive")
            rows.append((addr.lower(), wei))
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("--drop", type=int, required=True, help="drop id this list will get (dropCount() before adding)")
    ap.add_argument("--name", required=True, help="campaign name shown on the Airdrop page")
    ap.add_argument("--out", default=os.path.join(ROOT, "site", "drops"))
    a = ap.parse_args()

    rows = read_csv(a.csv)
    leaves = [leaf(addr, wei) for addr, wei in rows]
    root, proofs = build(leaves)
    for (addr, wei), lf, pr in zip(rows, leaves, proofs):
        assert verify(pr, root, lf), addr
    total = sum(w for _, w in rows)
    doc = {
        "drop": a.drop,
        "name": a.name,
        "root": "0x" + root.hex(),
        "total": str(total),
        "count": len(rows),
        "claims": {addr: {"amount": str(wei), "proof": ["0x" + p.hex() for p in pr]}
                   for (addr, wei), pr in zip(rows, proofs)},
    }
    os.makedirs(a.out, exist_ok=True)
    path = os.path.join(a.out, f"drop-{a.drop}.json")
    with open(path, "w") as fh:
        json.dump(doc, fh, indent=1)
    print(f"{len(rows)} wallets, total {Decimal(total) / Decimal(10) ** 18} AGENX")
    print(f"root:  {doc['root']}")
    print(f"total: {total}  (wei, for addDrop)")
    print(f"wrote {os.path.relpath(path, ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
