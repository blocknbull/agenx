#!/usr/bin/env python3
"""AgenX keeper.

Sells the trading tax that collects in the fee router and pays it out: half to
the developer wallet, half to stakers. It calls FeeRouter.process(maxIn, minOut)
whenever the 10-minute cooldown has passed and there is enough to sell.

Standard library only: nothing to install. This program never reads a private
key. Signing is done by Foundry's `cast` with an encrypted keystore
(`cast wallet new`). The keystore password is asked for once at start-up with a
hidden prompt, held in memory only, and typed into `cast`'s own hidden prompt
over a private pseudo-terminal. It is never written to disk, put in an
environment variable or on a command line, so after a restart someone has to
type it again.

  keeper.py status                      what a run would do right now; sends nothing
  keeper.py run --account agenx-keeper  run until stopped
  keeper.py run --account agenx-keeper --once   one attempt, then exit

Settings: KEEPER_RPC_URL and KEEPER_FEE_ROUTER (or --rpc / --fee-router).
Everything else is read from the fee router contract itself.
"""

from __future__ import annotations

import argparse
import fcntl
import getpass
import json
import os
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time
import urllib.request

SEL = {
    "token": "0xfc0c546a",
    "usdt": "0x2f48ab7d",
    "pair": "0xa8aa1b31",
    "tokenIs0": "0xc84bdbf6",
    "swapFeeBps": "0x2ffdaf89",
    "keeper": "0xaced1661",
    "lastRun": "0x6ba18f92",
    "COOLDOWN": "0xa2724a4d",
    "MAX_BATCH_BPS": "0x5dac6e18",
    "balanceOf": "0x70a08231",
    "getReserves": "0x0902f1ac",
}
TOPIC_PROCESSED = "0x5dc81c5a34ec13f4e1ed173164cab6e1af51e5ac3cdcae178e02c8784713f0ba"
E18 = 10**18

DEFAULT_SLIPPAGE_BPS = 100  # accept at most 1% less than the quote
DEFAULT_MIN_USDT = 5.0  # do not spend gas on sales smaller than this
DEFAULT_POLL_SECONDS = 120
LOW_GAS_WEI = 5 * 10**15  # warn when the keeper holds less than 0.005 BNB


# ------------------------------------------------------------------------ plan


