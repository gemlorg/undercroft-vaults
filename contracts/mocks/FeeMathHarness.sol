// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {FeeMath} from "../libraries/FeeMath.sol";

contract FeeMathHarness {
    function price(uint256 assets, uint256 supply, uint256 virtualShares) external pure returns (uint256) {
        return FeeMath.price(assets, supply, virtualShares);
    }

    function managementFee(uint256 assets, uint256 bps, uint256 elapsed) external pure returns (uint256) {
        return FeeMath.managementFee(assets, bps, elapsed);
    }

    function performanceFee(
        uint256 current,
        uint256 mark,
        uint256 supply,
        uint256 bps
    ) external pure returns (uint256) {
        return FeeMath.performanceFee(current, mark, supply, bps);
    }

    function toShares(
        uint256 feeAssets,
        uint256 assets,
        uint256 supply,
        uint256 virtualShares
    ) external pure returns (uint256) {
        return FeeMath.toShares(feeAssets, assets, supply, virtualShares);
    }
}
