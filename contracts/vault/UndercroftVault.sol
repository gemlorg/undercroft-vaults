// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IStrategy} from "../interfaces/IStrategy.sol";
import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {IWithdrawalQueue} from "../interfaces/IWithdrawalQueue.sol";
import {FeeMath} from "../libraries/FeeMath.sol";
import {Roles} from "../libraries/Roles.sol";
import {VaultStorageV1, VaultStorageV2} from "./VaultStorage.sol";

/**
 * @title UndercroftVault (V2)
 * @notice ERC-4626 vault that spreads one asset over several strategies.
 *
 * Accounting in one paragraph: the vault owns `totalIdle` plus what it lent to strategies (`totalDebt`).
 * `report` books what a strategy earned or lost since the last time. Gains are locked first and released
 * into the share price linearly over `profitUnlockPeriod`, so nobody can deposit just before a report and
 * leave with somebody else's yield. A strategy that is worth less than its debt lowers the share price right
 * away, without waiting for a report; locked profit absorbs the loss first.
 *
 * Users leave through `withdraw` / `redeem` when there is enough liquidity, and through the
 * {WithdrawalQueue} when there is not. Liquidity needed by the queue is not available to anybody else.
 */
contract UndercroftVault is
    ERC4626Upgradeable,
    AccessControlUpgradeable,
    PausableUpgradeable,
    ReentrancyGuardUpgradeable,
    UUPSUpgradeable,
    VaultStorageV1,
    VaultStorageV2
{
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using Math for uint256;

    uint256 public constant MAX_STRATEGIES = 8;
    uint256 public constant MAX_PERFORMANCE_FEE = 3_000;
    uint256 public constant MAX_MANAGEMENT_FEE = 500;
    uint256 public constant MIN_UNLOCK_PERIOD = 1 hours;
    uint256 public constant MAX_UNLOCK_PERIOD = 30 days;

    uint8 private constant DECIMALS_OFFSET = 3;
    uint256 private constant VIRTUAL_SHARES = 10 ** DECIMALS_OFFSET;

    event StrategyAdded(address indexed strategy, uint256 debtLimit);
    event StrategyRemoved(address indexed strategy);
    event StrategyRetired(address indexed strategy, uint256 remainingDebt);
    event StrategyWrittenOff(address indexed strategy, uint256 loss);
    event StrategyOrderUpdated(address[] strategies);
    event DebtLimitUpdated(address indexed strategy, uint256 debtLimit);
    event StrategyReported(address indexed strategy, uint256 gain, uint256 loss, uint256 debt);
    event Allocated(address indexed strategy, uint256 amount);
    event Deallocated(address indexed strategy, uint256 amount);
    event FeesAccrued(uint256 feeShares, uint256 highWaterMark);
    event FeesUpdated(uint256 performanceFeeBps, uint256 managementFeeBps);
    event FeeRecipientUpdated(address indexed feeRecipient);
    event DepositCapUpdated(uint256 depositCap);
    event ProfitUnlockPeriodUpdated(uint256 profitUnlockPeriod);

    error ZeroAddress();
    error FeeTooHigh(uint256 bps, uint256 maximum);
    error UnlockPeriodOutOfRange(uint256 period);
    error QueueMismatch(address queue);
    error StrategyMismatch(address strategy);
    error StrategyAlreadyAdded(address strategy);
    error UnknownStrategy(address strategy);
    error StrategyNotActive(address strategy);
    error TooManyStrategies();
    error InvalidStrategyOrder();
    error DebtLimitExceeded(address strategy, uint256 debt, uint256 limit);
    error InsufficientIdle(uint256 available, uint256 needed);
    error InsufficientLiquidity(uint256 available, uint256 needed);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Set up a fresh proxy. Deposits stay closed until `initializeV2` has run as well.
    function initialize(
        IERC20 asset_,
        string calldata name_,
        string calldata symbol_,
        address admin,
        address feeRecipient_,
        uint16 performanceFeeBps_,
        uint256 depositCap_
    ) external initializer {
        if (admin == address(0) || feeRecipient_ == address(0)) revert ZeroAddress();
        if (performanceFeeBps_ > MAX_PERFORMANCE_FEE) revert FeeTooHigh(performanceFeeBps_, MAX_PERFORMANCE_FEE);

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

    /// @notice Second step for a fresh vault, or the call that goes with `upgradeToAndCall` for a V1 vault.
    function initializeV2(
        IWithdrawalQueue queue,
        uint16 managementFeeBps_
    ) external reinitializer(2) onlyRole(DEFAULT_ADMIN_ROLE) {
        if (queue.vault() != address(this)) revert QueueMismatch(address(queue));
        if (managementFeeBps_ > MAX_MANAGEMENT_FEE) revert FeeTooHigh(managementFeeBps_, MAX_MANAGEMENT_FEE);

        withdrawalQueue = queue;
        managementFeeBps = managementFeeBps_;
        lastFeeAccrual = uint64(block.timestamp);
        // V1 took its fee when a gain was reported. Only what is earned from here on is charged by the mark.
        highWaterMark = FeeMath.price(totalAssets(), totalSupply(), VIRTUAL_SHARES);
    }

    // ------------------------------------------------------------------------------------------------
    // ERC-4626
    // ------------------------------------------------------------------------------------------------

    /// @dev Unlocked value held for shareholders. A pending loss is taken out of locked profit before it
    ///      reaches the share price, the same way `_report` books it.
    function totalAssets() public view override returns (uint256) {
        return totalIdle() + totalDebt - Math.max(lockedProfitNow(), unrealisedLoss());
    }

    function maxDeposit(address) public view override returns (uint256) {
        if (paused() || address(withdrawalQueue) == address(0)) return 0;
        if (depositCap == type(uint256).max) return type(uint256).max;
        return depositCap.saturatingSub(totalAssets());
    }

    function maxMint(address receiver) public view override returns (uint256) {
        uint256 assets = maxDeposit(receiver);
        return assets == type(uint256).max ? assets : _convertToShares(assets, Math.Rounding.Floor);
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        if (paused()) return 0;
        return Math.min(_convertToAssets(balanceOf(owner), Math.Rounding.Floor), _liquidityFor(owner));
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        if (paused()) return 0;
        uint256 shares = balanceOf(owner);
        uint256 liquidity = _liquidityFor(owner);
        if (_convertToAssets(shares, Math.Rounding.Floor) <= liquidity) return shares;
        return _convertToShares(liquidity, Math.Rounding.Floor);
    }

    function deposit(
        uint256 assets,
        address receiver
    ) public override nonReentrant whenNotPaused returns (uint256 shares) {
        _accrueFees();
        shares = super.deposit(assets, receiver);
    }

    function mint(
        uint256 shares,
        address receiver
    ) public override nonReentrant whenNotPaused returns (uint256 assets) {
        _accrueFees();
        assets = super.mint(shares, receiver);
    }

    function withdraw(
        uint256 assets,
        address receiver,
        address owner
    ) public override nonReentrant whenNotPaused returns (uint256 shares) {
        _accrueFees();
        shares = super.withdraw(assets, receiver, owner);
    }

    function redeem(
        uint256 shares,
        address receiver,
        address owner
    ) public override nonReentrant whenNotPaused returns (uint256 assets) {
        _accrueFees();
        assets = super.redeem(shares, receiver, owner);
    }

    // ------------------------------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------------------------------

    function totalIdle() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function strategies() external view returns (address[] memory) {
        return _strategies;
    }

    function strategyParams(address strategy) external view returns (IUndercroftVault.StrategyParams memory) {
        return _strategyParams[strategy];
    }

    /// @notice Assets one whole share is worth, fees up to now included.
    function pricePerShare() external view returns (uint256) {
        return _convertToAssets(10 ** decimals(), Math.Rounding.Floor);
    }

    /// @notice Reported profit that has not reached the share price yet.
    function lockedProfitNow() public view returns (uint256) {
        uint256 elapsed = block.timestamp - lastReport;
        if (elapsed >= profitUnlockPeriod) return 0;
        return lockedProfit.mulDiv(profitUnlockPeriod - elapsed, profitUnlockPeriod);
    }

    /// @notice Sum over strategies of how far each is below its debt. Unreported gains elsewhere do not offset it.
    function unrealisedLoss() public view returns (uint256 loss) {
        uint256 length = _strategies.length;
        for (uint256 i = 0; i < length; ++i) {
            address strategy = _strategies[i];
            uint256 debt = _strategyParams[strategy].debt;
            if (debt == 0) continue;
            loss += debt.saturatingSub(IStrategy(strategy).totalAssets());
        }
    }

    /// @notice Assets the vault could pay out in this block, idle and strategies together.
    function availableLiquidity() public view returns (uint256 liquidity) {
        liquidity = totalIdle();
        uint256 length = _strategies.length;
        for (uint256 i = 0; i < length; ++i) {
            address strategy = _strategies[i];
            uint256 debt = _strategyParams[strategy].debt;
            if (debt == 0) continue;
            liquidity += Math.min(debt, IStrategy(strategy).availableLiquidity());
        }
    }

    /// @notice What the open queue requests are worth now.
    function queuedAssets() public view returns (uint256) {
        if (address(withdrawalQueue) == address(0)) return 0;
        return _convertToAssets(withdrawalQueue.pendingShares(), Math.Rounding.Ceil);
    }

    // ------------------------------------------------------------------------------------------------
    // Strategies
    // ------------------------------------------------------------------------------------------------

    function addStrategy(address strategy, uint128 debtLimit) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_strategies.length >= MAX_STRATEGIES) revert TooManyStrategies();
        if (_isListed(strategy)) revert StrategyAlreadyAdded(strategy);
        if (IStrategy(strategy).vault() != address(this) || IStrategy(strategy).asset() != asset()) {
            revert StrategyMismatch(strategy);
        }

        _strategyParams[strategy] = IUndercroftVault.StrategyParams({
            active: true,
            lastReport: uint40(block.timestamp),
            debt: 0,
            debtLimit: debtLimit
        });
        _strategies.push(strategy);
        emit StrategyAdded(strategy, debtLimit);
    }

    function setDebtLimit(address strategy, uint128 debtLimit) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!_isListed(strategy)) revert UnknownStrategy(strategy);
        _strategyParams[strategy].debtLimit = debtLimit;
        emit DebtLimitUpdated(strategy, debtLimit);
    }

    /// @notice Change the order strategies are drawn from. `order` has to be a permutation of the current list.
    function setStrategyOrder(address[] calldata order) external onlyRole(Roles.STRATEGIST) {
        uint256 length = order.length;
        if (length != _strategies.length) revert InvalidStrategyOrder();
        for (uint256 i = 0; i < length; ++i) {
            if (!_isListed(order[i])) revert InvalidStrategyOrder();
            for (uint256 j = 0; j < i; ++j) {
                if (order[i] == order[j]) revert InvalidStrategyOrder();
            }
        }
        _strategies = order;
        emit StrategyOrderUpdated(order);
    }

    /// @notice Move idle assets into a strategy. Assets that queued users are waiting for cannot be moved.
    function allocate(address strategy, uint256 amount) external nonReentrant whenNotPaused onlyRole(Roles.STRATEGIST) {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        if (!params.active) revert StrategyNotActive(strategy);

        uint256 free = totalIdle().saturatingSub(queuedAssets());
        if (amount > free) revert InsufficientIdle(free, amount);
        uint256 newDebt = params.debt + amount;
        if (newDebt > params.debtLimit) revert DebtLimitExceeded(strategy, newDebt, params.debtLimit);

        params.debt = newDebt.toUint128();
        totalDebt += amount;
        IERC20(asset()).safeTransfer(strategy, amount);
        IStrategy(strategy).invest(amount);
        emit Allocated(strategy, amount);
    }

    /// @notice Bring assets back to idle. Takes what is available if `amount` is not.
    function deallocate(
        address strategy,
        uint256 amount
    ) external nonReentrant onlyRole(Roles.STRATEGIST) returns (uint256) {
        if (!_isListed(strategy)) revert UnknownStrategy(strategy);
        return _pull(strategy, amount);
    }

    /// @notice Book the gain or loss of a strategy since its last report.
    function report(
        address strategy
    ) external nonReentrant onlyRole(Roles.KEEPER) returns (uint256 gain, uint256 loss) {
        if (!_isListed(strategy)) revert UnknownStrategy(strategy);
        _accrueFees();
        return _report(strategy);
    }

    /// @notice Wind a strategy down: book its result, stop allocations and pull everything that can be pulled.
    /// @dev Can be called again if the strategy was not liquid enough the first time. It leaves the list once
    ///      its debt is zero.
    function retireStrategy(address strategy) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!_isListed(strategy)) revert UnknownStrategy(strategy);
        _accrueFees();
        _report(strategy);

        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        params.active = false;
        _pull(strategy, params.debt);
        emit StrategyRetired(strategy, params.debt);
        if (params.debt == 0) _removeFromList(strategy);
    }

    /// @notice Last resort for a strategy that is stuck or reverting. Its whole debt becomes a loss.
    /// @dev Deliberately does not call the strategy, and accrues fees only after it is gone. If something is
    ///      recovered later, add the strategy again and report it.
    function writeOffStrategy(address strategy) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!_isListed(strategy)) revert UnknownStrategy(strategy);
        uint256 debt = _strategyParams[strategy].debt;

        totalDebt -= debt;
        _setLockedProfit(lockedProfitNow().saturatingSub(debt));
        _removeFromList(strategy);
        _accrueFees();
        emit StrategyWrittenOff(strategy, debt);
    }

    // ------------------------------------------------------------------------------------------------
    // Admin
    // ------------------------------------------------------------------------------------------------

    function accrueFees() external nonReentrant {
        _accrueFees();
    }

    function setFees(
        uint16 performanceFeeBps_,
        uint16 managementFeeBps_
    ) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        if (performanceFeeBps_ > MAX_PERFORMANCE_FEE) revert FeeTooHigh(performanceFeeBps_, MAX_PERFORMANCE_FEE);
        if (managementFeeBps_ > MAX_MANAGEMENT_FEE) revert FeeTooHigh(managementFeeBps_, MAX_MANAGEMENT_FEE);
        _accrueFees();
        performanceFeeBps = performanceFeeBps_;
        managementFeeBps = managementFeeBps_;
        emit FeesUpdated(performanceFeeBps_, managementFeeBps_);
    }

    function setFeeRecipient(address feeRecipient_) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        _accrueFees();
        feeRecipient = feeRecipient_;
        emit FeeRecipientUpdated(feeRecipient_);
    }

    function setProfitUnlockPeriod(uint64 period) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        if (period < MIN_UNLOCK_PERIOD || period > MAX_UNLOCK_PERIOD) revert UnlockPeriodOutOfRange(period);
        _accrueFees();
        profitUnlockPeriod = period;
        emit ProfitUnlockPeriodUpdated(period);
    }

    /// @param depositCap_ In assets. `type(uint256).max` for no cap.
    function setDepositCap(uint256 depositCap_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        depositCap = depositCap_;
        emit DepositCapUpdated(depositCap_);
    }

    function pause() external onlyRole(Roles.GUARDIAN) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    // Same getters V1 had as constants, off-chain tooling reads them.
    // solhint-disable func-name-mixedcase
    function STRATEGIST_ROLE() public pure returns (bytes32) {
        return Roles.STRATEGIST;
    }

    function KEEPER_ROLE() public pure returns (bytes32) {
        return Roles.KEEPER;
    }

    function GUARDIAN_ROLE() public pure returns (bytes32) {
        return Roles.GUARDIAN;
    }

    function UPGRADER_ROLE() public pure returns (bytes32) {
        return Roles.UPGRADER;
    }
    // solhint-enable func-name-mixedcase

    // ------------------------------------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------------------------------------

    /// @dev Mint the fee shares owed since the last accrual. Has to run before anything that changes the
    ///      supply, the share price or a fee parameter.
    function _accrueFees() internal {
        (uint256 feeShares, uint256 mark) = _pendingFees();
        lastFeeAccrual = uint64(block.timestamp);
        highWaterMark = mark;
        if (feeShares == 0) return;
        _mint(feeRecipient, feeShares);
        emit FeesAccrued(feeShares, mark);
    }

    /// @return feeShares Shares `_accrueFees` would mint now.
    /// @return mark High-water mark after minting them.
    function _pendingFees() internal view returns (uint256 feeShares, uint256 mark) {
        uint256 supply = totalSupply();
        uint256 assets = totalAssets();
        // nobody to charge: the next depositor starts from whatever the price is
        if (supply == 0) return (0, FeeMath.price(assets, 0, VIRTUAL_SHARES));

        mark = highWaterMark;
        uint256 fee = FeeMath.managementFee(assets, managementFeeBps, block.timestamp - lastFeeAccrual);
        uint256 price = FeeMath.price(assets - fee, supply, VIRTUAL_SHARES);
        fee += FeeMath.performanceFee(price, mark, supply, performanceFeeBps);

        feeShares = FeeMath.toShares(fee, assets, supply, VIRTUAL_SHARES);
        mark = Math.max(mark, FeeMath.price(assets, supply + feeShares, VIRTUAL_SHARES));
    }

    /// @dev Expects fees to be accrued already.
    function _report(address strategy) internal returns (uint256 gain, uint256 loss) {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        uint256 value = IStrategy(strategy).totalAssets();
        uint256 debt = params.debt;

        if (value < debt) {
            loss = debt - value;
            _bookLoss(strategy, value, loss);
            return (0, loss);
        }

        gain = value - debt;
        if (gain > 0) {
            // A pending loss elsewhere already weighs on the share price. Book it before the new gain is
            // locked, otherwise the two would cancel out and the gain would show at once.
            _bookPendingLosses();
            _setLockedProfit(lockedProfitNow() + gain);
            totalDebt += gain;
            params.debt = value.toUint128();
        }
        params.lastReport = uint40(block.timestamp);
        emit StrategyReported(strategy, gain, 0, value);
    }

    function _bookPendingLosses() internal {
        uint256 length = _strategies.length;
        for (uint256 i = 0; i < length; ++i) {
            address strategy = _strategies[i];
            uint256 debt = _strategyParams[strategy].debt;
            if (debt == 0) continue;
            uint256 value = IStrategy(strategy).totalAssets();
            if (value < debt) _bookLoss(strategy, value, debt - value);
        }
    }

    function _bookLoss(address strategy, uint256 value, uint256 loss) internal {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        params.debt = value.toUint128();
        params.lastReport = uint40(block.timestamp);
        totalDebt -= loss;
        _setLockedProfit(lockedProfitNow().saturatingSub(loss));
        emit StrategyReported(strategy, 0, loss, value);
    }

    /// @dev Restarts the unlock period for the whole amount.
    function _setLockedProfit(uint256 amount) internal {
        lockedProfit = amount;
        lastReport = uint64(block.timestamp);
    }

    /// @dev Withdraw up to `amount` from a strategy, limited by its debt and its liquidity.
    function _pull(address strategy, uint256 amount) internal returns (uint256 received) {
        IUndercroftVault.StrategyParams storage params = _strategyParams[strategy];
        uint256 debt = params.debt;
        amount = Math.min(amount, Math.min(debt, IStrategy(strategy).availableLiquidity()));
        if (amount == 0) return 0;

        uint256 idleBefore = totalIdle();
        IStrategy(strategy).withdraw(amount);
        received = totalIdle() - idleBefore;

        uint256 repaid = Math.min(received, debt);
        params.debt = (debt - repaid).toUint128();
        totalDebt -= repaid;
        emit Deallocated(strategy, received);
    }

    function _withdraw(
        address caller,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal override {
        uint256 idle = totalIdle();
        uint256 length = _strategies.length;
        for (uint256 i = 0; i < length && idle < assets; ++i) {
            idle += _pull(_strategies[i], assets - idle);
        }
        if (idle < assets) revert InsufficientLiquidity(idle, assets);
        super._withdraw(caller, receiver, owner, assets, shares);
    }

    function _removeFromList(address strategy) internal {
        uint256 length = _strategies.length;
        // shift instead of swap, the order matters
        bool found;
        for (uint256 i = 0; i < length; ++i) {
            if (found) _strategies[i - 1] = _strategies[i];
            else if (_strategies[i] == strategy) found = true;
        }
        _strategies.pop();
        delete _strategyParams[strategy];
        emit StrategyRemoved(strategy);
    }

    /// @dev `lastReport` is set when a strategy is added and cleared when it is removed.
    function _isListed(address strategy) internal view returns (bool) {
        return _strategyParams[strategy].lastReport != 0;
    }

    /// @dev Queued requests come first: other owners only get what is left after them.
    function _liquidityFor(address owner) internal view returns (uint256) {
        uint256 liquidity = availableLiquidity();
        if (owner == address(withdrawalQueue)) return liquidity;
        return liquidity.saturatingSub(queuedAssets());
    }

    function _convertToShares(uint256 assets, Math.Rounding rounding) internal view override returns (uint256) {
        (uint256 feeShares, ) = _pendingFees();
        return assets.mulDiv(totalSupply() + feeShares + VIRTUAL_SHARES, totalAssets() + 1, rounding);
    }

    function _convertToAssets(uint256 shares, Math.Rounding rounding) internal view override returns (uint256) {
        (uint256 feeShares, ) = _pendingFees();
        return shares.mulDiv(totalAssets() + 1, totalSupply() + feeShares + VIRTUAL_SHARES, rounding);
    }

    function _decimalsOffset() internal pure override returns (uint8) {
        return DECIMALS_OFFSET;
    }

    function _authorizeUpgrade(address) internal override onlyRole(Roles.UPGRADER) {}
}
