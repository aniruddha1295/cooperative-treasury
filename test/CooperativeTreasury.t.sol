// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CooperativeTreasury} from "../src/CooperativeTreasury.sol";

contract CooperativeTreasuryTest is Test {
    CooperativeTreasury treasury;

    address admin = makeAddr("admin");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address buyer = makeAddr("buyer");
    address stranger = makeAddr("stranger");

    function setUp() public {
        treasury = new CooperativeTreasury(admin);
        vm.deal(buyer, 100 ether);
    }

    function _fullyAllocate3() internal {
        vm.startPrank(admin);
        treasury.addMember(alice, 5_000); // 50%
        treasury.addMember(bob, 3_000); // 30%
        treasury.addMember(carol, 2_000); // 20%
        vm.stopPrank();
    }

    // ── Check 1: Shares read from an on-chain, updatable member table ──────────────────────

    function test_check1_shareTableIsUpdatableAfterDeployment() public {
        vm.prank(admin);
        treasury.addMember(alice, 10_000);
        assertEq(treasury.shareOf(alice), 10_000);

        vm.prank(admin);
        treasury.updateMemberShare(alice, 7_000);
        assertEq(treasury.shareOf(alice), 7_000, "share must be updatable post-deployment");
    }

    function test_check1_splitReadsCurrentShareNotDeployTimeSnapshot() public {
        vm.prank(admin);
        treasury.addMember(alice, 10_000);

        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);
        assertEq(treasury.accrued(alice), 10 ether);

        // Reduce alice's share; the *next* split must reflect the new share, not the original.
        vm.prank(admin);
        treasury.updateMemberShare(alice, 5_000);
        vm.prank(admin);
        treasury.addMember(bob, 5_000);

        vm.prank(buyer);
        (ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);
        assertEq(treasury.accrued(alice), 10 ether + 5 ether, "second split must use the updated share");
        assertEq(treasury.accrued(bob), 5 ether);
    }

    // ── Check 2: Payouts reach only currently registered members ───────────────────────────

    function test_check2_removedMemberGetsNothingFromSplitAfterRemoval() public {
        _fullyAllocate3();

        vm.prank(admin);
        treasury.removeMember(carol);
        // carol's freed 20% must be reallocated before the pool can be fully allocated again.
        vm.prank(admin);
        treasury.updateMemberShare(alice, 6_000);
        vm.prank(admin);
        treasury.updateMemberShare(bob, 4_000);

        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);

        assertEq(treasury.accrued(carol), 0, "removed member must not accrue anything from a post-removal split");
        assertEq(treasury.accrued(alice), 6 ether);
        assertEq(treasury.accrued(bob), 4 ether);
    }

    function test_check2_memberJoiningMidCycleOnlyGetsFutureSplits() public {
        vm.prank(admin);
        treasury.addMember(alice, 10_000);

        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);
        assertEq(treasury.accrued(alice), 10 ether);

        // Bob joins mid-cycle, taking half of alice's share.
        vm.prank(admin);
        treasury.updateMemberShare(alice, 5_000);
        vm.prank(admin);
        treasury.addMember(bob, 5_000);

        assertEq(treasury.accrued(bob), 0, "a member who just joined must have no retroactive accrual");

        vm.prank(buyer);
        (ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);
        assertEq(treasury.accrued(bob), 5 ether, "bob only shares in splits after joining");
        assertEq(treasury.accrued(alice), 10 ether + 5 ether);
    }

    // ── Check 3: Member add/remove is admin-gated ───────────────────────────────────────────

    function test_check3_onlyAdminCanAddMember() public {
        vm.prank(stranger);
        vm.expectRevert();
        treasury.addMember(alice, 10_000);
    }

    function test_check3_onlyAdminCanRemoveMember() public {
        vm.prank(admin);
        treasury.addMember(alice, 10_000);

        vm.prank(stranger);
        vm.expectRevert();
        treasury.removeMember(alice);
    }

    function test_check3_onlyAdminCanUpdateShare() public {
        vm.prank(admin);
        treasury.addMember(alice, 10_000);

        vm.prank(stranger);
        vm.expectRevert();
        treasury.updateMemberShare(alice, 5_000);
    }

    // ── Check 4: Members withdraw their own share (pull, not push) ─────────────────────────

    function test_check4_depositCreditsBalanceWithoutSendingValue() public {
        _fullyAllocate3();

        uint256 aliceBalBefore = alice.balance;
        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);

        assertEq(alice.balance, aliceBalBefore, "deposit must not directly transfer ETH to members");
        assertEq(treasury.accrued(alice), 5 ether, "deposit must credit the accrued balance instead");
    }

    function test_check4_withdrawActuallyPaysTheCaller() public {
        _fullyAllocate3();
        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);

        uint256 balBefore = alice.balance;
        vm.prank(alice);
        treasury.withdraw();
        assertEq(alice.balance, balBefore + 5 ether);
        assertEq(treasury.accrued(alice), 0);
    }

    // ── Check 5: Rounding remainder is accounted for ────────────────────────────────────────

    function test_check5_remainderFromUnevenSplitIsCarriedNotLost() public {
        _fullyAllocate3(); // 50/30/20 of an odd wei amount will not divide evenly

        uint256 amount = 10 wei; // deliberately tiny + not cleanly divisible by these bps
        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: amount}(abi.encodeWithSignature("deposit()"));
        require(ok);

        uint256 totalAccrued = treasury.accrued(alice) + treasury.accrued(bob) + treasury.accrued(carol);
        uint256 remainder = treasury.remainderPool();

        assertEq(totalAccrued + remainder, amount, "every wei must be accounted for: accrued + remainder pool");
    }

    function test_check5_carriedRemainderIsIncludedInNextSplit() public {
        _fullyAllocate3();

        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 7 wei}(abi.encodeWithSignature("deposit()"));
        require(ok);
        uint256 remainderAfterFirst = treasury.remainderPool();

        vm.prank(buyer);
        (ok,) = address(treasury).call{value: 1 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);

        uint256 totalAccrued = treasury.accrued(alice) + treasury.accrued(bob) + treasury.accrued(carol);
        uint256 finalRemainder = treasury.remainderPool();
        assertEq(
            totalAccrued + finalRemainder,
            7 wei + 1 ether,
            "the first split's leftover must have been folded into the second split's input"
        );
        // Sanity: the pool actually carried something forward and wasn't reset to zero for free.
        assertGt(remainderAfterFirst, 0);
    }

    // ── Check 6: Member shares always sum to a fixed total ─────────────────────────────────

    function test_check6_cannotExceedDenominatorOnAdd() public {
        vm.prank(admin);
        treasury.addMember(alice, 9_000);

        vm.prank(admin);
        vm.expectRevert(CooperativeTreasury.ShareExceedsDenominator.selector);
        treasury.addMember(bob, 2_000);
    }

    function test_check6_cannotExceedDenominatorOnUpdate() public {
        vm.startPrank(admin);
        treasury.addMember(alice, 5_000);
        treasury.addMember(bob, 5_000);
        vm.stopPrank();

        vm.prank(admin);
        vm.expectRevert(CooperativeTreasury.ShareExceedsDenominator.selector);
        treasury.updateMemberShare(alice, 6_000); // would make total 11,000
    }

    function test_check6_depositRevertsUntilFullyAllocated() public {
        vm.prank(admin);
        treasury.addMember(alice, 5_000); // only 50% allocated

        vm.prank(buyer);
        (bool ok, bytes memory data) = address(treasury).call{value: 1 ether}(abi.encodeWithSignature("deposit()"));
        assertFalse(ok, "deposit must revert while shares don't sum to the fixed denominator");
        assertEq(bytes4(data), CooperativeTreasury.NotFullyAllocated.selector);
    }

    // ── Check 7: No double withdrawal of the same payout ────────────────────────────────────

    function test_check7_secondWithdrawInARowPaysNothing() public {
        _fullyAllocate3();
        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);

        vm.prank(alice);
        treasury.withdraw();

        uint256 balAfterFirst = alice.balance;
        vm.prank(alice);
        vm.expectRevert(CooperativeTreasury.NothingToWithdraw.selector);
        treasury.withdraw();

        assertEq(alice.balance, balAfterFirst, "a second withdrawal must not pay out again");
    }

    /// @dev Documents an intentional design decision (surfaced during adversarial review):
    ///      removal stops FUTURE accrual only. It does not claw back what a member already
    ///      earned — they can still withdraw() pre-removal balance after leaving.
    function test_check2_removedMemberCanStillWithdrawPriorAccrual() public {
        _fullyAllocate3();
        vm.prank(buyer);
        (bool ok,) = address(treasury).call{value: 10 ether}(abi.encodeWithSignature("deposit()"));
        require(ok);
        assertEq(treasury.accrued(bob), 3 ether);

        vm.prank(admin);
        treasury.removeMember(bob);
        assertEq(treasury.accrued(bob), 3 ether, "removal must not claw back already-earned accrual");

        uint256 balBefore = bob.balance;
        vm.prank(bob);
        treasury.withdraw();
        assertEq(bob.balance, balBefore + 3 ether, "a removed member can still withdraw what they already earned");
    }

    // ── Full lifecycle / misc ───────────────────────────────────────────────────────────────

    function test_removedMemberIsCleanlyDroppedFromMemberList() public {
        _fullyAllocate3();
        vm.prank(admin);
        treasury.removeMember(bob);

        address[] memory members = treasury.getMembers();
        assertEq(members.length, 2);
        for (uint256 i = 0; i < members.length; i++) {
            assertTrue(members[i] != bob);
        }
        assertFalse(treasury.isMember(bob));
        assertEq(treasury.shareOf(bob), 0);
    }

    function test_cannotAddSameMemberTwice() public {
        vm.prank(admin);
        treasury.addMember(alice, 5_000);

        vm.prank(admin);
        vm.expectRevert(CooperativeTreasury.AlreadyMember.selector);
        treasury.addMember(alice, 1_000);
    }

    function test_cannotRemoveNonMember() public {
        vm.prank(admin);
        vm.expectRevert(CooperativeTreasury.NotMember.selector);
        treasury.removeMember(stranger);
    }
}
