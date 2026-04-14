// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title MockERC20 — Minimal ERC20 for testing fee claiming and transfer paths
contract MockERC20 {
    string public name = "MockToken";
    string public symbol = "MOCK";
    uint8 public decimals = 18;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    bool public shouldFailTransfer;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function setTransferFail(bool fail) external {
        shouldFailTransfer = fail;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (shouldFailTransfer) return false;
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (shouldFailTransfer) return false;
        require(balanceOf[from] >= amount, "insufficient balance");
        require(allowance[from][msg.sender] >= amount, "insufficient allowance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        allowance[from][msg.sender] -= amount;
        return true;
    }
}

/// @title NonStandardERC20 — ERC20 that doesn't return bool on transfer (like USDT)
contract NonStandardERC20 {
    mapping(address => uint256) public balanceOf;
    bool public shouldRevert;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setRevert(bool r) external {
        shouldRevert = r;
    }

    // Does NOT return a bool — non-standard
    function transfer(address to, uint256 amount) external {
        if (shouldRevert) revert("transfer failed");
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }
}
