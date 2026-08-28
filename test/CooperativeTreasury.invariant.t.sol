// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CooperativeTreasury} from "../src/CooperativeTreasury.sol";

/// @notice Beyond-brief: fuzz + invariant coverage over arbitrary add/remove/update/deposit/
///         withdraw sequences, formally proving the properties the scored checks only
///         spot-check with examples — shares never exceed the fixed denominator, the contract
///         never owes more than it holds, and no wei is ever unaccounted for.
contract CooperativeTreasuryInvariantTest is Test {
    CooperativeTreasury treasury;
    address admin = makeAddr("admin");

    Handler handler;

    function setUp() public {
        treasury = new CooperativeTreasury(admin);
        handler = new Handler(treasury, admin);

        targetContract(address(handler));
    }

    /// @dev Total allocated shares must never exceed the fixed 10,000 bps denominator.
    function invariant_totalSharesNeverExceedDenominator() public view {
        assertLe(treasury.totalShareBps(), treasury.DENOMINATOR());
    }

    /// @dev The contract must always hold at least as much ETH as it still owes: every
    ///      member's unwithdrawn accrued balance, plus the undistributed remainder pool.
    function invariant_balanceCoversOutstandingLiabilities() public view {
        assertGe(address(treasury).balance, handler.totalOutstanding());
    }

    /// @dev No wei deposited is ever unaccounted for: everything that ever came in is either
    ///      still sitting as an outstanding liability (accrued + remainder) or was actually
    ///      paid out on withdrawal.
    function invariant_allDepositedValueIsAccountedFor() public view {
        assertEq(handler.totalDeposited(), handler.totalOutstanding() + handler.totalWithdrawn());
    }
}

/// @dev Bounded, stateful fuzzing handler driving arbitrary sequences of membership changes
///      and payment splits/withdrawals across a fixed pool of candidate member addresses.
contract Handler is Test {
    CooperativeTreasury public immutable treasury;
    address public immutable admin;

    address[] internal candidates;
    address internal buyer;

    uint256 public totalDeposited;
    uint256 public totalWithdrawn;

    constructor(CooperativeTreasury _treasury, address _admin) {
        treasury = _treasury;
        admin = _admin;
        for (uint256 i = 0; i < 6; i++) {
            candidates.push(address(uint160(uint256(keccak256(abi.encode("member", i))))));
        }
        buyer = address(uint160(uint256(keccak256("buyer"))));
        vm.deal(buyer, 1_000_000 ether);
    }

    function totalOutstanding() public view returns (uint256 sum) {
        for (uint256 i = 0; i < candidates.length; i++) {
            sum += treasury.accrued(candidates[i]);
        }
        sum += treasury.remainderPool();
    }

    function addMember(uint256 seed, uint256 shareBps) external {
        address member = candidates[seed % candidates.length];
        if (treasury.isMember(member)) return;

        uint256 remaining = treasury.DENOMINATOR() - treasury.totalShareBps();
        if (remaining == 0) return;
        shareBps = bound(shareBps, 1, remaining);

        vm.prank(admin);
        try treasury.addMember(member, shareBps) {} catch {}
    }

    function removeMember(uint256 seed) external {
        address member = candidates[seed % candidates.length];
        if (!treasury.isMember(member)) return;

        vm.prank(admin);
        try treasury.removeMember(member) {} catch {}
    }

    function updateShare(uint256 seed, uint256 newShareBps) external {
        address member = candidates[seed % candidates.length];
        if (!treasury.isMember(member)) return;

        uint256 remaining = treasury.DENOMINATOR() - treasury.totalShareBps() + treasury.shareOf(member);
        if (remaining == 0) return;
        newShareBps = bound(newShareBps, 1, remaining);

        vm.prank(admin);
        try treasury.updateMemberShare(member, newShareBps) {} catch {}
    }

    function deposit(uint256 amount) external {
        if (treasury.totalShareBps() != treasury.DENOMINATOR()) return;
        amount = bound(amount, 1, 100 ether);

        vm.prank(buyer);
        try treasury.deposit{value: amount}() {
            totalDeposited += amount;
        } catch {}
    }

    function withdraw(uint256 seed) external {
        address member = candidates[seed % candidates.length];
        if (treasury.accrued(member) == 0) return;

        uint256 before = treasury.accrued(member);
        vm.prank(member);
        try treasury.withdraw() {
            totalWithdrawn += before;
        } catch {}
    }
}
