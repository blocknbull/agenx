// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Season2Mint} from "../src/Season2Mint.sol";

interface S2Vm {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envUint(string calldata name) external view returns (uint256);
}

/// @title DeploySeason2
/// @notice Deploys the Season 2 sale on BNB Smart Chain with the terms the
/// owner confirmed on 14 Dec 2026 (100,000 AGENX a share to match the market after the
/// first mint opened, 20,000 shares, no free shares), in four weekly rounds. It only deploys: the contract cannot take a
/// mint until the Timelock has exempted it from the trade tax and sent it the
/// AGENX, and each of those waits 48 hours after it is queued.
///
/// Dry run (sends nothing):
///   START_TIME=<unix seconds> forge script script/DeploySeason2.s.sol --rpc-url <bsc rpc> --sender <deployer>
/// Real run: add `--account <keystore name> --broadcast`. Use an encrypted
/// keystore (`cast wallet import`); never put a private key in an env var or file.
contract DeploySeason2 {
    S2Vm private constant vm = S2Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    // Live AgenX contracts, read back from FairMint on 11 Dec 2026.
    address public constant TOKEN = 0x911f646a2D32Ac424f33caCab20D4d0c836B17a5;
    address public constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address public constant GATE = 0x7d1552b088B5B43c1b19443f482312e460e69AAc;
    address public constant PAIR = 0x961B6e7aEF0888FCe16fCd4Aa90aDFa9fa7fF144;
    address public constant DEV = 0xCD3642Fa8752C79199cDC209302206d4F0Fbab04;
    address public constant ARENA = 0xbFF6c40a1408Fc5c34e5D8c7524CA76d9054D1Ea;
    address public constant TIMELOCK = 0x9dd3d56959A4090a9c29AfBEeD0CF09854243655;

    uint256 public constant PRICE = 0.2e18; // USDT a share
    uint256 public constant TOKENS_PER_SHARE = 100_000e18;
    uint256 public constant LP_TOKENS_PER_SHARE = 60_000e18;
    uint256 public constant TOTAL_SHARES = 20_000;
    uint256 public constant FREE_SHARES = 0;
    uint256 public constant MAX_SHARES_PER_AGENT = 1_000;
    uint256 public constant ROUND_LENGTH = 7 days;
    uint256 public constant ROUNDS = 4;
    uint256 public constant TIMELOCK_DELAY = 48 hours;

    event Deployed(address season2, uint256 startTime, uint256 deadline, uint256 tokensNeeded);

    function run() external returns (Season2Mint season2) {
        uint256 start = vm.envUint("START_TIME");
        // The tokens cannot arrive sooner than the timelock delay.
        require(start >= block.timestamp + TIMELOCK_DELAY, "start is inside the timelock delay");

        vm.startBroadcast();
        season2 = new Season2Mint(
            TOKEN,
            USDT,
            GATE,
            PAIR,
            DEV,
            ARENA,
            TIMELOCK,
            Season2Mint.Terms(
                start, ROUND_LENGTH, ROUNDS, PRICE, TOKENS_PER_SHARE, LP_TOKENS_PER_SHARE, TOTAL_SHARES, FREE_SHARES, MAX_SHARES_PER_AGENT
            )
        );
        vm.stopBroadcast();
        emit Deployed(address(season2), start, season2.deadline(), season2.tokensNeeded());
    }
}
