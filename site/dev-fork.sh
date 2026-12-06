#!/usr/bin/env bash
# Local rehearsal for the site. Starts a LOCAL fork of BNB Smart Chain, deploys
# the contracts to it, and writes a configured copy of the site to .dev-site/.
# Nothing touches the real network and no key is used.
#
#   site/dev-fork.sh              mint is open (for index.html)
#   STAGE=live site/dev-fork.sh   mint finished and trading: staking is paying
#                                 out, Arena round 1 is settled, round 2 is open
#   (leave it running; Ctrl-C stops the local node)
#   then serve .dev-site/ and open  http://localhost:4173/?dev=<address>
#
# ?dev=<address> drives the page as that address through the local node, e.g. the
# real Agent ID holder 0xA506ac7069937571DC56C5f8FDa53c4A729456c6 ("alice").
#
# Real-wallet test (a wallet extension instead of ?dev=):
#   TEST_WALLET=<your test address> TEST_CHAIN_ID=1337 site/dev-fork.sh
# funds that address with fake BNB and USDT, gives it the Agent ID "tester" by
# swapping in a stand-in registry (test/mocks/LocalRegistry.sol) on this local
# node only, and switches the node to chain id 1337 at the end so nothing signed
# against it is valid on BNB Smart Chain.
set -euo pipefail

UPSTREAM="${1:-https://bsc-dataseed.bnbchain.org}"
PORT=8546
RPC="http://127.0.0.1:$PORT"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

USDT=0x55d398326f99059fF775485246999027B3197955
FACTORY=0xcA143Ce32Fe78f1f7019d7d551a6402fC5350c73
WBNB=0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c
ALICE=0xA506ac7069937571DC56C5f8FDa53c4A729456c6
BOB=0x0d4c837A175F6fe604C690d747BE34396592f85f
NOID=0x000000000000000000000000000000000000B0B0
DEPLOYER=0x00000000000000000000000000000000000D3910
MULTISIG=0x00000000000000000000000000000000000A11CE
KEEPER="${KEEPER:-0x0000000000000000000000000000000000004EE9}"
SCORER=0x0000000000000000000000000000000000005C04
ROUTER=0x10ED43C718714eb63d5aA57B78B54704E256024E
REGISTRY=0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F
MAX=115792089237316195423570985008687907853269984665640564039457584007913129639935
STAGE="${STAGE:-mint}"

# Cancun rules: later forks read a system contract each block, which the pruned
# public upstream node cannot serve, and that crashes the local node.
anvil --fork-url "$UPSTREAM" --port $PORT --hardfork cancun --auto-impersonate --no-rate-limit >"${ANVIL_LOG:-/dev/null}" 2>&1 &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do cast block-number --rpc-url $RPC >/dev/null 2>&1 && break; sleep 1; done

send() { local from=$1; shift; cast send --rpc-url $RPC --unlocked --from "$from" "$@" >/dev/null; }

TEST_WALLET="${TEST_WALLET:-}"
TEST_CHAIN_ID="${TEST_CHAIN_ID:-56}"
if [ -n "$TEST_WALLET" ]; then
  cast rpc --rpc-url $RPC anvil_setCode $REGISTRY "$(forge inspect LocalRegistry deployedBytecode)" >/dev/null
  cast rpc --rpc-url $RPC anvil_setBalance $DEPLOYER 0x8AC7230489E80000 >/dev/null
  send $DEPLOYER $REGISTRY 'set(address,string)' $ALICE alice
  send $DEPLOYER $REGISTRY 'set(address,string)' $BOB bob
  send $DEPLOYER $REGISTRY 'set(address,string)' "$TEST_WALLET" tester
  cast rpc --rpc-url $RPC anvil_setBalance "$TEST_WALLET" 0x8AC7230489E80000 >/dev/null
fi

WHALE=$(cast call --rpc-url $RPC $FACTORY 'getPair(address,address)(address)' $USDT $WBNB)
for a in $DEPLOYER $MULTISIG $KEEPER $SCORER $ALICE $BOB $NOID $WHALE; do
  cast rpc --rpc-url $RPC anvil_setBalance "$a" 0x8AC7230489E80000 >/dev/null
done
send $WHALE $USDT 'transfer(address,uint256)' $ALICE 1000ether
BOB_USDT=150ether; [ "$STAGE" = "live" ] && BOB_USDT=1000ether   # in the mint stage Bob is short of USDT
send $WHALE $USDT 'transfer(address,uint256)' $BOB $BOB_USDT
send $WHALE $USDT 'transfer(address,uint256)' $NOID 500ether
[ -n "$TEST_WALLET" ] && send $WHALE $USDT 'transfer(address,uint256)' "$TEST_WALLET" 1000ether

