// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MultiSigWalletLite} from "../src/MultiSigWalletLite.sol";

/// @notice Minimal Foundry cheatcode interface (subset actually used),
///         so this repo needs no forge-std dependency.
interface Vm {
    function prank(address msgSender) external;
    function deal(address account, uint256 newBalance) external;
    function expectRevert(bytes4 revertData) external;
    function expectRevert(bytes calldata revertData) external;
}

abstract contract MiniTest {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function assertEq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, what);
    }

    function assertTrue(bool cond, string memory what) internal pure {
        require(cond, what);
    }
}

/// @notice Call target used to prove arbitrary calldata execution works.
contract Counter {
    uint256 public count;
    address public lastCaller;

    function bump(uint256 by) external payable {
        count += by;
        lastCaller = msg.sender;
    }

    function alwaysReverts() external pure {
        revert("nope");
    }
}

contract MultiSigWalletLiteTest is MiniTest {
    MultiSigWalletLite internal wallet;
    Counter internal counter;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA401);
    address internal outsider = address(0xDEAD);
    address internal recipient = address(0xBEEF);

    function setUp() public {
        address[] memory owners = new address[](3);
        owners[0] = alice;
        owners[1] = bob;
        owners[2] = carol;
        wallet = new MultiSigWalletLite(owners, 2); // 2-of-3
        counter = new Counter();
        vm.deal(address(wallet), 10 ether);
    }

    function _submitEthTransfer() internal returns (uint256 txId) {
        vm.prank(alice);
        txId = wallet.submit(recipient, 1 ether, "");
    }

    // --- Happy path ---------------------------------------------------------

    function test_FullFlowSubmitConfirmExecute() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        wallet.confirm(txId);
        vm.prank(bob);
        wallet.confirm(txId);

        uint256 before = recipient.balance;
        wallet.execute(txId); // anyone may execute once threshold is met
        assertEq(recipient.balance - before, 1 ether, "recipient paid");
        (,,, bool executed, uint256 confs) = wallet.transactions(txId);
        assertTrue(executed, "marked executed");
        assertEq(confs, 2, "two confirmations recorded");
    }

    function test_ExecuteArbitraryCalldataWithValue() public {
        bytes memory data = abi.encodeCall(Counter.bump, (7));
        vm.prank(bob);
        uint256 txId = wallet.submit(address(counter), 0.5 ether, data);
        vm.prank(bob);
        wallet.confirm(txId);
        vm.prank(carol);
        wallet.confirm(txId);
        wallet.execute(txId);
        assertEq(counter.count(), 7, "calldata ran");
        assertEq(address(counter).balance, 0.5 ether, "value forwarded");
        assertTrue(counter.lastCaller() == address(wallet), "wallet was caller");
    }

    function test_ReceiveEth() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(wallet).call{value: 1 ether}("");
        assertTrue(ok, "receive ok");
        assertEq(address(wallet).balance, 11 ether, "balance grew");
    }

    // --- Quorum failures ----------------------------------------------------

    function test_ExecuteBelowThresholdReverts() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        wallet.confirm(txId); // only 1 of 2 needed
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.ThresholdNotMet.selector, 1, 2));
        wallet.execute(txId);
    }

    function test_ExecuteWithZeroConfirmationsReverts() public {
        uint256 txId = _submitEthTransfer();
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.ThresholdNotMet.selector, 0, 2));
        wallet.execute(txId);
    }

    function test_RevokeDropsBelowThreshold() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        wallet.confirm(txId);
        vm.prank(bob);
        wallet.confirm(txId);
        vm.prank(bob);
        wallet.revoke(txId);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.ThresholdNotMet.selector, 1, 2));
        wallet.execute(txId);
        // Re-confirming after revoke restores executability.
        vm.prank(bob);
        wallet.confirm(txId);
        wallet.execute(txId);
        assertEq(recipient.balance, 1 ether, "paid after re-confirm");
    }

    // --- Access control & state guards --------------------------------------

    function test_NonOwnerCannotSubmitOrConfirm() public {
        vm.prank(outsider);
        vm.expectRevert(MultiSigWalletLite.NotOwner.selector);
        wallet.submit(recipient, 1 ether, "");

        uint256 txId = _submitEthTransfer();
        vm.prank(outsider);
        vm.expectRevert(MultiSigWalletLite.NotOwner.selector);
        wallet.confirm(txId);
    }

    function test_DoubleConfirmReverts() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        wallet.confirm(txId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.AlreadyConfirmed.selector, txId));
        wallet.confirm(txId);
    }

    function test_RevokeWithoutConfirmReverts() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.NotConfirmed.selector, txId));
        wallet.revoke(txId);
    }

    function test_CannotExecuteTwice() public {
        uint256 txId = _submitEthTransfer();
        vm.prank(alice);
        wallet.confirm(txId);
        vm.prank(bob);
        wallet.confirm(txId);
        wallet.execute(txId);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.AlreadyExecuted.selector, txId));
        wallet.execute(txId);
    }

    function test_FailedExecutionStaysPendingAndRetryable() public {
        bytes memory data = abi.encodeCall(Counter.alwaysReverts, ());
        vm.prank(alice);
        uint256 txId = wallet.submit(address(counter), 0, data);
        vm.prank(alice);
        wallet.confirm(txId);
        vm.prank(bob);
        wallet.confirm(txId);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.ExecutionFailed.selector, txId));
        wallet.execute(txId);
        (,,, bool executed,) = wallet.transactions(txId);
        assertTrue(!executed, "still pending after failed call");
    }

    function test_ConfirmNonexistentTxReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.TxDoesNotExist.selector, 999));
        wallet.confirm(999);
    }

    // --- Constructor validation ---------------------------------------------

    function test_ConstructorRejectsBadThreshold() public {
        address[] memory owners = new address[](2);
        owners[0] = alice;
        owners[1] = bob;
        vm.expectRevert(MultiSigWalletLite.InvalidThreshold.selector);
        new MultiSigWalletLite(owners, 3);
        vm.expectRevert(MultiSigWalletLite.InvalidThreshold.selector);
        new MultiSigWalletLite(owners, 0);
    }

    function test_ConstructorRejectsDuplicateOwner() public {
        address[] memory owners = new address[](2);
        owners[0] = alice;
        owners[1] = alice;
        vm.expectRevert(abi.encodeWithSelector(MultiSigWalletLite.DuplicateOwner.selector, alice));
        new MultiSigWalletLite(owners, 1);
    }
}
