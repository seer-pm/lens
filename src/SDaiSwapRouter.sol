// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {IAlgebraSwapRouter} from "./LensQuoter.sol";

interface IWXDAI {
    function deposit() external payable;
    function withdraw(uint256 wad) external;
}

interface ISavingsVault {
    function asset() external view returns (address);
    function deposit(uint256 assets, address receiver) external returns (uint256 shares);
    function redeem(uint256 shares, address receiver, address owner)
        external
        returns (uint256 assets);
    function previewWithdraw(uint256 assets) external view returns (uint256 shares);
}

/// @title SDaiSwapRouter
/// @notice Gnosis router for Seer markets that trade against sDAI. Converts xDAI / WXDAI to and
///         from sDAI through the sDAI ERC-4626 vault (at its share price, no pool), and swaps sDAI to and
///         from the outcome token on Swapr (Algebra) in the same transaction.
///
///         The Swapr WXDAI/sDAI pool is thin, so routing the conversion through it gives bad
///         prices and can need more gas than a block holds; the vault has neither problem.
///
/// @dev    - `collateral` is `address(0)` for native xDAI or `WXDAI`; anything else reverts.
///         - Tokens are only ever pulled from `msg.sender`; refunds go back to `msg.sender`.
///         - Only standard ERC-20 outcome tokens are supported, such as Seer's wrapped outcomes.
///           Fee-on-transfer, rebasing, or otherwise nonstandard tokens are out of scope: the
///           balance checks below catch some of them but do not make them safe. For example, a
///           sender-side fee, a tax on refunds, or a `balanceOf` that fails (read as 0) can
///           make the reported amounts differ from what the user actually paid or received.
///         - Amounts are checked against this call's balance changes: exact-in swaps must
///           consume their whole input (Algebra stops early when a pool runs out of liquidity),
///           pulled tokens must arrive in full, and buy minimums and exact outputs are checked
///           against the recipient's net balance gain.
///         - The only external calls are to the immutable WXDAI, sDAI vault, and Swapr router,
///           plus `balanceOf` / `transferFrom` / `transfer` / `approve` on the caller-chosen
///           outcome token.
///         - No owner and no custodial accounting. Each call works only with the tokens it
///           brings in and returns the router to the balances it started with, so the standing
///           approvals to the vault and router guard nothing. Tokens sent here directly stay
///           here; no call pays them out. The only storage write is Solady's reentrancy guard,
///           which uses a storage slot instead of transient storage outside mainnet.
contract SDaiSwapRouter is ReentrancyGuardTransient {
    using SafeTransferLib for address;

    error InvalidCollateral();
    error InvalidMsgValue();
    error InsufficientOutput();
    error InvalidRecipient();
    error OnlyWXDAI();
    error PartialFill();
    error TransferMismatch();

    address public immutable WXDAI;
    address public immutable SDAI;
    address public immutable SWAPR_ROUTER;

    constructor(address wxdai, address sdai, address swaprRouter) {
        require(ISavingsVault(sdai).asset() == wxdai, InvalidCollateral());
        WXDAI = wxdai;
        SDAI = sdai;
        SWAPR_ROUTER = swaprRouter;
        wxdai.safeApprove(sdai, type(uint256).max);
        sdai.safeApprove(swaprRouter, type(uint256).max);
    }

    /// @dev Only WXDAI.withdraw sends xDAI here. WXDAI forwards 2300 gas, so keep this minimal.
    receive() external payable {
        if (msg.sender != WXDAI) revert OnlyWXDAI();
    }

    // ══════════════════════════════════════════════════════════════════════════
    // BUY: collateral -> sDAI (vault) -> tokenOut (Swapr)
    // ══════════════════════════════════════════════════════════════════════════

    /// @notice Spends exactly `amountIn` collateral; sends at least `amountOutMin` tokenOut to
    ///         `recipient`.
    function buyExactIn(
        address collateral,
        uint256 amountIn,
        address tokenOut,
        uint256 amountOutMin,
        address recipient,
        uint256 deadline
    ) external payable nonReentrant returns (uint256 amountOut) {
        _checkRecipient(recipient);
        _pullCollateral(collateral, amountIn);
        uint256 sdaiBefore = SDAI.balanceOf(address(this));
        uint256 shares = ISavingsVault(SDAI).deposit(amountIn, address(this));
        uint256 outBefore = tokenOut.balanceOf(recipient);
        IAlgebraSwapRouter(SWAPR_ROUTER)
            .exactInputSingle(
                IAlgebraSwapRouter.ExactInputSingleParams({
                    tokenIn: SDAI,
                    tokenOut: tokenOut,
                    recipient: recipient,
                    deadline: deadline,
                    amountIn: shares,
                    amountOutMinimum: 0,
                    limitSqrtPrice: 0
                })
            );
        if (SDAI.balanceOf(address(this)) != sdaiBefore) revert PartialFill();
        amountOut = tokenOut.balanceOf(recipient) - outBefore;
        if (amountOut < amountOutMin) revert InsufficientOutput();
    }

    /// @notice Sends exactly `amountOut` tokenOut to `recipient`, spending at most `amountInMax`
    ///         collateral. Unspent collateral is refunded to `msg.sender` in the same form.
    function buyExactOut(
        address collateral,
        uint256 amountInMax,
        address tokenOut,
        uint256 amountOut,
        address recipient,
        uint256 deadline
    ) external payable nonReentrant returns (uint256 amountIn) {
        _checkRecipient(recipient);
        _pullCollateral(collateral, amountInMax);
        uint256 shares = ISavingsVault(SDAI).deposit(amountInMax, address(this));
        uint256 outBefore = tokenOut.balanceOf(recipient);
        uint256 sharesUsed = IAlgebraSwapRouter(SWAPR_ROUTER)
            .exactOutputSingle(
                IAlgebraSwapRouter.ExactOutputSingleParams({
                    tokenIn: SDAI,
                    tokenOut: tokenOut,
                    fee: 0,
                    recipient: recipient,
                    deadline: deadline,
                    amountOut: amountOut,
                    amountInMaximum: shares,
                    limitSqrtPrice: 0
                })
            );
        if (tokenOut.balanceOf(recipient) - outBefore < amountOut) revert InsufficientOutput();
        uint256 refund;
        if (shares > sharesUsed) {
            refund = ISavingsVault(SDAI).redeem(shares - sharesUsed, address(this), address(this));
            _pushCollateral(collateral, msg.sender, refund);
        }
        amountIn = amountInMax - refund;
    }

    // ══════════════════════════════════════════════════════════════════════════
    // SELL: tokenIn -> sDAI (Swapr) -> collateral (vault)
    // ══════════════════════════════════════════════════════════════════════════

    /// @notice Spends exactly `amountIn` tokenIn; sends at least `amountOutMin` collateral to
    ///         `recipient`. Slippage is checked on the final collateral amount.
    function sellExactIn(
        address tokenIn,
        uint256 amountIn,
        address collateral,
        uint256 amountOutMin,
        address recipient,
        uint256 deadline
    ) external nonReentrant returns (uint256 amountOut) {
        _checkCollateral(collateral);
        _checkRecipient(recipient);
        uint256 inBefore = _pullExact(tokenIn, amountIn);
        tokenIn.safeApprove(SWAPR_ROUTER, amountIn);
        uint256 shares = IAlgebraSwapRouter(SWAPR_ROUTER)
            .exactInputSingle(
                IAlgebraSwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: SDAI,
                    recipient: address(this),
                    deadline: deadline,
                    amountIn: amountIn,
                    amountOutMinimum: 0,
                    limitSqrtPrice: 0
                })
            );
        if (tokenIn.balanceOf(address(this)) != inBefore) revert PartialFill();
        amountOut = ISavingsVault(SDAI).redeem(shares, address(this), address(this));
        if (amountOut < amountOutMin) revert InsufficientOutput();
        _pushCollateral(collateral, recipient, amountOut);
    }

    /// @notice Sends at least `amountOut` collateral to `recipient` (vault rounding can add a
    ///         few wei), spending at most `amountInMax` tokenIn. Unspent tokenIn is refunded to
    ///         `msg.sender`.
    function sellExactOut(
        address tokenIn,
        uint256 amountInMax,
        address collateral,
        uint256 amountOut,
        address recipient,
        uint256 deadline
    ) external nonReentrant returns (uint256 amountIn) {
        _checkCollateral(collateral);
        _checkRecipient(recipient);
        uint256 inBefore = _pullExact(tokenIn, amountInMax);
        tokenIn.safeApprove(SWAPR_ROUTER, amountInMax);
        uint256 shares = ISavingsVault(SDAI).previewWithdraw(amountOut);
        amountIn = IAlgebraSwapRouter(SWAPR_ROUTER)
            .exactOutputSingle(
                IAlgebraSwapRouter.ExactOutputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: SDAI,
                    fee: 0,
                    recipient: address(this),
                    deadline: deadline,
                    amountOut: shares,
                    amountInMaximum: amountInMax,
                    limitSqrtPrice: 0
                })
            );
        if (amountInMax > amountIn) {
            tokenIn.safeApprove(SWAPR_ROUTER, 0);
            tokenIn.safeTransfer(msg.sender, amountInMax - amountIn);
        }
        // Swapr pays WXDAI from its own xDAI when it holds some, so its reported input can
        // differ from what left here; anything left over would be stranded.
        if (tokenIn.balanceOf(address(this)) != inBefore) revert PartialFill();
        uint256 assets = ISavingsVault(SDAI).redeem(shares, address(this), address(this));
        if (assets < amountOut) revert InsufficientOutput();
        _pushCollateral(collateral, recipient, assets);
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Collateral helpers
    // ══════════════════════════════════════════════════════════════════════════

    function _checkCollateral(address collateral) internal view {
        if (collateral != address(0) && collateral != WXDAI) revert InvalidCollateral();
    }

    /// @dev Zero would burn native proceeds; this contract would lock them.
    function _checkRecipient(address recipient) internal view {
        if (recipient == address(0) || recipient == address(this)) revert InvalidRecipient();
    }

    /// @dev Pulls `amount` of `token` from msg.sender and requires all of it to arrive, so a
    ///      taxed transfer can't be topped up from tokens someone else left here. Returns the
    ///      balance before the pull, which the swap must bring this contract back to.
    function _pullExact(address token, uint256 amount) internal returns (uint256 balanceBefore) {
        balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) != balanceBefore + amount) revert TransferMismatch();
    }

    /// @dev Leaves `amount` WXDAI in this contract, taken from msg.value or from msg.sender.
    function _pullCollateral(address collateral, uint256 amount) internal {
        _checkCollateral(collateral);
        if (collateral == address(0)) {
            if (msg.value != amount) revert InvalidMsgValue();
            IWXDAI(WXDAI).deposit{value: amount}();
        } else {
            if (msg.value != 0) revert InvalidMsgValue();
            WXDAI.safeTransferFrom(msg.sender, address(this), amount);
        }
    }

    /// @dev Sends `amount` WXDAI held here to `to`, unwrapped to xDAI when collateral is native.
    function _pushCollateral(address collateral, address to, uint256 amount) internal {
        if (collateral == address(0)) {
            IWXDAI(WXDAI).withdraw(amount);
            to.safeTransferETH(amount);
        } else {
            WXDAI.safeTransfer(to, amount);
        }
    }
}