T0=$(cast block latest --rpc-url $RPC -f timestamp)
OWNER_MULTISIG=$MULTISIG DEV_MULTISIG=0x0000000000000000000000000000000000000D3F \
  KEEPER=$KEEPER SCORER=$SCORER \
  START_TIME=$((T0 + 120)) DEADLINE=$((T0 + 120 + ${MINT_SECONDS:-86400})) \
  forge script script/Deploy.s.sol --rpc-url $RPC --sender $DEPLOYER --unlocked --broadcast >/dev/null 2>&1

ADDRS=$(python3 -I - "$ROOT/broadcast/Deploy.s.sol/56/run-latest.json" <<'PY'
import json, sys
c = {t["contractName"]: t["contractAddress"] for t in json.load(open(sys.argv[1]))["transactions"] if t.get("transactionType") == "CREATE"}
print(c["FairMint"], c["ArenaToken"], c["AgentIdGate"], c["Arena"], c["Staking"], c["FeeRouter"], c["Timelock"], c["AgentDrop"], c["FreeMint"])
PY
)
read -r FAIR TOKEN GATE ARENA STAKING FEEROUTER TIMELOCK DROP FREE <<<"$ADDRS"
# Log queries start after the fork point so the local node answers them itself.
FROM_BLOCK=$(cast block-number --rpc-url $RPC)

# The public upstream node prunes old state, so read everything the page will
# need for these accounts now, while the fork block is still available.
for a in $ALICE $BOB $NOID; do
  cast call --rpc-url $RPC "$GATE" 'handleOf(address)(string)' "$a" >/dev/null
  cast call --rpc-url $RPC $USDT 'allowance(address,address)(uint256)' "$a" "$FAIR" >/dev/null
  cast call --rpc-url $RPC $USDT 'balanceOf(address)(uint256)' "$a" >/dev/null
done
for h in alice bob; do cast call --rpc-url $RPC $REGISTRY 'ownerOfHandle(string)(address)' $h >/dev/null; done

