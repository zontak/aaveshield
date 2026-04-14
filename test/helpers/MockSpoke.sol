// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ISpokeReader} from "../../src/interfaces/ISpokeReader.sol";

/// @title MockSpoke — Configurable Spoke state for testing
contract MockSpoke is ISpokeReader {
    address public hub;
    uint256 public reserveCount;

    mapping(uint256 => ReserveConfig) public reserveConfigs;
    mapping(address => mapping(uint256 => UserPosition)) public userPositions;
    mapping(address => UserAccountData) public userAccountDatas;
    mapping(address => mapping(address => bool)) public approvedPMs;

    // Control return values for supply/withdraw/borrow/repay
    uint256 public returnShares = 1000e18;
    uint256 public returnAmount = 1000e18;
    bool public shouldRevert;
    string public revertReason;

    function setHub(address _hub) external { hub = _hub; }
    function setReserveCount(uint256 count) external { reserveCount = count; }

    function setReserveConfig(uint256 reserveId, ReserveConfig memory config) external {
        reserveConfigs[reserveId] = config;
    }

    function setUserPosition(address user, uint256 reserveId, UserPosition memory pos) external {
        userPositions[user][reserveId] = pos;
    }

    function setUserAccountData(address user, UserAccountData memory data) external {
        userAccountDatas[user] = data;
    }

    function setApprovedPM(address user, address pm, bool approved) external {
        approvedPMs[user][pm] = approved;
    }

    function setReturnValues(uint256 shares, uint256 amount) external {
        returnShares = shares;
        returnAmount = amount;
    }

    function setShouldRevert(bool _shouldRevert, string memory _reason) external {
        shouldRevert = _shouldRevert;
        revertReason = _reason;
    }

    // ISpokeReader implementation
    function getReserveConfig(uint256 reserveId) external view override returns (ReserveConfig memory) {
        return reserveConfigs[reserveId];
    }

    function getUserPosition(address user, uint256 reserveId) external view override returns (UserPosition memory) {
        return userPositions[user][reserveId];
    }

    function getUserAccountData(address user) external view override returns (UserAccountData memory) {
        if (accountDataShouldRevert) revert("getUserAccountData reverted");
        return userAccountDatas[user];
    }

    function getReserveCount() external view override returns (uint256) {
        return reserveCount;
    }

    function getHub() external view override returns (address) {
        return hub;
    }

    function supply(uint256, uint256, address) external view override returns (uint256, uint256) {
        if (shouldRevert) revert(revertReason);
        return (returnShares, returnAmount);
    }

    function withdraw(uint256, uint256, address) external view override returns (uint256, uint256) {
        if (shouldRevert) revert(revertReason);
        return (returnShares, returnAmount);
    }

    function borrow(uint256, uint256, address) external view override returns (uint256, uint256) {
        if (shouldRevert) revert(revertReason);
        return (returnShares, returnAmount);
    }

    function repay(uint256, uint256, address) external view override returns (uint256, uint256) {
        if (shouldRevert) revert(revertReason);
        return (returnShares, returnAmount);
    }

    function liquidate(uint256, uint256, address) external view override returns (uint256, uint256) {
        if (shouldRevert) revert(revertReason);
        return (returnShares, returnAmount);
    }

    function isApprovedPositionManager(address user, address pm) external view override returns (bool) {
        return approvedPMs[user][pm];
    }

    // ──────────────────────────────────────────
    // Minimal ERC20 interface for fee claiming tests
    // (Router uses spoke address as token key for accumulated fees)
    // ──────────────────────────────────────────

    mapping(address => uint256) public balanceOf;
    bool public transferShouldFail;

    function mintTokens(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setTransferShouldFail(bool fail) external {
        transferShouldFail = fail;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (transferShouldFail) return false;
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    // ──────────────────────────────────────────
    // Revert control for getUserAccountData
    // ──────────────────────────────────────────

    bool public accountDataShouldRevert;

    function setAccountDataShouldRevert(bool r) external {
        accountDataShouldRevert = r;
    }
}
