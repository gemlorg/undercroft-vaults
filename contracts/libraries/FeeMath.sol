// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title FeeMath
/// @notice Pure fee arithmetic, kept out of the vault so it can be tested on its own.
library FeeMath {
    using Math for uint256;

    uint256 internal constant BPS = 10_000;
    uint256 internal constant YEAR = 365 days;
    /// Scale of prices per share.
    uint256 internal constant RAY = 1e27;

    /// @notice Assets per share unit, scaled by RAY. `virtualShares` is 10 ** decimalsOffset.
    function price(uint256 assets, uint256 supply, uint256 virtualShares) internal pure returns (uint256) {
        return (assets + 1).mulDiv(RAY, supply + virtualShares);
    }

    /// @notice Management fee on `assets` for `elapsed` seconds at `bps` a year.
    function managementFee(uint256 assets, uint256 bps, uint256 elapsed) internal pure returns (uint256) {
        return assets.mulDiv(bps * elapsed, BPS * YEAR);
    }

    /// @notice Performance fee on the part of `currentPrice` that is above `mark`.
    function performanceFee(
        uint256 currentPrice,
        uint256 mark,
        uint256 supply,
        uint256 bps
    ) internal pure returns (uint256) {
        if (currentPrice <= mark) return 0;
        uint256 gain = (currentPrice - mark).mulDiv(supply, RAY);
        return gain.mulDiv(bps, BPS);
    }

    /// @notice Shares to mint so that they are worth `feeAssets` after the dilution they cause.
    function toShares(
        uint256 feeAssets,
        uint256 assets,
        uint256 supply,
        uint256 virtualShares
    ) internal pure returns (uint256) {
        return feeAssets.mulDiv(supply + virtualShares, assets + 1 - feeAssets);
    }
}
