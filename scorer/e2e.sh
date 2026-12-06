#!/usr/bin/env bash
# End-to-end rehearsal on a LOCAL fork of BNB Smart Chain. Nothing is sent to
# the real network and no private key is used: the local node impersonates
# every sender (--auto-impersonate, --unlocked).
#
#   deploy -> mint -> launch -> Arena round with real PancakeSwap trades
#   -> scorer computes the winner -> settle -> check the result on-chain
#
# Usage: scorer/e2e.sh [upstream-rpc]     (run from the repo root)
set -euo pipefail

UPSTREAM="${1:-https://bsc-dataseed.bnbchain.org}"
PORT=8546
RPC="http://127.0.0.1:$PORT"
WORK="${E2E_WORKDIR:-$(mktemp -d)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

USDT=0x55d398326f99059fF775485246999027B3197955
ROUTER=0x10ED43C718714eb63d5aA57B78B54704E256024E
FACTORY=0xcA143Ce32Fe78f1f7019d7d551a6402fC5350c73
WBNB=0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c
# Real Agent ID holders ("alice", "bob"), impersonated locally.
ALICE=0xA506ac7069937571DC56C5f8FDa53c4A729456c6
BOB=0x0d4c837A175F6fe604C690d747BE34396592f85f
# Arbitrary local-only role addresses.
DEPLOYER=0x00000000000000000000000000000000000D3910
MULTISIG=0x00000000000000000000000000000000000A11CE
DEV=0x0000000000000000000000000000000000000D3F
KEEPER=0x0000000000000000000000000000000000004EE9
SCORER=0x0000000000000000000000000000000000005C04
MAX=115792089237316195423570985008687907853269984665640564039457584007913129639935

anvil --fork-url "$UPSTREAM" --port $PORT --hardfork cancun --auto-impersonate --no-rate-limit >"$WORK/anvil.log" 2>&1 &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do cast block-number --rpc-url $RPC >/dev/null 2>&1 && break; sleep 1; done

send() { local from=$1; shift; cast send --rpc-url $RPC --unlocked --from "$from" "$@" >/dev/null; }
call() { cast call --rpc-url $RPC "$@"; }
now() { cast block latest --rpc-url $RPC -f timestamp; }
warp_to() { cast rpc --rpc-url $RPC evm_setNextBlockTimestamp "$1" >/dev/null; cast rpc --rpc-url $RPC evm_mine >/dev/null; }
num() { awk '{print $1}'; }

echo "== fund local accounts"
WHALE=$(call $FACTORY 'getPair(address,address)(address)' $USDT $WBNB)
for a in $DEPLOYER $MULTISIG $SCORER $ALICE $BOB $WHALE; do
  cast rpc --rpc-url $RPC anvil_setBalance "$a" 0x8AC7230489E80000 >/dev/null # 10 BNB
done
send $WHALE $USDT 'transfer(address,uint256)' $ALICE 1000ether
send $WHALE $USDT 'transfer(address,uint256)' $BOB 1000ether

echo "== deploy with the real deploy script"
T0=$(now)
OWNER_MULTISIG=$MULTISIG DEV_MULTISIG=$DEV KEEPER=$KEEPER SCORER=$SCORER \
  START_TIME=$((T0 + 600)) DEADLINE=$((T0 + 1800)) \
  forge script script/Deploy.s.sol --rpc-url $RPC --sender $DEPLOYER --unlocked --broadcast >"$WORK/deploy.log" 2>&1 \
  || { tail -20 "$WORK/deploy.log"; exit 1; }

# Start log queries after the fork point so they are answered locally.
FROM_BLOCK=$(cast block-number --rpc-url $RPC)
python3 -I - "$ROOT/broadcast/Deploy.s.sol/56/run-latest.json" "$WORK/config.json" "$USDT" "$FROM_BLOCK" <<'PY'
import json, sys
run, out, usdt, from_block = sys.argv[1:5]
created = {}
for tx in json.load(open(run))["transactions"]:
    if tx.get("transactionType") == "CREATE":
        created[tx["contractName"]] = tx["contractAddress"]
cfg = {"timelock": created["Timelock"], "arena": created["Arena"], "token": created["ArenaToken"], "usdt": usdt,
       "fee_router": created["FeeRouter"], "fair_mint": created["FairMint"],
       "from_block": int(from_block), "log_chunk": 2000, "swap_fee_bps": 25}
