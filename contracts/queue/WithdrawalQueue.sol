// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {IWithdrawalQueue} from "../interfaces/IWithdrawalQueue.sol";
import {Roles} from "../libraries/Roles.sol";

/**
 * @title WithdrawalQueue
 * @notice First-in first-out line for redemptions the vault cannot pay straight away.
 *
 * A request escrows vault shares here. They stay invested: they earn and lose with the vault until a keeper
 * redeems them in `process`, at the share price of that moment. If the vault is short of liquidity the request
 * at the front is filled in part and keeps its place. Redeemed assets wait here for the owner to claim.
 *
 * Roles live in the vault, there is no access control state in this contract.
 */
contract WithdrawalQueue is Initializable, ReentrancyGuardUpgradeable, UUPSUpgradeable, IWithdrawalQueue {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using EnumerableSet for EnumerableSet.UintSet;

    IUndercroftVault private _vault;
    IERC20 private _asset;

    mapping(uint256 id => Request) private _requests;
    mapping(address owner => EnumerableSet.UintSet) private _openRequests;

    /// Next request to fill.
    uint256 public head;
    /// Id the next request will get.
    uint256 public tail;

    uint256 public pendingShares;
    /// Assets held here that belong to filled requests.
    uint256 public totalClaimable;

    /// Keeps the line free of dust requests.
    uint256 public minRequestShares;

    uint256[41] private __gap;

    modifier onlyVaultRole(bytes32 role) {
        if (!_vault.hasRole(role, msg.sender)) revert MissingVaultRole(role, msg.sender);
        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(IUndercroftVault vault_, uint256 minRequestShares_) external initializer {
        if (address(vault_) == address(0)) revert ZeroAddress();
        __ReentrancyGuard_init();
        __UUPSUpgradeable_init();
        _vault = vault_;
        _asset = IERC20(vault_.asset());
        minRequestShares = minRequestShares_;
        // ids start at 1 so that 0 never looks like a request
        head = 1;
        tail = 1;
    }

    // ----- users -----

    /// @notice Queue `shares` for redemption. Needs an allowance on the vault token.
    function requestRedeem(uint256 shares) external nonReentrant returns (uint256 id) {
        if (shares == 0 || shares < minRequestShares) revert RequestTooSmall(shares, minRequestShares);

        id = tail++;
        _requests[id] = Request({
            owner: msg.sender,
            requestedAt: uint40(block.timestamp),
            shares: shares.toUint128(),
            claimable: 0
        });
        _openRequests[msg.sender].add(id);
        pendingShares += shares;

        IERC20(address(_vault)).safeTransferFrom(msg.sender, address(this), shares);
        emit RedeemRequested(id, msg.sender, shares);
    }

    /// @notice Collect what has been redeemed for a request so far. Works while the vault is paused.
    function claim(uint256 id, address receiver) external nonReentrant returns (uint256 assets) {
        if (receiver == address(0)) revert ZeroAddress();
        Request storage request = _ownRequest(id);

        assets = request.claimable;
        if (assets == 0) revert NothingToClaim(id);
        request.claimable = 0;
        totalClaimable -= assets;
        if (request.shares == 0) _close(id);

        _asset.safeTransfer(receiver, assets);
        emit RequestClaimed(id, msg.sender, receiver, assets);
    }

    /// @notice Leave the line and take back the shares that have not been redeemed yet.
    function cancel(uint256 id) external nonReentrant returns (uint256 shares) {
        Request storage request = _ownRequest(id);

        shares = request.shares;
        if (shares == 0) revert NothingToCancel(id);
        pendingShares -= shares;
        _close(id);

        IERC20(address(_vault)).safeTransfer(msg.sender, shares);
        emit RequestCancelled(id, msg.sender, shares);
    }

    // ----- keeper -----

    /// @notice Fill requests from the front for as long as the vault can pay.
    /// @param maxRequests Upper bound on requests looked at, cancelled ones included.
    function process(
        uint256 maxRequests
    ) external nonReentrant onlyVaultRole(Roles.KEEPER) returns (uint256 sharesRedeemed, uint256 assetsRedeemed) {
        uint256 id = head;
        uint256 end = Math.min(tail, id + maxRequests);

        for (; id < end; ++id) {
            Request storage request = _requests[id];
            uint256 wanted = request.shares;
            if (wanted == 0) continue; // cancelled

            uint256 shares = Math.min(wanted, _vault.maxRedeem(address(this)));
            if (shares == 0) break;

            uint256 assets = _vault.redeem(shares, address(this), address(this));
            request.shares = (wanted - shares).toUint128();
            request.claimable += assets.toUint128();
            sharesRedeemed += shares;
            assetsRedeemed += assets;
            pendingShares -= shares;
            emit RequestFilled(id, shares, assets, shares == wanted);

            if (shares < wanted) break;
        }

        head = id;
        totalClaimable += assetsRedeemed;
    }

    // ----- admin -----

    function setMinRequestShares(uint256 minRequestShares_) external onlyVaultRole(bytes32(0)) {
        minRequestShares = minRequestShares_;
        emit MinRequestSharesUpdated(minRequestShares_);
    }

    /// @notice Recover tokens sent here by mistake. Escrowed shares and claimable assets are out of reach.
    function rescueToken(IERC20 token, address to) external nonReentrant onlyVaultRole(bytes32(0)) {
        if (to == address(0)) revert ZeroAddress();
        uint256 amount = token.balanceOf(address(this));
        if (address(token) == address(_asset)) amount -= totalClaimable;
        if (address(token) == address(_vault)) amount -= pendingShares;
        token.safeTransfer(to, amount);
        emit TokenRescued(address(token), to, amount);
    }

    // ----- views -----

    function vault() external view returns (address) {
        return address(_vault);
    }

    function getRequest(uint256 id) external view returns (Request memory) {
        return _requests[id];
    }

    function openRequestsOf(address owner) external view returns (uint256[] memory) {
        return _openRequests[owner].values();
    }

    /// @notice Requests between the front and the back of the line, cancelled ones included.
    function length() external view returns (uint256) {
        return tail - head;
    }

    // ----- internals -----

    function _ownRequest(uint256 id) private view returns (Request storage request) {
        request = _requests[id];
        if (request.owner != msg.sender) revert NotRequestOwner(id, msg.sender);
    }

    function _close(uint256 id) private {
        _openRequests[msg.sender].remove(id);
        delete _requests[id];
    }

    function _authorizeUpgrade(address) internal override onlyVaultRole(Roles.UPGRADER) {}
}