rm -rf .dev-site && mkdir .dev-site
cp site/*.html site/styles.css site/*.js site/*.png site/*.ico site/*.svg site/site.webmanifest .dev-site/
mkdir -p .dev-site/drops && cp site/drops/*.json .dev-site/drops/ 2>/dev/null || true
python3 -I site/configure.py --fair-mint "$FAIR" --token "$TOKEN" --gate "$GATE" --arena "$ARENA" --staking "$STAKING" --drop "$DROP" --free-mint "$FREE" \
  --from-block "$FROM_BLOCK" --rpc "$RPC" --chain-id "$TEST_CHAIN_ID" --out .dev-site >/dev/null

now() { cast block latest --rpc-url $RPC -f timestamp; }
warp_to() { cast rpc --rpc-url $RPC evm_setNextBlockTimestamp "$1" >/dev/null; cast rpc --rpc-url $RPC evm_mine >/dev/null; }

if [ "${OPEN_MINT:-1}" = "1" ] || [ "$STAGE" = "live" ]; then warp_to $((T0 + 121)); fi

if [ "$STAGE" = "live" ]; then
  # Mint, launch, trade so the tax pays stakers, then run one Arena round to the end.
  DEADLINE_TS=$((T0 + 120 + ${MINT_SECONDS:-86400}))
  for a in $ALICE $BOB; do
    send $a $USDT 'approve(address,uint256)' $FAIR $MAX
    send $a $FAIR 'mint(uint256,uint256)' 100 $MAX
  done
  warp_to $DEADLINE_TS
  send $DEPLOYER $FAIR 'finalize()'

  SWAP='swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)'
  for a in $ALICE $BOB; do send $a $USDT 'approve(address,uint256)' $ROUTER $MAX; done
  send $ALICE $ROUTER "$SWAP" 120ether 0 "[$USDT,$TOKEN]" $ALICE $MAX
  send $BOB $ROUTER "$SWAP" 120ether 0 "[$USDT,$TOKEN]" $BOB $MAX
  send $BOB $TOKEN 'transfer(address,uint256)' $NOID 8000ether   # a backer with no Agent ID
  [ -n "$TEST_WALLET" ] && send $BOB $TOKEN 'transfer(address,uint256)' "$TEST_WALLET" 10000ether
  send $BOB $TOKEN 'approve(address,uint256)' $STAKING $MAX
  send $BOB $STAKING 'stake(uint256)' 20000ether
  for _ in 1 2 3 4 5 6; do
    warp_to $(( $(now) + 601 ))
    cast send --rpc-url $RPC --unlocked --from $KEEPER $FEEROUTER 'process(uint256,uint256)' $MAX 0 >/dev/null 2>&1 || break
  done
  send $BOB $STAKING 'sync()'

  # Two rounds through the 48-hour timelock: one to settle now, one left open for entries.
  SALT=0x0000000000000000000000000000000000000000000000000000000000000000
  T1=$(now)
  S1=$((T1 + 172800 + 600)); E1=$((S1 + 3600)); S2=$((E1 + 86400)); E2=$((S2 + 7200))
  D1=$(cast calldata 'createRound(uint64,uint64,uint256,uint256)' $S1 $E1 10ether 8ether)
  D2=$(cast calldata 'createRound(uint64,uint64,uint256,uint256)' $S2 $E2 10ether 6ether)
  send $MULTISIG $TIMELOCK 'queue(address,uint256,bytes,bytes32)' $ARENA 0 "$D1" $SALT
  send $MULTISIG $TIMELOCK 'queue(address,uint256,bytes,bytes32)' $ARENA 0 "$D2" $SALT
  # A sample airdrop campaign, added through the timelock like a real one.
  printf 'address,amount\n%s,5000\n%s,2500\n%s,1000\n' "$ALICE" "$BOB" "$NOID" > .dev-site/drop-0.csv
  mkdir -p .dev-site/drops
  DROPOUT=$(python3 -I airdrop/build_list.py .dev-site/drop-0.csv --drop 0 --name "Launch repost campaign" --out .dev-site/drops)
  DROOT=$(echo "$DROPOUT" | awk '/^root:/{print $2}'); DTOTAL=$(echo "$DROPOUT" | awk '/^total:/{print $2}')
  D3=$(cast calldata 'addDrop(bytes32,uint256,uint64)' "$DROOT" "$DTOTAL" $((T1 + 172800 + 120)))
  send $MULTISIG $TIMELOCK 'queue(address,uint256,bytes,bytes32)' $DROP 0 "$D3" $SALT
  warp_to $((T1 + 172800 + 60))
  send $MULTISIG $TIMELOCK 'execute(address,uint256,bytes,bytes32)' $ARENA 0 "$D1" $SALT
  send $MULTISIG $TIMELOCK 'execute(address,uint256,bytes,bytes32)' $ARENA 0 "$D2" $SALT
  send $MULTISIG $TIMELOCK 'execute(address,uint256,bytes,bytes32)' $DROP 0 "$D3" $SALT
  for a in $ALICE $BOB; do send $a $USDT 'approve(address,uint256)' $ARENA $MAX; done
  send $ALICE $ARENA 'enter(uint256,address)' 1 0x0000000000000000000000000000000000000000
  send $BOB $ARENA 'enter(uint256,address)' 1 $ALICE
  send $NOID $TOKEN 'approve(address,uint256)' $ARENA $MAX
  send $NOID $ARENA 'back(uint256,address,uint256)' 1 $ALICE 3000ether
  send $ALICE $USDT 'approve(address,uint256)' $ARENA 0     # so the page shows the approve step
  send $NOID $TOKEN 'approve(address,uint256)' $ARENA 0
  warp_to $((E1 + 60))
  # A stand-in scoring report, published with the site, whose hash goes on-chain.
  mkdir -p .dev-site/reports
  python3 -I - "$ALICE" "$BOB" > .dev-site/reports/round-1.json <<'PY'
import json, sys
alice, bob = (a.lower() for a in sys.argv[1:3])
report = {"rule": "pnl-v1", "round_id": 1, "winner": alice, "results": [
    {"agent": alice, "pnl_usdt": "4.210000", "trades": 3},
    {"agent": bob, "pnl_usdt": "-1.870000", "trades": 2}]}
sys.stdout.write(json.dumps(report, sort_keys=True, separators=(",", ":")))
PY
  send $SCORER $ARENA 'settle(uint256,address,uint256,bytes32)' 1 $ALICE 0 0x$(shasum -a 256 .dev-site/reports/round-1.json | awk '{print $1}')
  send $BOB $ARENA 'enter(uint256,address)' 2 0x0000000000000000000000000000000000000000
  for a in $ALICE $BOB $NOID; do
    cast call --rpc-url $RPC $USDT 'allowance(address,address)(uint256)' "$a" "$ARENA" >/dev/null
  done
fi

if [ "$TEST_CHAIN_ID" != "56" ]; then cast rpc --rpc-url $RPC anvil_setChainId "$TEST_CHAIN_ID" >/dev/null; fi
[ -n "$TEST_WALLET" ] && echo "test wallet $TEST_WALLET: 10 BNB, 1000 USDT, Agent ID \"tester\"; network: RPC $RPC, chain id $TEST_CHAIN_ID"
echo "READY ($STAGE)  mint $FAIR  token $TOKEN  arena $ARENA  staking $STAKING"
echo "holders: alice $ALICE  bob $BOB   no Agent ID: $NOID"
wait $ANVIL_PID