def plan(balance, reserve_token, reserve_usdt, swap_fee_bps, max_batch_bps, slippage_bps):
    """What process() would sell right now, using the contract's own arithmetic.

    Returns (amount_in, quote, min_out) in wei, or None when there is nothing to sell.
    """
    amount_in = min(balance, reserve_token * max_batch_bps // 10_000)
    if amount_in <= 0 or reserve_token <= 0 or reserve_usdt <= 0:
        return None
    in_after_fee = amount_in * (10_000 - swap_fee_bps)
    quote = in_after_fee * reserve_usdt // (reserve_token * 10_000 + in_after_fee)
    if quote == 0:
        return None
    min_out = quote * (10_000 - slippage_bps) // 10_000
    return amount_in, quote, max(min_out, 1)


def decide(state, slippage_bps, min_usdt_wei):
    """Turn chain state into one of: ('wait', seconds, why) or ('sell', amount_in, quote, min_out)."""
    ready_at = state["last_run"] + state["cooldown"]
    if state["now"] < ready_at:
        return ("wait", ready_at - state["now"], "cooldown")
    p = plan(
        state["balance"], state["reserve_token"], state["reserve_usdt"],
        state["swap_fee_bps"], state["max_batch_bps"], slippage_bps,
    )
    if p is None:
        return ("wait", None, "nothing to sell")
    amount_in, quote, min_out = p
    if quote < min_usdt_wei:
        return ("wait", None, f"only {fmt(quote)} USDT to collect, below the minimum")
    return ("sell", amount_in, quote, min_out)


def fmt(wei, places=2):
    return f"{wei / E18:,.{places}f}"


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
        raise RuntimeError(f"rpc failed after {self.retries} tries: {type(last).__name__}")

    def eth_call(self, to, data):
        return self.call("eth_call", [{"to": to, "data": data}, "latest"])

    def uint(self, to, name, arg=""):
        return int(self.eth_call(to, SEL[name] + arg), 16)

    def address(self, to, name):
        return "0x" + self.eth_call(to, SEL[name])[-40:]


def pad(addr):
    return "0" * 24 + addr.lower()[2:]


def read_static(rpc, router):
    """Values that never change after deployment."""
    return {
        "router": router,
        "token": rpc.address(router, "token"),
        "pair": rpc.address(router, "pair"),
        "token_is_0": rpc.uint(router, "tokenIs0") == 1,
        "swap_fee_bps": rpc.uint(router, "swapFeeBps"),
        "cooldown": rpc.uint(router, "COOLDOWN"),
        "max_batch_bps": rpc.uint(router, "MAX_BATCH_BPS"),
    }


def read_state(rpc, static):
    router = static["router"]
    raw = rpc.eth_call(static["pair"], SEL["getReserves"])[2:]
    r0, r1 = int(raw[0:64], 16), int(raw[64:128], 16)
    r_token, r_usdt = (r0, r1) if static["token_is_0"] else (r1, r0)
    return {
        **static,
        "keeper": rpc.address(router, "keeper"),
        "last_run": rpc.uint(router, "lastRun"),
        "balance": rpc.uint(static["token"], "balanceOf", pad(router)),
        "reserve_token": r_token,
        "reserve_usdt": r_usdt,
        "now": int(rpc.call("eth_getBlockByNumber", ["latest", False])["timestamp"], 16),
    }


# ------------------------------------------------------------------------ cast


class Signer:
    """Wraps `cast` with an encrypted keystore. The password only ever travels through a private pseudo-terminal."""

    def __init__(self, rpc_url, account=None, keystore=None):
        self.where = ["--account", account] if account else ["--keystore", keystore]
        self.env = {**os.environ, "ETH_RPC_URL": rpc_url}  # keeps the RPC URL (and any API key in it) off the command line
        self.password = None

    def unlock(self):
        self.password = getpass.getpass("Keystore password: ")
        out = self._cast(["wallet", "address"])
        if out.returncode != 0:
            raise SystemExit("could not unlock the keystore: wrong password or wrong keystore name")
        return out.stdout.strip().lower()

    def _cast(self, args, timeout=180):
        """Run cast and type the password into its own hidden prompt over a private pseudo-terminal."""
        master, slave = pty.openpty()
        attrs = termios.tcgetattr(slave)
        attrs[3] &= ~termios.ECHO  # never echo what we type, even before cast hides its prompt
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
        with tempfile.TemporaryFile("w+") as out, tempfile.TemporaryFile("w+") as err:
            try:
                proc = subprocess.Popen(
                    ["cast", *args, *self.where],
                    stdin=slave, stdout=out, stderr=err, env=self.env,
                    start_new_session=True, preexec_fn=lambda: fcntl.ioctl(slave, termios.TIOCSCTTY, 0),
                )
            finally:
                os.close(slave)
            try:
                seen, sent, deadline = b"", False, time.time() + timeout
                # Keep reading the terminal until cast exits: it waits for its prompt output to be taken.
                while proc.poll() is None:
                    if time.time() > deadline:
                        proc.kill()
                        proc.wait()
                        raise RuntimeError("cast did not finish in time")
                    if not select.select([master], [], [], 0.2)[0]:
                        continue
                    try:
                        seen = (seen + os.read(master, 1024))[-200:]
                    except OSError:
                        continue
                    if not sent and b"assword" in seen:
                        os.write(master, self.password.encode() + b"\n")
                        sent = True
            finally:
                os.close(master)
            out.seek(0)
            err.seek(0)
            return subprocess.CompletedProcess(proc.args, proc.returncode, out.read(), err.read())

    def process(self, router, max_in, min_out):
        out = self._cast(
            ["send", router, "process(uint256,uint256)", str(max_in), str(min_out), "--json", "--timeout", "120"]
        )
        if out.returncode != 0:
            raise RuntimeError(last_line(out.stderr) or "cast send failed")
        receipt = json.loads(out.stdout)
        if int(receipt.get("status", "0x0"), 16) != 1:
            raise RuntimeError(f"transaction {receipt.get('transactionHash')} reverted")
        return receipt


def last_line(text):
    lines = [l.strip() for l in text.strip().splitlines() if l.strip()]
    return lines[-1][:300] if lines else ""


def paid_out(receipt, router):
    """(tokens sold, usdt out, to developer, to stakers) from the Processed event."""
    for log in receipt.get("logs", []):
        data = log.get("data", "0x")[2:]
        topics = log.get("topics") or [None]
        if log.get("address", "").lower() == router.lower() and topics[0] == TOPIC_PROCESSED and len(data) == 256:
            return tuple(int(data[i : i + 64], 16) for i in range(0, 256, 64))
    return None


# ------------------------------------------------------------------------- cli


def log(message):
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')}  {message}", flush=True)


def describe(state, action):
    lines = [
        f"fee router holds {fmt(state['balance'], 0)} AGENX of tax",
        f"pool: {fmt(state['reserve_token'], 0)} AGENX / {fmt(state['reserve_usdt'])} USDT",
    ]
    if action[0] == "sell":
        _, amount_in, quote, min_out = action
        lines.append(f"would sell {fmt(amount_in, 0)} AGENX for about {fmt(quote)} USDT (accepting no less than {fmt(min_out)})")
        left = state["balance"] - amount_in
        if left > 0:
            lines.append(f"{fmt(left, 0)} AGENX stays for later runs (each run is capped at {state['max_batch_bps'] / 100:g}% of the pool)")
    elif action[1] is not None:
        lines.append(f"waiting: {action[2]}, {action[1]}s left")
    else:
        lines.append(f"waiting: {action[2]}")
    return lines


def cmd_status(rpc, router, args):
    state = read_state(rpc, read_static(rpc, router))
    print(f"keeper set on the contract: {state['keeper']}")
    for line in describe(state, decide(state, args.slippage_bps, int(args.min_usdt * E18))):
        print(line)
    return 0


def cmd_run(rpc, router, args):
    if not (args.account or args.keystore):
        raise SystemExit("run needs --account <keystore-name> (or --keystore <file>)")
    static = read_static(rpc, router)
    signer = Signer(rpc.url, args.account, args.keystore)
    me = signer.unlock()
    on_chain = rpc.address(router, "keeper")
    if me != on_chain:
        raise SystemExit(f"this keystore is {me} but the fee router's keeper is {on_chain}")
    log(f"keeper {me} unlocked, watching fee router {router}")

    min_usdt_wei = int(args.min_usdt * E18)
    while True:
        wait = args.poll
        try:
            state = read_state(rpc, static)
            if state["keeper"] != me:
                raise SystemExit(f"the fee router's keeper changed to {state['keeper']}; stopping")
            gas = int(rpc.call("eth_getBalance", [me, "latest"]), 16)
            if gas < LOW_GAS_WEI:
                log(f"WARNING: only {gas / E18:.4f} BNB left for gas, top up {me}")

            action = decide(state, args.slippage_bps, min_usdt_wei)
            if action[0] == "sell":
                _, amount_in, quote, min_out = action
                log(f"selling {fmt(amount_in, 0)} AGENX for about {fmt(quote)} USDT")
                receipt = signer.process(router, amount_in, min_out)
                result = paid_out(receipt, router)
                if result:
                    log(f"paid {fmt(result[2])} USDT to the developer wallet and {fmt(result[3])} USDT to stakers  tx {receipt['transactionHash']}")
                else:
                    log(f"sent  tx {receipt['transactionHash']}")
                wait = state["cooldown"] + 5
            else:
                if args.once or args.verbose:
                    log(f"nothing sent: {action[2]}")
                if action[1] is not None:
                    wait = min(action[1] + 5, args.poll)
        except SystemExit:
            raise
        except Exception as exc:  # noqa: BLE001 - one bad run must not stop the keeper
            log(f"run failed, will retry: {exc}")
        if args.once:
            return 0
        time.sleep(wait)


def main(argv=None):
    parser = argparse.ArgumentParser(description="AgenX keeper: sells the trading tax and pays it out")
    parser.add_argument("--rpc", default=os.environ.get("KEEPER_RPC_URL"), help="RPC URL (or env KEEPER_RPC_URL)")
    parser.add_argument("--fee-router", default=os.environ.get("KEEPER_FEE_ROUTER"), help="fee router address (or env KEEPER_FEE_ROUTER)")
    parser.add_argument("--slippage-bps", type=int, default=DEFAULT_SLIPPAGE_BPS, help="how far below the quote a sale may land, in 1/100 of a percent (default 100 = 1%%)")
    parser.add_argument("--min-usdt", type=float, default=DEFAULT_MIN_USDT, help="skip sales that would collect less than this many USDT (default 5)")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("status", help="show what a run would do right now; sends nothing")
    run = sub.add_parser("run", help="process the tax whenever it is due")
    run.add_argument("--account", help="name of the encrypted cast keystore to sign with")
    run.add_argument("--keystore", help="path to an encrypted keystore file, instead of --account")
    run.add_argument("--once", action="store_true", help="make one attempt and exit")
    run.add_argument("--poll", type=int, default=DEFAULT_POLL_SECONDS, help="seconds between checks when idle (default 120)")
    run.add_argument("--verbose", action="store_true", help="also log the checks where nothing was sent")
    args = parser.parse_args(argv)

    if not args.rpc:
        raise SystemExit("set KEEPER_RPC_URL or pass --rpc")
    router = (args.fee_router or "").lower()
    if not router.startswith("0x") or len(router) != 42:
        raise SystemExit("set KEEPER_FEE_ROUTER or pass --fee-router with a 0x address")
    if not 0 <= args.slippage_bps <= 1000:
        raise SystemExit("--slippage-bps must be between 0 and 1000 (10%)")
    rpc = Rpc(args.rpc)
    return (cmd_status if args.command == "status" else cmd_run)(rpc, router, args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
