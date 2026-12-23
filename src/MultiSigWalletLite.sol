// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title MultiSigWalletLite
/// @notice Minimal m-of-n multisignature wallet: owners submit transactions,
///         confirm or revoke confirmations, and anyone may execute once the
///         confirmation threshold is met.
/// @dev Written from scratch, no external dependencies. Not audited.
///      Deliberately small: fixed owner set (no add/remove owner), no
///      signature-based (off-chain) approvals, no batching.
contract MultiSigWalletLite {
    struct Transaction {
        address to;
        uint256 value;
        bytes data;
        bool executed;
        uint256 confirmations;
    }

    address[] public owners;
    mapping(address => bool) public isOwner;
    uint256 public immutable threshold;

    Transaction[] public transactions;
    /// txId => owner => confirmed?
    mapping(uint256 => mapping(address => bool)) public hasConfirmed;

    event Deposit(address indexed sender, uint256 amount);
    event Submit(uint256 indexed txId, address indexed owner, address indexed to, uint256 value);
    event Confirm(uint256 indexed txId, address indexed owner);
    event Revoke(uint256 indexed txId, address indexed owner);
    event Execute(uint256 indexed txId);

    error NotOwner();
    error InvalidThreshold();
    error DuplicateOwner(address owner);
    error ZeroAddress();
    error TxDoesNotExist(uint256 txId);
    error AlreadyExecuted(uint256 txId);
    error AlreadyConfirmed(uint256 txId);
    error NotConfirmed(uint256 txId);
    error ThresholdNotMet(uint256 have, uint256 need);
    error ExecutionFailed(uint256 txId);

    modifier onlyOwner() {
        if (!isOwner[msg.sender]) revert NotOwner();
        _;
    }

    modifier txExists(uint256 txId) {
        if (txId >= transactions.length) revert TxDoesNotExist(txId);
        _;
    }

    modifier notExecuted(uint256 txId) {
        if (transactions[txId].executed) revert AlreadyExecuted(txId);
        _;
    }

    constructor(address[] memory owners_, uint256 threshold_) {
        if (threshold_ == 0 || threshold_ > owners_.length) revert InvalidThreshold();
        for (uint256 i = 0; i < owners_.length; i++) {
            address owner = owners_[i];
            if (owner == address(0)) revert ZeroAddress();
            if (isOwner[owner]) revert DuplicateOwner(owner);
            isOwner[owner] = true;
            owners.push(owner);
        }
        threshold = threshold_;
    }

    receive() external payable {
        emit Deposit(msg.sender, msg.value);
    }

    function ownerCount() external view returns (uint256) {
        return owners.length;
    }

    function transactionCount() external view returns (uint256) {
        return transactions.length;
    }

    /// @notice Propose a transaction. Submitting does NOT auto-confirm;
    ///         the submitter still calls confirm() explicitly.
    function submit(address to, uint256 value, bytes calldata data)
        external
        onlyOwner
        returns (uint256 txId)
    {
        if (to == address(0)) revert ZeroAddress();
        txId = transactions.length;
        transactions.push(
            Transaction({to: to, value: value, data: data, executed: false, confirmations: 0})
        );
        emit Submit(txId, msg.sender, to, value);
    }

    function confirm(uint256 txId) external onlyOwner txExists(txId) notExecuted(txId) {
        if (hasConfirmed[txId][msg.sender]) revert AlreadyConfirmed(txId);
        hasConfirmed[txId][msg.sender] = true;
        transactions[txId].confirmations += 1;
        emit Confirm(txId, msg.sender);
    }

    function revoke(uint256 txId) external onlyOwner txExists(txId) notExecuted(txId) {
        if (!hasConfirmed[txId][msg.sender]) revert NotConfirmed(txId);
        hasConfirmed[txId][msg.sender] = false;
        transactions[txId].confirmations -= 1;
        emit Revoke(txId, msg.sender);
    }

    /// @notice Execute once `threshold` confirmations are in. Callable by
    ///         anyone: the authorisation is the confirmations, not the caller.
    /// @dev Marked executed before the external call (reentrancy guard); if
    ///      the call fails the whole transaction reverts, so it stays pending
    ///      and can be retried (e.g. after funding the wallet).
    function execute(uint256 txId) external txExists(txId) notExecuted(txId) {
        Transaction storage txn = transactions[txId];
        if (txn.confirmations < threshold) {
            revert ThresholdNotMet(txn.confirmations, threshold);
        }
        txn.executed = true;
        (bool ok,) = txn.to.call{value: txn.value}(txn.data);
        if (!ok) revert ExecutionFailed(txId);
        emit Execute(txId);
    }
}
