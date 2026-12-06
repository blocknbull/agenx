#!/usr/bin/env python3
"""AgenX Arena scorer.

Reads a finished round from the chain, scores every entrant by the rule below,
writes a public report and prints the settle transaction to send.

Standard library only: nothing to install. This program never touches a
private key. Sending the settle transaction is done by Foundry's `cast` with an
encrypted keystore (`cast wallet import`), either by you or via --submit.

Scoring rule v1: trade PnL on the official AGENX/USDT pool
----------------------------------------------------------
Window: blocks whose timestamp is in [round.start, round.end).

For each entrant, per transaction:
  * BUY  = the agent sent USDT to the pool AND received AGENX from the pool.
  * SELL = the agent sent AGENX to the pool (plus the tax leg to the fee
           router) AND received USDT from the pool.
A leg without its counterpart in the same transaction is ignored, so tokens or
USDT that reach the agent some other way (a helper contract, a gift, another
pool) can never count as free profit.

  PnL = USDT from sells - USDT spent on buys + (AGENX bought - AGENX sold) * P_end

P_end is the pool price averaged over 12 evenly spaced blocks in the final hour
of the round, so one block of price manipulation moves it very little.

The winner is the entrant with the highest PnL among those with at least one
counted trade; ties go to the earlier entrant. If nobody traded there is no
winner and the round should be left to be cancelled and refunded.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.request
from fractions import Fraction

RULE_VERSION = "pnl-v1"

TOPIC_TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
TOPIC_ENTERED = "0x4b7602d1a86db426574911edbb94429165a4d4f9221efea945f429e6e728842e"
SEL_ROUNDS = "0x8c65c81f"
SEL_ROUND_COUNT = "0x127f0b3f"
SEL_GET_RESERVES = "0x0902f1ac"
SEL_TOKEN0 = "0x0dfe1681"

STATE_NAMES = {0: "none", 1: "open", 2: "settled", 3: "cancelled"}
PRICE_SAMPLES = 12
PRICE_WINDOW_SECONDS = 3600
BURN_BPS = 500
BURN_SLIPPAGE_BPS = 500  # accept up to 5% worse than the quote
E18 = 10**18


# --------------------------------------------------------------------- scoring


def score_round(entrants, legs, pair, fee_router, end_price):
    """Pure scoring function.

    entrants:   addresses in entry order (lower-case)
    legs:       dicts {tx, token: "usdt"|"agenx", src, dst, value} (lower-case addresses)
    end_price:  Fraction, USDT wei per AGENX wei
    Returns (results, winner). results is a list in entry order.
    """
    pair = pair.lower()
    fee_router = fee_router.lower()
    index = {a: i for i, a in enumerate(entrants)}

    # (agent, tx) -> the four amounts that matter
    per_tx = {}

    def bucket(agent, tx):
        return per_tx.setdefault((agent, tx), {"usdt_paid": 0, "tok_recv": 0, "usdt_recv": 0, "tok_sent": 0})

    for leg in legs:
        src, dst, value, tx = leg["src"], leg["dst"], int(leg["value"]), leg["tx"]
        if leg["token"] == "usdt":
            if src in index and dst == pair:
                bucket(src, tx)["usdt_paid"] += value
            elif src == pair and dst in index:
                bucket(dst, tx)["usdt_recv"] += value
        else:
            if src == pair and dst in index:
                bucket(dst, tx)["tok_recv"] += value
            elif src in index and dst in (pair, fee_router):
                bucket(src, tx)["tok_sent"] += value

    totals = {
        a: {"usdt_in": 0, "usdt_out": 0, "bought": 0, "sold": 0, "trades": 0, "ignored_legs": 0} for a in entrants
    }
    for (agent, _tx), b in per_tx.items():
        t = totals[agent]
        is_buy = b["usdt_paid"] > 0 and b["tok_recv"] > 0
        is_sell = b["tok_sent"] > 0 and b["usdt_recv"] > 0
        if is_buy:
            t["usdt_out"] += b["usdt_paid"]
            t["bought"] += b["tok_recv"]
            t["trades"] += 1
        else:
            t["ignored_legs"] += (b["usdt_paid"] > 0) + (b["tok_recv"] > 0)
        if is_sell:
            t["usdt_in"] += b["usdt_recv"]
            t["sold"] += b["tok_sent"]
            t["trades"] += 1
        else:
            t["ignored_legs"] += (b["tok_sent"] > 0) + (b["usdt_recv"] > 0)

    results = []
    for a in entrants:
        t = totals[a]
        pnl = Fraction(t["usdt_in"] - t["usdt_out"]) + Fraction(t["bought"] - t["sold"]) * end_price
        results.append({"agent": a, "pnl": pnl, **t})

    winner = None
    best = None
    for r in results:  # entry order, strict ">" keeps the earlier entrant on ties
        if r["trades"] == 0:
            continue
        if best is None or r["pnl"] > best:
            best, winner = r["pnl"], r["agent"]
    return results, winner


def min_burn_out(fees, reserve_token, reserve_usdt, swap_fee_bps):
    """Lowest acceptable token amount for the round's buy-and-burn."""
    usdt_in = fees * BURN_BPS // 10_000
    if usdt_in == 0 or reserve_token == 0:
        return 0
    in_after_fee = usdt_in * (10_000 - swap_fee_bps)
    quote = in_after_fee * reserve_token // (reserve_usdt * 10_000 + in_after_fee)
    return quote * (10_000 - BURN_SLIPPAGE_BPS) // 10_000


