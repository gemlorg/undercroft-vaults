// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {BaseStrategy} from "./BaseStrategy.sol";

/// @title ERC4626Strategy
/// @notice Deposits into another ERC-4626 vault on the same asset.
contract ERC4626Strategy is BaseStrategy {
    using SafeERC20 for IERC20;

    IERC4626 public immutable targetVault;

    error TargetAssetMismatch(address target);

    constructor(IUndercroftVault vault_, IERC4626 target_) BaseStrategy(vault_) {
        if (target_.asset() != address(_asset)) revert TargetAssetMismatch(address(target_));
        targetVault = target_;
    }

    function _enter(uint256 amount) internal override {
        _asset.forceApprove(address(targetVault), amount);
        targetVault.deposit(amount, address(this));
    }

    function _exit(uint256 amount) internal override {
        targetVault.withdraw(amount, address(this), address(this));
    }

    /// @dev previewRedeem and not convertToAssets, so that an exit fee in the target is part of the valuation.
    function _position() internal view override returns (uint256) {
        return targetVault.previewRedeem(targetVault.balanceOf(address(this)));
    }

    function _withdrawable() internal view override returns (uint256) {
        return targetVault.maxWithdraw(address(this));
    }

    function _isProtected(address token) internal view override returns (bool) {
        return token == address(targetVault);
    }
}
