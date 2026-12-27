// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IStrategy} from "../interfaces/IStrategy.sol";
import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {VaultStorageV1} from "../vault/VaultStorage.sol";

/**
 * @title UndercroftVaultV1
 *
 * DEPRECATED. Kept so that the upgrade tests and the storage layout check have something to start from.
 * New vaults deploy UndercroftVault directly.
 *
 * Known limits, all addressed in V2:
 *  - losses only show in the share price once the strategy is reported
 *  - performance fee is taken on every reported gain, even one that only recovers an earlier loss
 *  - withdrawals simply revert when strategies are illiquid
 */
contract UndercroftVaultV1 is
    ERC4626Upgradeable,
    AccessControlUpgradeable,
    PausableUpgradeable,
    ReentrancyGuardUpgradeable,
    UUPSUpgradeable,
    VaultStorageV1
{
    using SafeERC20 for IERC20;

    bytes32 public constant STRATEGIST_ROLE = keccak256("STRATEGIST_ROLE");
    bytes32 public constant KEEPER_ROLE = keccak256("KEEPER_ROLE");
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    bytes32 public constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");

    uint256 public constant MAX_STRATEGIES = 8;
    uint256 public constant MAX_PERFORMANCE_FEE = 3000;
    uint256 internal constant BPS = 10000;

    event StrategyAdded(address indexed strategy, uint256 debtLimit);
    event StrategyReported(address indexed strategy, uint256 gain, uint256 loss, uint256 debt);
    event FeeCharged(uint256 feeAssets, uint256 feeShares);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(
        IERC20 asset_,
        string calldata name_,
        string calldata symbol_,
        address admin,
        address feeRecipient_,
        uint16 performanceFeeBps_,
        uint256 depositCap_
    ) external initializer {
        require(admin != address(0) && feeRecipient_ != address(0), "Vault: zero address");
        require(performanceFeeBps_ <= MAX_PERFORMANCE_FEE, "Vault: fee too high");

        __ERC20_init(name_, symbol_);
        __ERC4626_init(asset_);
        __AccessControl_init();
        __Pausable_init();
        __ReentrancyGuard_init();
        __UUPSUpgradeable_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        feeRecipient = feeRecipient_;
        performanceFeeBps = performanceFeeBps_;
        depositCap = depositCap_;
        profitUnlockPeriod = 3 days;
    }

    // ---------- views ----------

    function totalIdle() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalAssets() public view override returns (uint256) {
        return totalIdle() + totalDebt - lockedProfitNow();
    }

    function lockedProfitNow() public view returns (uint256) {
        uint256 elapsed = block.timestamp - lastReport;
        if (elapsed >= profitUnlockPeriod) return 0;
        return (lockedProfit * (profitUnlockPeriod - elapsed)) / profitUnlockPeriod;
    }

    function strategies() external view returns (address[] memory) {
        return _strategies;
    }

    function strategyParams(address strategy) external view returns (IUndercroftVault.StrategyParams memory) {
        return _strategyParams[strategy];
    }

    function maxDeposit(address) public view override returns (uint256) {
        if (paused()) return 0;
        if (depositCap == type(uint256).max) return type(uint256).max;
        uint256 assets = totalAssets();
        return assets >= depositCap ? 0 : depositCap - assets;
    }

    function maxMint(address receiver) public view override returns (uint256) {
        uint256 assets = maxDeposit(receiver);
        return assets == type(uint256).max ? assets : convertToShares(assets);
    }

    // ---------- strategies ----------

    function addStrategy(address strategy, uint128 debtLimit) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(_strategies.length < MAX_STRATEGIES, "Vault: too many strategies");
        require(!_strategyParams[strategy].active, "Vault: already added");
        require(IStrategy(strategy).vault() == address(this), "Vault: wrong vault");
        require(IStrategy(strategy).asset() == asset(), "Vault: wrong asset");

        _strategyParams[strategy] = IUndercroftVault.StrategyParams(true, uint40(block.timestamp), 0, debtLimit);
        _strategies.push(strategy);
        emit StrategyAdded(strategy, debtLimit);
    }

    function allocate(address strategy, uint256 amount) external nonReentrant whenNotPaused onlyRole(STRATEGIST_ROLE) {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        require(params.active, "Vault: not active");
        require(params.debt + amount <= params.debtLimit, "Vault: debt limit");

        params.debt += uint128(amount);
        totalDebt += amount;
        IERC20(asset()).safeTransfer(strategy, amount);
        IStrategy(strategy).invest(amount);
    }

    function deallocate(address strategy, uint256 amount) external nonReentrant onlyRole(STRATEGIST_ROLE) {
        _pull(strategy, amount);
    }

    /// @notice Bring a strategy's debt in line with what it holds now, take the fee, lock the rest of the gain.
    function report(address strategy) external nonReentrant onlyRole(KEEPER_ROLE) {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        require(params.active, "Vault: not active");

        uint256 value = IStrategy(strategy).totalAssets();
        uint256 debt = params.debt;
        uint256 locked = lockedProfitNow();
        uint256 gain;
        uint256 loss;

        if (value >= debt) {
            gain = value - debt;
            uint256 fee = (gain * performanceFeeBps) / BPS;
            if (fee > 0) {
                // priced before the gain is booked, so existing holders are not diluted
                uint256 feeShares = convertToShares(fee);
                _mint(feeRecipient, feeShares);
                emit FeeCharged(fee, feeShares);
            }
            totalDebt += gain;
            locked += gain - fee;
        } else {
            loss = debt - value;
            totalDebt -= loss;
            locked = locked > loss ? locked - loss : 0;
        }

        params.debt = uint128(value);
        params.lastReport = uint40(block.timestamp);
        lockedProfit = locked;
        lastReport = uint64(block.timestamp);
        emit StrategyReported(strategy, gain, loss, value);
    }

    // ---------- admin ----------

    function setDepositCap(uint256 newCap) external onlyRole(DEFAULT_ADMIN_ROLE) {
        depositCap = newCap;
    }

    function setFeeRecipient(address newRecipient) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newRecipient != address(0), "Vault: zero address");
        feeRecipient = newRecipient;
    }

    function pause() external onlyRole(GUARDIAN_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    // ---------- internals ----------

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override nonReentrant {
        super._deposit(caller, receiver, assets, shares);
    }

    function _withdraw(
        address caller,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal override nonReentrant whenNotPaused {
        for (uint256 i = 0; i < _strategies.length; i++) {
            uint256 idle = totalIdle();
            if (idle >= assets) break;
            _pull(_strategies[i], assets - idle);
        }
        require(totalIdle() >= assets, "Vault: not enough liquidity");
        super._withdraw(caller, receiver, owner, assets, shares);
    }

    function _pull(address strategy, uint256 amount) internal {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        if (amount > params.debt) amount = params.debt;
        uint256 liquid = IStrategy(strategy).availableLiquidity();
        if (amount > liquid) amount = liquid;
        if (amount == 0) return;

        uint256 withdrawn = IStrategy(strategy).withdraw(amount);
        params.debt -= uint128(withdrawn);
        totalDebt -= withdrawn;
    }

    function _decimalsOffset() internal pure override returns (uint8) {
        return 3;
    }

    function _authorizeUpgrade(address) internal override onlyRole(UPGRADER_ROLE) {}
}
