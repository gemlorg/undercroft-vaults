// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IMoneyMarket} from "../interfaces/external/IMoneyMarket.sol";
import {ISwapRouter} from "../interfaces/external/ISwapRouter.sol";
import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {Roles} from "../libraries/Roles.sol";
import {BaseStrategy} from "./BaseStrategy.sol";

/// @title MoneyMarketStrategy
/// @notice Lends the asset in a pooled money market and compounds the market's reward token.
contract MoneyMarketStrategy is BaseStrategy {
    using SafeERC20 for IERC20;

    IMoneyMarket public immutable market;
    IERC20 public immutable rewardToken;
    ISwapRouter public immutable router;

    event Compounded(uint256 rewardsSold, uint256 assetsBought);

    error RewardIsAsset();

    constructor(
        IUndercroftVault vault_,
        IMoneyMarket market_,
        IERC20 rewardToken_,
        ISwapRouter router_
    ) BaseStrategy(vault_) {
        if (address(rewardToken_) == address(_asset)) revert RewardIsAsset();
        market = market_;
        rewardToken = rewardToken_;
        router = router_;
    }

    /// @notice Claim rewards, sell them for the asset and lend the proceeds. The vault sees the result as a gain
    ///         at its next report.
    /// @param minAssetsOut Slippage limit. The keeper gets it from an off-chain quote.
    // TODO: skip the swap below a threshold, selling dust costs more gas than it brings in
    function compound(uint256 minAssetsOut) external onlyVaultRole(Roles.KEEPER) returns (uint256 bought) {
        market.claimRewards(address(this));
        uint256 rewards = rewardToken.balanceOf(address(this));
        if (rewards == 0) return 0;

        rewardToken.forceApprove(address(router), rewards);
        bought = router.swapExactIn(address(rewardToken), address(_asset), rewards, minAssetsOut, address(this));
        _enter(_loose());
        emit Compounded(rewards, bought);
    }

    function _enter(uint256 amount) internal override {
        _asset.forceApprove(address(market), amount);
        market.supply(address(_asset), amount);
    }

    function _exit(uint256 amount) internal override {
        market.withdraw(address(_asset), amount, address(this));
    }

    function _position() internal view override returns (uint256) {
        return market.balanceOf(address(_asset), address(this));
    }

    function _withdrawable() internal view override returns (uint256) {
        return Math.min(_position(), market.cash(address(_asset)));
    }

    function _isProtected(address token) internal view override returns (bool) {
        return token == address(rewardToken);
    }
}
