// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title IStrategy
/// @notice What the vault needs from anything it lends its assets to.
interface IStrategy {
    /// @notice The only address allowed to move funds in or out.
    function vault() external view returns (address);

    /// @notice Underlying token. Must match the vault's asset.
    function asset() external view returns (address);

    /// @notice Everything the strategy holds for the vault, valued in the asset.
    function totalAssets() external view returns (uint256);

    /// @notice How much of `totalAssets` could be withdrawn in this block.
    function availableLiquidity() external view returns (uint256);

    /// @notice Put to work `amount` of the asset, which the vault has already transferred in.
    function invest(uint256 amount) external;

    /// @notice Send up to `amount` of the asset back to the vault.
    /// @return withdrawn What was actually sent.
    function withdraw(uint256 amount) external returns (uint256 withdrawn);
}