json.dump(cfg, open(out, "w"), indent=2)
PY
cfgget() { python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$WORK/config.json" "$1"; }
ARENA=$(cfgget arena); TOKEN=$(cfgget token); FAIR=$(cfgget fair_mint)
PAIR=$(call $FACTORY 'getPair(address,address)(address)' $TOKEN $USDT)
python3 -I -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['pair']=sys.argv[2]; json.dump(c,open(p,'w'),indent=2)" "$WORK/config.json" "$PAIR"
echo "   arena $ARENA  token $TOKEN  pair $PAIR"

echo "== mint and launch"
warp_to $((T0 + 600))
for a in $ALICE $BOB; do
  send $a $USDT 'approve(address,uint256)' $FAIR $MAX
  send $a $FAIR 'mint(uint256,uint256)' 100 $MAX
done
warp_to $((T0 + 1800))
send $DEPLOYER $FAIR 'finalize()'
[ "$(call $TOKEN 'tradingEnabled()(bool)')" = "true" ] || { echo "launch failed"; exit 1; }

echo "== create an Arena round and enter"
# Rounds go through the 48-hour timelock: queue, wait, execute.
TIMELOCK=$(cfgget timelock)
SALT=0x0000000000000000000000000000000000000000000000000000000000000000
T1=$(now)
START=$((T1 + 172800 + 600)); END=$((START + 7200))
DATA=$(cast calldata 'createRound(uint64,uint64,uint256,uint256)' $START $END 10ether 8ether)
send $MULTISIG $TIMELOCK 'queue(address,uint256,bytes,bytes32)' $ARENA 0 "$DATA" $SALT
warp_to $((T1 + 172800 + 60))
send $MULTISIG $TIMELOCK 'execute(address,uint256,bytes,bytes32)' $ARENA 0 "$DATA" $SALT
for a in $ALICE $BOB; do
  send $a $USDT 'approve(address,uint256)' $ARENA $MAX
  send $a $USDT 'approve(address,uint256)' $ROUTER $MAX
  send $a $TOKEN 'approve(address,uint256)' $ROUTER $MAX
done
send $ALICE $ARENA 'enter(uint256,address)' 1 0x0000000000000000000000000000000000000000
send $BOB $ARENA 'enter(uint256,address)' 1 $ALICE

echo "== trade during the round: Alice buys low and sells high, Bob buys the top"
warp_to $((START + 60))
SWAP='swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)'
A0=$(call $TOKEN 'balanceOf(address)(uint256)' $ALICE | num)
send $ALICE $ROUTER "$SWAP" 50ether 0 "[$USDT,$TOKEN]" $ALICE $MAX
A1=$(call $TOKEN 'balanceOf(address)(uint256)' $ALICE | num)
send $BOB $ROUTER "$SWAP" 50ether 0 "[$USDT,$TOKEN]" $BOB $MAX
BOUGHT=$(python3 -I -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" "$A0" "$A1")
echo "   alice bought $BOUGHT wei; selling it back"
cast send --rpc-url $RPC --unlocked --from $ALICE $ROUTER "$SWAP" "$BOUGHT" 0 "[$TOKEN,$USDT]" $ALICE $MAX 2>&1 | grep -E "^status|^blockNumber|rror" || true
A2=$(call $TOKEN 'balanceOf(address)(uint256)' $ALICE | num)
[ "$A2" = "$A0" ] || { echo "Alice's sell did not go through: balance $A2, expected $A0"; exit 1; }

# Run the clock out, mining a block a minute so the final hour has price samples.
cast rpc --rpc-url $RPC anvil_mine 0x7D 0x3C >/dev/null # 125 blocks, 60 s apart
[ "$(now)" -ge "$END" ] || { echo "round did not end"; exit 1; }

echo "== score"
SCORER_RPC_URL=$RPC python3 -I scorer/score.py --config "$WORK/config.json" pending
SCORER_RPC_URL=$RPC python3 -I scorer/score.py --config "$WORK/config.json" score --round 1 --out "$WORK/reports"

REPORT="$WORK/reports/round-1.json"
WINNER=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['winner'])" "$REPORT")
MINOUT=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['min_burn_out'])" "$REPORT")
EVIDENCE=0x$(shasum -a 256 "$REPORT" | awk '{print $1}')

echo "== settle (locally impersonated scorer) and verify on-chain"
DEV_BEFORE=$(call $USDT 'balanceOf(address)(uint256)' $DEV | num)
send $SCORER $ARENA 'settle(uint256,address,uint256,bytes32)' 1 "$WINNER" "$MINOUT" "$EVIDENCE"
DEV_AFTER=$(call $USDT 'balanceOf(address)(uint256)' $DEV | num)
ROUND=$(call $ARENA 'rounds(uint256)(uint64,uint64,uint8,uint32,uint256,uint256,uint256,uint256,address,uint256,uint256,bool,bytes32)' 1)
STATE=$(echo "$ROUND" | sed -n 3p); ONCHAIN_WINNER=$(echo "$ROUND" | sed -n 9p); ONCHAIN_EVIDENCE=$(echo "$ROUND" | sed -n 13p)

lc() { tr '[:upper:]' '[:lower:]'; }
fail=0
check() { if [ "$2" = "$3" ]; then echo "   ok   $1"; else echo "   FAIL $1: got '$2', want '$3'"; fail=1; fi; }
check "round is settled" "$STATE" "2"
check "scorer picked Alice" "$(echo "$WINNER" | lc)" "$(echo $ALICE | lc)"
check "on-chain winner matches the report" "$(echo "$ONCHAIN_WINNER" | lc)" "$(echo "$WINNER" | lc)"
check "on-chain evidence is the report hash" "$ONCHAIN_EVIDENCE" "$EVIDENCE"
check "developer was paid 10% of 20 USDT in fees" "$(python3 -I -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" "$DEV_BEFORE" "$DEV_AFTER")" "2000000000000000000"
send $ALICE $ARENA 'claimAgentPrize(uint256)' 1 && echo "   ok   winner claimed the prize"
[ $fail -eq 0 ] && echo "E2E PASSED (work dir: $WORK)" || { echo "E2E FAILED (work dir: $WORK)"; exit 1; }
