// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MockERC20} from "./MockERC20.sol";

/// @dev Third-party ERC-4626 vault with a switchable withdrawal limit.
contract MockTargetVault is ERC4626 {
    uint256 public withdrawLimit = type(uint256).max;

    constructor(MockERC20 asset_) ERC20("Target Vault", "TV") ERC4626(asset_) {}

    function setWithdrawLimit(uint256 limit) external {
        withdrawLimit = limit;
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        return Math.min(super.maxWithdraw(owner), withdrawLimit);
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        return Math.min(super.maxRedeem(owner), previewWithdraw(maxWithdraw(owner)));
    }
}
