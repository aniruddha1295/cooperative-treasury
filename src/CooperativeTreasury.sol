// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title CooperativeTreasury
/// @notice A shared treasury that splits every incoming buyer payment across whoever the
///         cooperative's current members actually are, by an on-chain, admin-updatable share
///         table — never a snapshot from deployment time, and never paid out to a member who
///         has since been removed.
contract CooperativeTreasury is AccessControl, ReentrancyGuard {
    bytes32 public constant COOP_ADMIN_ROLE = keccak256("COOP_ADMIN_ROLE");

    uint256 public constant DENOMINATOR = 10_000;

    mapping(address => uint256) public shareOf;
    mapping(address => bool) public isMember;
    /// @dev 1-based index into `memberList`; 0 means "not present". Lets removeMember do an
    ///      O(1) swap-pop instead of scanning the array.
    mapping(address => uint256) private _memberListIndex;
    address[] public memberList;

    uint256 public totalShareBps;

    mapping(address => uint256) public accrued;
    /// @dev Rounding dust from a split that couldn't be evenly divided, rolled into the next
    ///      deposit rather than lost or arbitrarily assigned to one member.
    uint256 public remainderPool;

    event MemberAdded(address indexed member, uint256 shareBps);
    event MemberRemoved(address indexed member, uint256 shareBpsReturned);
    event MemberShareUpdated(address indexed member, uint256 oldShareBps, uint256 newShareBps);
    event PaymentSplit(uint256 totalAmount, uint256 distributed, uint256 remainderCarried);
    event Withdrawn(address indexed member, uint256 amount);

    error ZeroAddress();
    error ZeroShare();
    error AlreadyMember();
    error NotMember();
    error ShareExceedsDenominator();
    error NotFullyAllocated();
    error ZeroValue();
    error NothingToWithdraw();
    error TransferFailed();

    constructor(address admin) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(COOP_ADMIN_ROLE, admin);
    }

    // ── Membership: admin-gated, on-chain, updatable at any time ───────────────────────────

    function addMember(address member, uint256 shareBps) external onlyRole(COOP_ADMIN_ROLE) {
        if (member == address(0)) revert ZeroAddress();
        if (isMember[member]) revert AlreadyMember();
        if (shareBps == 0) revert ZeroShare();
        if (totalShareBps + shareBps > DENOMINATOR) revert ShareExceedsDenominator();

        isMember[member] = true;
        shareOf[member] = shareBps;
        totalShareBps += shareBps;

        memberList.push(member);
        _memberListIndex[member] = memberList.length;

        emit MemberAdded(member, shareBps);
    }

    /// @notice Removes a member immediately. Any payment that splits after this call gives
    ///         them nothing — their share is freed back into the unallocated pool, not
    ///         reassigned to anyone automatically.
    function removeMember(address member) external onlyRole(COOP_ADMIN_ROLE) {
        if (!isMember[member]) revert NotMember();

        uint256 share = shareOf[member];
        totalShareBps -= share;
        shareOf[member] = 0;
        isMember[member] = false;

        uint256 idx = _memberListIndex[member] - 1;
        uint256 lastIdx = memberList.length - 1;
        address lastMember = memberList[lastIdx];
        memberList[idx] = lastMember;
        _memberListIndex[lastMember] = idx + 1;
        memberList.pop();
        delete _memberListIndex[member];

        emit MemberRemoved(member, share);
    }

    function updateMemberShare(address member, uint256 newShareBps) external onlyRole(COOP_ADMIN_ROLE) {
        if (!isMember[member]) revert NotMember();
        if (newShareBps == 0) revert ZeroShare();

        uint256 oldShareBps = shareOf[member];
        uint256 newTotal = totalShareBps - oldShareBps + newShareBps;
        if (newTotal > DENOMINATOR) revert ShareExceedsDenominator();

        totalShareBps = newTotal;
        shareOf[member] = newShareBps;

        emit MemberShareUpdated(member, oldShareBps, newShareBps);
    }

    function memberCount() external view returns (uint256) {
        return memberList.length;
    }

    // ── Splitting a buyer payment across current members (push-credit, not push-pay) ───────

    /// @notice Splits `msg.value` across every currently registered member by their current
    ///         share — crediting each member's accrued balance, never sending value directly
    ///         to them in this same transaction. Requires the share table to be fully
    ///         allocated (sums to exactly DENOMINATOR) so no portion of a payment is ever
    ///         implicitly owned by nobody.
    function deposit() external payable {
        _deposit();
    }

    receive() external payable {
        _deposit();
    }

    function _deposit() internal {
        if (msg.value == 0) revert ZeroValue();
        if (totalShareBps != DENOMINATOR) revert NotFullyAllocated();

        uint256 toSplit = msg.value + remainderPool;
        uint256 distributed;

        uint256 n = memberList.length;
        for (uint256 i = 0; i < n; i++) {
            address member = memberList[i];
            uint256 share = (toSplit * shareOf[member]) / DENOMINATOR;
            accrued[member] += share;
            distributed += share;
        }

        uint256 remainder = toSplit - distributed;
        remainderPool = remainder;

        emit PaymentSplit(msg.value, distributed, remainder);
    }

    /// @notice Members pull their own accrued balance. Balance is zeroed before the transfer
    ///         (checks-effects-interactions) and the function is reentrancy-guarded, so calling
    ///         this twice in a row never pays out twice.
    function withdraw() external nonReentrant {
        uint256 amount = accrued[msg.sender];
        if (amount == 0) revert NothingToWithdraw();

        accrued[msg.sender] = 0;

        emit Withdrawn(msg.sender, amount);

        (bool ok,) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function getMembers() external view returns (address[] memory) {
        return memberList;
    }
}
