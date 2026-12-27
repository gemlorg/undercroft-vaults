// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {ISwapRouter} from "../interfaces/external/ISwapRouter.sol";
import {MockERC20} from "./MockERC20.sol";

/// @dev Fixed-rate router. `rate` is tokenOut units per 1e18 of tokenIn.
contract MockSwapRouter is ISwapRouter {
    using SafeERC20 for IERC20;

    uint256 public rate;

    error TooLittleReceived(uint256 amountOut, uint256 minAmountOut);

    constructor(uint256 rate_) {
        rate = rate_;
    }

    function setRate(uint256 rate_) external {
        rate = rate_;
    }

    function swapExactIn(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address to
    ) external returns (uint256 amountOut) {
        amountOut = (amountIn * rate) / 1e18;
        if (amountOut < minAmountOut) revert TooLittleReceived(amountOut, minAmountOut);
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
        MockERC20(tokenOut).mint(to, amountOut);
    }
}
