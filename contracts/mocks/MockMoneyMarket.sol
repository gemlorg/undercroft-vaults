// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IMoneyMarket} from "../interfaces/external/IMoneyMarket.sol";
import {MockERC20} from "./MockERC20.sol";

/// @dev Single-asset pool. Interest and bad debt are applied by hand, borrowing just moves cash out.
contract MockMoneyMarket is IMoneyMarket {
    using SafeERC20 for IERC20;

    MockERC20 public immutable underlying;
    MockERC20 public immutable reward;

    mapping(address account => uint256) public balances;
    mapping(address account => uint256) public pendingRewards;

    error WrongAsset();
    error NotEnoughCash();

    constructor(MockERC20 underlying_, MockERC20 reward_) {
        underlying = underlying_;
        reward = reward_;
    }

    modifier onlyUnderlying(address asset) {
        if (asset != address(underlying)) revert WrongAsset();
        _;
    }

    function supply(address asset, uint256 amount) external onlyUnderlying(asset) {
        balances[msg.sender] += amount;
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
    }

    function withdraw(address asset, uint256 amount, address to) external onlyUnderlying(asset) returns (uint256) {
        if (amount > cash(asset)) revert NotEnoughCash();
        balances[msg.sender] -= amount;
        IERC20(asset).safeTransfer(to, amount);
        return amount;
    }

    function claimRewards(address to) external returns (uint256 amount) {
        amount = pendingRewards[msg.sender];
        pendingRewards[msg.sender] = 0;
        reward.mint(to, amount);
    }

    function balanceOf(address asset, address account) external view onlyUnderlying(asset) returns (uint256) {
        return balances[account];
    }

    function cash(address asset) public view onlyUnderlying(asset) returns (uint256) {
        return underlying.balanceOf(address(this));
    }

    // --- test controls ---

    function addInterest(address account, uint256 amount) external {
        balances[account] += amount;
        underlying.mint(address(this), amount);
    }

    function addBadDebt(address account, uint256 amount) external {
        balances[account] -= amount;
        underlying.burn(address(this), amount);
    }

    function addRewards(address account, uint256 amount) external {
        pendingRewards[account] += amount;
    }

    function borrow(uint256 amount) external {
        IERC20(address(underlying)).safeTransfer(msg.sender, amount);
    }

    function repay(uint256 amount) external {
        IERC20(address(underlying)).safeTransferFrom(msg.sender, address(this), amount);
    }
}