# ------------------------------------------------------------------------- rpc


class Rpc:
    def __init__(self, url, retries=4):
        self.url = url
        self.retries = retries
        self._id = 0

    def call(self, method, params):
        self._id += 1
        body = json.dumps({"jsonrpc": "2.0", "id": self._id, "method": method, "params": params}).encode()
        last = None
        for attempt in range(self.retries):
            try:
                req = urllib.request.Request(self.url, data=body, headers={"Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=30) as resp:
                    out = json.loads(resp.read())
                if "error" in out:
                    raise RuntimeError(f"{method}: {out['error']}")
                return out["result"]
            except Exception as exc:  # noqa: BLE001 - retry any transport or node error
                last = exc
                time.sleep(1.5 * (attempt + 1))
        raise RuntimeError(f"rpc failed after {self.retries} tries: {last}")

    def eth_call(self, to, data, block="latest"):
        return self.call("eth_call", [{"to": to, "data": data}, block])

    def block(self, number):
        tag = number if isinstance(number, str) else hex(number)
        return self.call("eth_getBlockByNumber", [tag, False])

    def block_timestamp(self, number):
        return int(self.block(number)["timestamp"], 16)

    def head(self):
        return int(self.call("eth_blockNumber", []), 16)

    def logs(self, address, topics, from_block, to_block, chunk):
        out = []
        start = from_block
        while start <= to_block:
            stop = min(start + chunk - 1, to_block)
            out += self.call(
                "eth_getLogs",
                [{"address": address, "topics": topics, "fromBlock": hex(start), "toBlock": hex(stop)}],
            )
            start = stop + 1
        return out


def first_block_at_or_after(rpc, timestamp, low, high):
    """Smallest block number in [low, high] whose timestamp >= timestamp, else high + 1."""
    if rpc.block_timestamp(high) < timestamp:
        return high + 1
    while low < high:
        mid = (low + high) // 2
        if rpc.block_timestamp(mid) >= timestamp:
            high = mid
        else:
            low = mid + 1
    return low


def words(hex_data):
    raw = hex_data[2:]
    return [int(raw[i : i + 64], 16) for i in range(0, len(raw), 64)]


def topic_address(addr):
    return "0x" + "0" * 24 + addr.lower()[2:]


def address_from_topic(topic):
    return "0x" + topic[-40:].lower()


def read_round(rpc, arena, round_id):
    w = words(rpc.eth_call(arena, SEL_ROUNDS + format(round_id, "064x")))
    return {
        "start": w[0],
        "end": w[1],
        "state": STATE_NAMES.get(w[2], str(w[2])),
        "entrants": w[3],
        "entry_fee": w[4],
        "seed": w[5],
        "fees": w[6],
        "referral_total": w[7],
    }


def read_reserves(rpc, pair, token_is_0, block="latest"):
    w = words(rpc.eth_call(pair, SEL_GET_RESERVES, block if isinstance(block, str) else hex(block)))
    return (w[0], w[1]) if token_is_0 else (w[1], w[0])  # (token, usdt)


# -------------------------------------------------------------------- pipeline


def build_report(rpc, cfg, round_id):
    arena, token, usdt = cfg["arena"].lower(), cfg["token"].lower(), cfg["usdt"].lower()
    pair, fee_router = cfg["pair"].lower(), cfg["fee_router"].lower()
    chunk = int(cfg.get("log_chunk", 2000))
    swap_fee_bps = int(cfg.get("swap_fee_bps", 25))

    rnd = read_round(rpc, arena, round_id)
    if rnd["state"] != "open":
        raise SystemExit(f"round {round_id} is {rnd['state']}, nothing to score")

    head = rpc.head()
    if rpc.block_timestamp(head) < rnd["end"]:
        raise SystemExit(f"round {round_id} has not ended yet")

    low = int(cfg.get("from_block", 0))
    start_block = first_block_at_or_after(rpc, rnd["start"], low, head)
    end_block = first_block_at_or_after(rpc, rnd["end"], start_block, head) - 1  # last block before end

    # Entrants, in entry order.
    entered = rpc.logs(arena, [TOPIC_ENTERED, "0x" + format(round_id, "064x")], low, head, chunk)
    entered.sort(key=lambda l: (int(l["blockNumber"], 16), int(l["logIndex"], 16)))
    entrants = [address_from_topic(l["topics"][2]) for l in entered]
    if len(entrants) != rnd["entrants"]:
        raise SystemExit(f"found {len(entrants)} Entered logs but the round has {rnd['entrants']} entrants")

    # Trade legs inside the window.
    legs = []
    if end_block >= start_block:
        agents = [topic_address(a) for a in entrants]
        p, f = topic_address(pair), topic_address(fee_router)
        queries = [
            ("usdt", usdt, [TOPIC_TRANSFER, agents, p]),
            ("usdt", usdt, [TOPIC_TRANSFER, p, agents]),
            ("agenx", token, [TOPIC_TRANSFER, p, agents]),
            ("agenx", token, [TOPIC_TRANSFER, agents, [p, f]]),
        ]
        for name, address, topics in queries:
            for log in rpc.logs(address, topics, start_block, end_block, chunk):
                legs.append(
                    {
                        "tx": log["transactionHash"],
                        "token": name,
                        "src": address_from_topic(log["topics"][1]),
                        "dst": address_from_topic(log["topics"][2]),
                        "value": int(log["data"], 16),
                    }
                )

    # End price: mean over evenly spaced blocks in the final hour.
    token_is_0 = words(rpc.eth_call(pair, SEL_TOKEN0))[0] == int(token, 16)
    price_from = max(rnd["end"] - PRICE_WINDOW_SECONDS, rnd["start"])
    first_price_block = first_block_at_or_after(rpc, price_from, start_block, max(end_block, start_block))
    first_price_block = min(first_price_block, end_block)
    span = max(end_block - first_price_block, 0)
    sample_blocks = sorted({first_price_block + span * i // (PRICE_SAMPLES - 1) for i in range(PRICE_SAMPLES)})
    samples = []
    for b in sample_blocks:
        r_token, r_usdt = read_reserves(rpc, pair, token_is_0, b)
        if r_token == 0:
            raise SystemExit("pool has no liquidity at a price sample block")
        samples.append({"block": b, "reserve_token": str(r_token), "reserve_usdt": str(r_usdt)})
    end_price = sum(Fraction(int(s["reserve_usdt"]), int(s["reserve_token"])) for s in samples) / len(samples)

    results, winner = score_round(entrants, legs, pair, fee_router, end_price)

    r_token, r_usdt = read_reserves(rpc, pair, token_is_0)
    report = {
        "rule": RULE_VERSION,
        "chain_id": int(rpc.call("eth_chainId", []), 16),
        "arena": arena,
        "round_id": round_id,
        "round": {k: str(v) if isinstance(v, int) and v > 2**53 else v for k, v in rnd.items()},
        "window_blocks": [start_block, end_block],
        "price_samples": samples,
        "end_price_usdt_per_token": f"{float(end_price):.12f}",
        "results": [
            {
                "agent": r["agent"],
                "pnl_usdt_wei": str(int(r["pnl"])),
                "pnl_usdt": f"{float(r['pnl']) / E18:.6f}",
                "usdt_in_wei": str(r["usdt_in"]),
                "usdt_out_wei": str(r["usdt_out"]),
                "bought_wei": str(r["bought"]),
                "sold_wei": str(r["sold"]),
                "trades": r["trades"],
                "ignored_legs": r["ignored_legs"],
            }
            for r in results
        ],
        "winner": winner,
        "min_burn_out": str(min_burn_out(rnd["fees"], r_token, r_usdt, swap_fee_bps)),
    }
    return report


def canonical(report):
    return json.dumps(report, sort_keys=True, separators=(",", ":")).encode()


def settle_command(cfg, report, evidence, account=None):
    cmd = [
        "cast",
        "send",
        cfg["arena"],
        "settle(uint256,address,uint256,bytes32)",
        str(report["round_id"]),
        report["winner"],
        report["min_burn_out"],
        evidence,
        "--rpc-url",
        "$SCORER_RPC_URL",
    ]
    cmd += ["--account", account or "<keystore-name>"]
    return cmd


# ------------------------------------------------------------------------- cli


def load_config(path):
    with open(path) as fh:
        cfg = json.load(fh)
    for key in ("arena", "token", "usdt", "pair", "fee_router"):
        if not str(cfg.get(key, "")).startswith("0x") or len(cfg[key]) != 42:
            raise SystemExit(f"config: '{key}' must be a 0x address")
    return cfg


def cmd_pending(rpc, cfg, _args):
    arena = cfg["arena"]
    count = words(rpc.eth_call(arena, SEL_ROUND_COUNT))[0]
    now = rpc.block_timestamp(rpc.head())
    any_found = False
    for rid in range(1, count + 1):
        rnd = read_round(rpc, arena, rid)
        if rnd["state"] == "open" and rnd["end"] <= now:
            any_found = True
            note = "ready to score" if rnd["entrants"] >= 2 else "too few entrants: cancel it"
            print(f"round {rid}: ended {now - rnd['end']}s ago, {rnd['entrants']} entrants, {note}")
    if not any_found:
        print("no rounds waiting for settlement")


def cmd_score(rpc, cfg, args):
    report = build_report(rpc, cfg, args.round)
    data = canonical(report)
    evidence = "0x" + hashlib.sha256(data).hexdigest()

    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(args.out, f"round-{args.round}.json")
    with open(path, "wb") as fh:
        fh.write(data)

    print(f"round {args.round}: {len(report['results'])} entrants, end price {report['end_price_usdt_per_token']} USDT")
    ranked = sorted(report["results"], key=lambda r: -int(r["pnl_usdt_wei"]))
    for r in ranked:
        flag = "  <- winner" if r["agent"] == report["winner"] else ""
        print(f"  {r['agent']}  pnl {float(r['pnl_usdt']):>14.6f} USDT  trades {r['trades']}{flag}")
    print(f"report:   {path}")
    print(f"evidence: {evidence}  (sha256 of the report file)")

    if report["winner"] is None:
        print("no entrant made a counted trade: do not settle; the round can be cancelled and refunded")
        return 2

    cmd = settle_command(cfg, report, evidence, args.account)
    if args.submit:
        if not args.account:
            raise SystemExit("--submit needs --account <keystore-name>")
        cmd[cmd.index("$SCORER_RPC_URL")] = rpc.url
        print("sending settle via cast (it will ask for the keystore password)...")
        return subprocess.call(cmd)
    print("to settle, run:")
    print("  " + " ".join(f'"{c}"' if "(" in c else c for c in cmd))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="AgenX Arena scorer")
    parser.add_argument("--config", default=os.path.join(os.path.dirname(__file__), "config.json"))
    parser.add_argument("--rpc", default=os.environ.get("SCORER_RPC_URL"), help="RPC URL (or env SCORER_RPC_URL)")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("pending", help="list ended rounds that are waiting for settlement")
    score = sub.add_parser("score", help="score one round and write its report")
    score.add_argument("--round", type=int, required=True)
    score.add_argument("--out", default="reports")
    score.add_argument("--submit", action="store_true", help="send the settle transaction with cast")
    score.add_argument("--account", help="name of the encrypted cast keystore to sign with")
    args = parser.parse_args(argv)

    if not args.rpc:
        raise SystemExit("set SCORER_RPC_URL or pass --rpc")
    cfg = load_config(args.config)
    rpc = Rpc(args.rpc)
    handler = cmd_pending if args.command == "pending" else cmd_score
    return handler(rpc, cfg, args) or 0


if __name__ == "__main__":
    sys.exit(main())
