// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IStrategy} from "../interfaces/IStrategy.sol";
import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";

/// @title BaseStrategy
/// @notice Holds the vault-facing part of a strategy. A concrete strategy says how to put assets into its venue,
///         how to get them out and what its position is worth.
/// @dev Not upgradeable on purpose. To change a strategy, retire it and add a new one.
abstract contract BaseStrategy is IStrategy {
    using SafeERC20 for IERC20;

    IUndercroftVault internal immutable _vault;
    IERC20 internal immutable _asset;

    event Invested(uint256 amount);
    event Withdrawn(uint256 amount);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    error OnlyVault(address caller);
    error MissingVaultRole(bytes32 role, address account);
    error ProtectedToken(address token);

    modifier onlyVault() {
        if (msg.sender != address(_vault)) revert OnlyVault(msg.sender);
        _;
    }

    modifier onlyVaultRole(bytes32 role) {
        if (!_vault.hasRole(role, msg.sender)) revert MissingVaultRole(role, msg.sender);
        _;
    }

    constructor(IUndercroftVault vault_) {
        _vault = vault_;
        _asset = IERC20(vault_.asset());
    }

    function vault() external view returns (address) {
        return address(_vault);
    }

    function asset() external view returns (address) {
        return address(_asset);
    }

    function totalAssets() public view returns (uint256) {
        return _loose() + _position();
    }

    function availableLiquidity() external view returns (uint256) {
        return _loose() + _withdrawable();
    }

    function invest(uint256 amount) external onlyVault {
        _enter(amount);
        emit Invested(amount);
    }

    function withdraw(uint256 amount) external onlyVault returns (uint256 withdrawn) {
        uint256 loose = _loose();
        if (loose < amount) {
            uint256 needed = Math.min(amount - loose, _withdrawable());
            if (needed > 0) _exit(needed);
        }
        withdrawn = Math.min(amount, _loose());
        _asset.safeTransfer(address(_vault), withdrawn);
        emit Withdrawn(withdrawn);
    }

    /// @notice Recover a token that has no business being here.
    function rescueToken(IERC20 token, address to) external onlyVaultRole(bytes32(0)) {
        if (address(token) == address(_asset) || _isProtected(address(token))) revert ProtectedToken(address(token));
        uint256 amount = token.balanceOf(address(this));
        token.safeTransfer(to, amount);
        emit TokenRescued(address(token), to, amount);
    }

    /// @dev Asset sitting in the strategy itself.
    function _loose() internal view returns (uint256) {
        return _asset.balanceOf(address(this));
    }

    /// @dev Put `amount` of loose asset into the venue.
    function _enter(uint256 amount) internal virtual;

    /// @dev Take `amount` of the asset out of the venue. `amount` is at most `_withdrawable()`.
    function _exit(uint256 amount) internal virtual;

    /// @dev Value of what is in the venue.
    function _position() internal view virtual returns (uint256);

    /// @dev Part of `_position` that can be taken out now.
    function _withdrawable() internal view virtual returns (uint256);

    /// @dev Tokens that make up the position.
    function _isProtected(address token) internal view virtual returns (bool);
}
