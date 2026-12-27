// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title IWithdrawalQueue
interface IWithdrawalQueue {
    struct Request {
        address owner;
        uint40 requestedAt;
        /// Shares still waiting to be redeemed.
        uint128 shares;
        /// Assets already redeemed for this request and not yet claimed.
        uint128 claimable;
    }

    event RedeemRequested(uint256 indexed id, address indexed owner, uint256 shares);
    event RequestFilled(uint256 indexed id, uint256 shares, uint256 assets, bool complete);
    event RequestClaimed(uint256 indexed id, address indexed owner, address receiver, uint256 assets);
    event RequestCancelled(uint256 indexed id, address indexed owner, uint256 shares);
    event MinRequestSharesUpdated(uint256 minRequestShares);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    error NotRequestOwner(uint256 id, address caller);
    error NothingToClaim(uint256 id);
    error NothingToCancel(uint256 id);
    error RequestTooSmall(uint256 shares, uint256 minimum);
    error MissingVaultRole(bytes32 role, address account);
    error ZeroAddress();

    function requestRedeem(uint256 shares) external returns (uint256 id);

    function process(uint256 maxRequests) external returns (uint256 sharesRedeemed, uint256 assetsRedeemed);

    function claim(uint256 id, address receiver) external returns (uint256 assets);

    function cancel(uint256 id) external returns (uint256 shares);

    /// @notice Address of the vault whose shares are queued here.
    function vault() external view returns (address);

    /// @notice Shares escrowed for requests that are still open.
    function pendingShares() external view returns (uint256);

    function totalClaimable() external view returns (uint256);

    function getRequest(uint256 id) external view returns (Request memory);

    function openRequestsOf(address owner) external view returns (uint256[] memory);
}
