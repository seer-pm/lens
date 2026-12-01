// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IAlgebraSwapRouter} from "./LensQuoter.sol";

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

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
///         from sDAI through the sDAI ERC-4626 vault (at its share price, no pool), and swaps
///         sDAI to and from the outcome token on Swapr (Algebra) in the same transaction.
///
///         The Swapr WXDAI/sDAI pool is thin, so routing the conversion through it gives bad
///         prices and can need more gas than a block holds; the vault has neither problem.
///
/// @dev    - Built only for WXDAI, sDAI, and Seer's wrapped outcome tokens: standard ERC-20s
///           that revert on failure (so return values are not checked), charge no transfer
///           fees, and have no transfer hooks. Other tokens are out of scope.
///         - `collateral` is `address(0)` for native xDAI or `WXDAI`; anything else reverts.
///         - Tokens are only ever pulled from `msg.sender`; refunds go back to `msg.sender`.
///         - Exact-in swaps must consume their whole input: Algebra stops early when a pool runs
///           out of liquidity, and since the input was pulled up front, the rest would be
///           stranded here. Exact-out swaps are full-fill by Swapr's own check.
///         - No owner, no storage, no reentrancy guard. Each call works only with the tokens it
///           brings in and returns the router to the balances it started with, so the standing
///           approvals to the vault and router guard nothing. Tokens sent here directly stay
///           here; no call pays them out.
contract SDaiSwapRouter {
    error InvalidCollateral();
    error InvalidMsgValue();
    error InsufficientOutput();
    error InvalidRecipient();
    error NativeTransferFailed();
    error OnlyWXDAI();
    error PartialFill();

    address public immutable WXDAI;
    address public immutable SDAI;
    address public immutable SWAPR_ROUTER;

    constructor(address wxdai, address sdai, address swaprRouter) {
        require(ISavingsVault(sdai).asset() == wxdai, InvalidCollateral());
        WXDAI = wxdai;
        SDAI = sdai;
        SWAPR_ROUTER = swaprRouter;
        IERC20(wxdai).approve(sdai, type(uint256).max);
        IERC20(sdai).approve(swaprRouter, type(uint256).max);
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
    ) external payable returns (uint256 amountOut) {
        _checkRecipient(recipient);
        _pullCollateral(collateral, amountIn);
        uint256 sdaiBefore = IERC20(SDAI).balanceOf(address(this));
        uint256 shares = ISavingsVault(SDAI).deposit(amountIn, address(this));
        amountOut = IAlgebraSwapRouter(SWAPR_ROUTER)
            .exactInputSingle(
                IAlgebraSwapRouter.ExactInputSingleParams({
                    tokenIn: SDAI,
                    tokenOut: tokenOut,
                    recipient: recipient,
                    deadline: deadline,
                    amountIn: shares,
                    amountOutMinimum: amountOutMin,
                    limitSqrtPrice: 0
                })
            );
        if (IERC20(SDAI).balanceOf(address(this)) != sdaiBefore) revert PartialFill();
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
    ) external payable returns (uint256 amountIn) {
        _checkRecipient(recipient);
        _pullCollateral(collateral, amountInMax);
        uint256 shares = ISavingsVault(SDAI).deposit(amountInMax, address(this));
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
    ) external returns (uint256 amountOut) {
        _checkCollateral(collateral);
        _checkRecipient(recipient);
        uint256 inBefore = IERC20(tokenIn).balanceOf(address(this));
        IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        IERC20(tokenIn).approve(SWAPR_ROUTER, amountIn);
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
        if (IERC20(tokenIn).balanceOf(address(this)) != inBefore) revert PartialFill();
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
    ) external returns (uint256 amountIn) {
        _checkCollateral(collateral);
        _checkRecipient(recipient);
        uint256 inBefore = IERC20(tokenIn).balanceOf(address(this));
        IERC20(tokenIn).transferFrom(msg.sender, address(this), amountInMax);
        IERC20(tokenIn).approve(SWAPR_ROUTER, amountInMax);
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
            IERC20(tokenIn).approve(SWAPR_ROUTER, 0);
            IERC20(tokenIn).transfer(msg.sender, amountInMax - amountIn);
        }
        // Swapr pays WXDAI from its own xDAI when it holds some, so its reported input can
        // differ from what left here; anything left over would be stranded.
        if (IERC20(tokenIn).balanceOf(address(this)) != inBefore) revert PartialFill();
        uint256 assets = ISavingsVault(SDAI).redeem(shares, address(this), address(this));
        if (assets < amountOut) revert InsufficientOutput();
        _pushCollateral(collateral, recipient, assets);
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Helpers
    // ══════════════════════════════════════════════════════════════════════════

    function _checkCollateral(address collateral) internal view {
        if (collateral != address(0) && collateral != WXDAI) revert InvalidCollateral();
    }

    /// @dev Zero would burn native proceeds; this contract would lock them; WXDAI would treat
    ///      native proceeds as a deposit credited to this contract.
    function _checkRecipient(address recipient) internal view {
        if (recipient == address(0) || recipient == address(this) || recipient == WXDAI) {
            revert InvalidRecipient();
        }
    }

    /// @dev Leaves `amount` WXDAI in this contract, taken from msg.value or from msg.sender.
    function _pullCollateral(address collateral, uint256 amount) internal {
        _checkCollateral(collateral);
        if (collateral == address(0)) {
            if (msg.value != amount) revert InvalidMsgValue();
            IWXDAI(WXDAI).deposit{value: amount}();
        } else {
            if (msg.value != 0) revert InvalidMsgValue();
            IERC20(WXDAI).transferFrom(msg.sender, address(this), amount);
        }
    }

    /// @dev Sends `amount` WXDAI held here to `to`, unwrapped to xDAI when collateral is native.
    ///      Native sends hand control to `to`, which can call back in: keep every call to this
    ///      the last step of its function, after all balance checks.
    function _pushCollateral(address collateral, address to, uint256 amount) internal {
        if (collateral == address(0)) {
            IWXDAI(WXDAI).withdraw(amount);
            (bool ok,) = to.call{value: amount}("");
            if (!ok) revert NativeTransferFailed();
        } else {
            IERC20(WXDAI).transfer(to, amount);
        }
    }
}
