// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice Minimal pooled lending market, the subset MoneyMarketStrategy relies on.
interface IMoneyMarket {
    function supply(address asset, uint256 amount) external;

    /// @dev Reverts if the pool does not hold `amount` in cash.
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);

    /// @dev Supplied principal plus interest.
    function balanceOf(address asset, address account) external view returns (uint256);

    /// @dev Cash not currently lent out.
    function cash(address asset) external view returns (uint256);

    function claimRewards(address to) external returns (uint256);
}
