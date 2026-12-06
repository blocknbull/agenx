// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IOwnable2Step {
    function acceptOwnership() external;
}

/// @title Timelock
/// @notice Owns the token, fee router and Arena. Every admin action must be
/// queued in public and can only run 48 hours later, so holders always get two
/// days' notice of any change. The delay is a constant and cannot be shortened.
contract Timelock {
    uint256 public constant DELAY = 48 hours;
    uint256 public constant GRACE = 14 days; // a queued action expires if not run within this

    address public admin; // the Safe multisig
    address public pendingAdmin;
    mapping(bytes32 => uint256) public etaOf; // action id => earliest execution time

    event Queued(bytes32 indexed id, address indexed target, uint256 value, bytes data, bytes32 salt, uint256 eta);
    event Executed(bytes32 indexed id, address indexed target, uint256 value, bytes data);
    event Cancelled(bytes32 indexed id);
    event PendingAdminSet(address indexed pendingAdmin);
    event AdminChanged(address indexed from, address indexed to);

    modifier onlyAdmin() {
        require(msg.sender == admin, "not admin");
        _;
    }

    constructor(address admin_) {
        require(admin_ != address(0), "zero admin");
        admin = admin_;
        emit AdminChanged(address(0), admin_);
    }

    receive() external payable {}

    function idOf(address target, uint256 value, bytes calldata data, bytes32 salt) public pure returns (bytes32) {
        return keccak256(abi.encode(target, value, data, salt));
    }

    function queue(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        onlyAdmin
        returns (bytes32 id)
    {
        require(target != address(0), "zero target");
        id = idOf(target, value, data, salt);
        require(etaOf[id] == 0, "already queued");
        uint256 eta = block.timestamp + DELAY;
        etaOf[id] = eta;
        emit Queued(id, target, value, data, salt, eta);
    }

    function cancel(bytes32 id) external onlyAdmin {
        require(etaOf[id] != 0, "not queued");
        delete etaOf[id];
        emit Cancelled(id);
    }

    function execute(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        payable
        onlyAdmin
        returns (bytes memory result)
    {
        bytes32 id = idOf(target, value, data, salt);
        uint256 eta = etaOf[id];
        require(eta != 0, "not queued");
        require(block.timestamp >= eta, "still locked");
        require(block.timestamp <= eta + GRACE, "expired");
        delete etaOf[id];

        bool ok;
        (ok, result) = target.call{value: value}(data);
        if (!ok) {
            // Bubble up the target's own revert reason.
            assembly {
                revert(add(result, 32), mload(result))
            }
        }
        emit Executed(id, target, value, data);
    }

    /// @notice Complete a two-step ownership handover to this timelock.
    /// Open to anyone: it can only accept ownership that was already offered.
    function acceptOwnershipOf(address target) external {
        IOwnable2Step(target).acceptOwnership();
    }

    /// @notice Changing the admin is itself a timelocked action.
    function setPendingAdmin(address newPendingAdmin) external {
        require(msg.sender == address(this), "only via timelock");
        pendingAdmin = newPendingAdmin;
        emit PendingAdminSet(newPendingAdmin);
    }

    function acceptAdmin() external {
        require(msg.sender == pendingAdmin, "not pending admin");
        emit AdminChanged(admin, msg.sender);
        admin = msg.sender;
        pendingAdmin = address(0);
    }
}
