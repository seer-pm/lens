// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {ILensQuoter} from "./ILensQuoter.sol";

/// @title LensQuoter
/// @notice Single, chain-agnostic quoter + calldata builder for official DEX routers.
///         One bytecode is deployed on every chain; per-chain venues (Uniswap V3,
///         Uniswap V4, Uniswap V4 hooked pools, Swapr V3/Algebra) are wired up via
///         constructor-set immutables. Passing address(0) for a venue's dependency
///         disables that venue: it is skipped in `getQuotes` and builders revert
///         `UnsupportedAMM` / `NoRoute` as appropriate.
contract LensQuoter is ILensQuoter {
    address public immutable override WNATIVE;
    address public immutable override V3_FACTORY;
    address public immutable override V3_QUOTER;
    address public immutable override V3_SWAP_ROUTER;
    address public immutable override V4_POOL_MANAGER;
    address public immutable override V4_QUOTER;
    address public immutable override V4_ROUTER;
    address public immutable override SWAPR_POOL_DEPLOYER;
    address public immutable override SWAPR_QUOTER;
    address public immutable override SWAPR_SWAP_ROUTER;

    constructor(
        address wnative_,
        address v3Factory_,
        address v3Quoter_,
        address v3SwapRouter_,
        address v4PoolManager_,
        address v4Quoter_,
        address v4Router_,
        address swaprPoolDeployer_,
        address swaprQuoter_,
        address swaprSwapRouter_
    ) payable {
        WNATIVE = wnative_;
        V3_FACTORY = v3Factory_;
        V3_QUOTER = v3Quoter_;
        V3_SWAP_ROUTER = v3SwapRouter_;
        V4_POOL_MANAGER = v4PoolManager_;
        V4_QUOTER = v4Quoter_;
        V4_ROUTER = v4Router_;
        SWAPR_POOL_DEPLOYER = swaprPoolDeployer_;
        SWAPR_QUOTER = swaprQuoter_;
        SWAPR_SWAP_ROUTER = swaprSwapRouter_;
    }

    // ══════════════════════════════════════════════════════════════════════════
    // QUOTING
    // ══════════════════════════════════════════════════════════════════════════

    /// @inheritdoc ILensQuoter
    function getQuotes(bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount)
        public
        override
        returns (Quote memory best, Quote[] memory quotes)
    {
        unchecked {
            bool hasV3 = V3_QUOTER != address(0);
            bool hasV4 = V4_QUOTER != address(0);
            bool hasSwapr = SWAPR_QUOTER != address(0);

            uint256 n = (hasV3 ? 4 : 0) + (hasV4 ? 4 : 0) + (hasSwapr ? 1 : 0);
            quotes = new Quote[](n);
            uint256 j;

            // --- Uniswap v3 (fees in v3 units; store bps in Quote) ---
            if (hasV3) {
                uint24[4] memory fees = [uint24(100), uint24(500), uint24(3000), uint24(10000)];
                for (uint256 i; i != fees.length; ++i) {
                    (uint256 aIn, uint256 aOut) =
                        quoteV3(exactOut, tokenIn, tokenOut, fees[i], swapAmount);
                    quotes[j++] = Quote(AMM.UNI_V3, fees[i] / 100, aIn, aOut);
                }
            }

            // --- Uniswap v4 (no-hook) ---
            // Keep fee<->spacing paired so the builder can reconstruct spacing from feeBps:
            if (hasV4) {
                uint24[4] memory v4Fees = [uint24(100), uint24(500), uint24(3000), uint24(10000)];
                int24[4] memory v4Spaces = [int24(1), int24(10), int24(60), int24(200)];
                for (uint256 i; i != v4Fees.length; ++i) {
                    (uint256 aIn, uint256 aOut) = quoteV4(
                        exactOut, tokenIn, tokenOut, v4Fees[i], v4Spaces[i], address(0), swapAmount
                    );
                    quotes[j++] = Quote(AMM.UNI_V4, uint16(v4Fees[i] / 100), aIn, aOut); // 1/5/30/100 bps
                }
            }

            // --- Swapr V3 (Algebra) ---
            if (hasSwapr) {
                (uint256 aIn, uint256 aOut, uint256 feeBps) =
                    quoteSwapr(exactOut, tokenIn, tokenOut, swapAmount);
                quotes[j++] = Quote(AMM.SWAPR_V3, feeBps, aIn, aOut);
            }

            best = _pickBest(exactOut, quotes);
        }
    }

    function _pickBest(bool exactOut, Quote[] memory qs) internal pure returns (Quote memory best) {
        unchecked {
            bool init;
            for (uint256 i; i != qs.length; ++i) {
                Quote memory q = qs[i];
                // skip unavailable
                if (q.amountIn == 0 && q.amountOut == 0) continue;

                if (!init) {
                    best = q;
                    init = true;
                    continue;
                }

                if (!exactOut) {
                    // maximize amountOut
                    if (q.amountOut > best.amountOut) {
                        best = q;
                    } else if (q.amountOut == best.amountOut) {
                        if (q.amountIn < best.amountIn) best = q;
                        else if (q.amountIn == best.amountIn && q.feeBps < best.feeBps) best = q;
                    }
                } else {
                    // minimize amountIn
                    if (q.amountIn < best.amountIn) {
                        best = q;
                    } else if (q.amountIn == best.amountIn) {
                        if (q.amountOut > best.amountOut) best = q;
                        else if (q.amountOut == best.amountOut && q.feeBps < best.feeBps) best = q;
                    }
                }
            }
        }
    }

    // Single-venue quoting (internal — not part of the public API):

    function quoteV3(
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint24 fee,
        uint256 swapAmount
    ) internal returns (uint256 amountIn, uint256 amountOut) {
        unchecked {
            if (V3_QUOTER == address(0)) return (0, 0);
            if (swapAmount == 0) return (0, 0);

            address tIn = tokenIn == address(0) ? WNATIVE : tokenIn;
            address tOut = tokenOut == address(0) ? WNATIVE : tokenOut;

            if (IUniswapV3Factory(V3_FACTORY).getPool(tIn, tOut, fee) == address(0)) return (0, 0);

            uint160 sqrtPriceLimitX96 =
                tIn < tOut ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;

            if (!exactOut) {
                try IQuoter(V3_QUOTER)
                    .quoteExactInputSingle(
                        IQuoter.QuoteExactInputSingleParams({
                            tokenIn: tIn,
                            tokenOut: tOut,
                            amountIn: swapAmount,
                            fee: fee,
                            sqrtPriceLimitX96: sqrtPriceLimitX96
                        })
                    ) returns (
                    uint256 amtOut, uint160, uint32, uint256
                ) {
                    return (swapAmount, amtOut);
                } catch {
                    return (0, 0);
                }
            } else {
                try IQuoter(V3_QUOTER)
                    .quoteExactOutputSingle(
                        IQuoter.QuoteExactOutputSingleParams({
                            tokenIn: tIn,
                            tokenOut: tOut,
                            amount: swapAmount,
                            fee: fee,
                            sqrtPriceLimitX96: sqrtPriceLimitX96
                        })
                    ) returns (
                    uint256 amtIn, uint160, uint32, uint256
                ) {
                    return (amtIn, swapAmount);
                } catch {
                    return (0, 0);
                }
            }
        }
    }

    function quoteV4(
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint24 fee,
        int24 tickSpacing,
        address hooks,
        uint256 swapAmount
    ) internal returns (uint256 amountIn, uint256 amountOut) {
        unchecked {
            if (V4_QUOTER == address(0)) return (0, 0);
            if (swapAmount == 0) return (0, 0);
            if (swapAmount > type(uint128).max) return (0, 0);

            // V4 uses native address(0); do not wrap to WNATIVE.
            (address currency0, address currency1, bool zeroForOne) = _sortTokens(tokenIn, tokenOut);

            IV4Quoter.QuoteExactSingleParams memory params = IV4Quoter.QuoteExactSingleParams({
                poolKey: IV4Quoter.PoolKey({
                    currency0: currency0,
                    currency1: currency1,
                    fee: fee,
                    tickSpacing: tickSpacing,
                    hooks: hooks
                }),
                zeroForOne: zeroForOne,
                exactAmount: uint128(swapAmount),
                hookData: ""
            });

            if (!exactOut) {
                try IV4Quoter(V4_QUOTER).quoteExactInputSingle(params) returns (
                    uint256 amtOut, uint256
                ) {
                    return (swapAmount, amtOut);
                } catch {
                    return (0, 0);
                }
            } else {
                try IV4Quoter(V4_QUOTER).quoteExactOutputSingle(params) returns (
                    uint256 amtIn, uint256
                ) {
                    return (amtIn, swapAmount);
                } catch {
                    return (0, 0);
                }
            }
        }
    }

    function quoteSwapr(bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount)
        internal
        returns (uint256 amountIn, uint256 amountOut, uint256 feeBps)
    {
        unchecked {
            if (SWAPR_QUOTER == address(0)) return (0, 0, 0);
            if (swapAmount == 0) return (0, 0, 0);

            address tIn = tokenIn == address(0) ? WNATIVE : tokenIn;
            address tOut = tokenOut == address(0) ? WNATIVE : tokenOut;

            (address pool,) = _algebraPoolFor(tIn, tOut);
            if (!_isContract(pool)) return (0, 0, 0);

            feeBps = _poolFeeBps(pool);

            uint160 sqrtPriceLimitX96 =
                tIn < tOut ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;

            if (!exactOut) {
                try ISwaprQuoter(SWAPR_QUOTER)
                    .quoteExactInputSingle(tIn, tOut, swapAmount, sqrtPriceLimitX96) returns (
                    uint256 amtOut
                ) {
                    return (swapAmount, amtOut, feeBps);
                } catch {
                    return (0, 0, 0);
                }
            } else {
                try ISwaprQuoter(SWAPR_QUOTER)
                    .quoteExactOutputSingle(tIn, tOut, swapAmount, sqrtPriceLimitX96) returns (
                    uint256 amtIn
                ) {
                    return (amtIn, swapAmount, feeBps);
                } catch {
                    return (0, 0, 0);
                }
            }
        }
    }

    function _poolFeeBps(address pool) internal view returns (uint256 feeBps) {
        unchecked {
            (,, uint16 fee,,,,) = IAlgebraPoolState(pool).globalState();
            // Algebra fee is in hundredths of a bip (parts per million); convert to bps.
            feeBps = fee / 100;
        }
    }

    function _algebraPoolFor(address tokenA, address tokenB)
        internal
        view
        returns (address pool, bool zeroToOne)
    {
        (address token0, address token1, bool zF1) = _sortTokens(tokenA, tokenB);
        zeroToOne = zF1;
        pool = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            hex"ff",
                            SWAPR_POOL_DEPLOYER,
                            keccak256(abi.encode(token0, token1)),
                            SWAPR_POOL_INIT_CODE_HASH
                        )
                    )
                )
            )
        );
    }

    function _isContract(address a) internal view returns (bool) {
        return a.code.length != 0;
    }

    // ══════════════════════════════════════════════════════════════════════════
    // BUILDERS
    // ══════════════════════════════════════════════════════════════════════════

    function _targetFor(AMM source) internal view returns (address) {
        if (source == AMM.UNI_V3) return V3_SWAP_ROUTER;
        if (source == AMM.UNI_V4 || source == AMM.UNI_V4_HOOKED) return V4_ROUTER;
        if (source == AMM.SWAPR_V3) return SWAPR_SWAP_ROUTER;
        revert UnsupportedAMM();
    }

    function _wrapToken(AMM source, address token) internal view returns (address) {
        // V4 keeps native as address(0); V3/Swapr use WNATIVE in paths.
        if (source == AMM.UNI_V4 || source == AMM.UNI_V4_HOOKED) return token;
        return token == address(0) ? WNATIVE : token;
    }

    function _spacingFromBps(uint16 bps) internal pure returns (int24) {
        unchecked {
            if (bps == 1) return 1;
            if (bps == 5) return 10;
            if (bps == 30) return 60;
            if (bps == 100) return 200;
            return int24(uint24(bps));
        }
    }

    function _requiredMsgValue(
        bool exactOut,
        address tokenIn,
        uint256 swapAmount,
        uint256 amountLimit
    ) internal pure returns (uint256) {
        // tokenIn==ETH → exactIn: swapAmount, exactOut: amountLimit; else 0.
        return tokenIn == address(0) ? (exactOut ? amountLimit : swapAmount) : 0;
    }

    /// @inheritdoc ILensQuoter
    function buildBestSwap(
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 slippageBps,
        uint256 deadline,
        uint24 hookPoolFee,
        int24 hookTickSpacing,
        address hookAddress
    )
        public
        override
        returns (
            Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        )
    {
        unchecked {
            (best,) = getQuotes(exactOut, tokenIn, tokenOut, swapAmount);
            bool hasHookless = !(best.amountIn == 0 && best.amountOut == 0);

            // Prefer a V4 hooked pool when it beats the hookless single-hop.
            {
                uint256 beatAmount = hasHookless ? (exactOut ? best.amountIn : best.amountOut) : 0;
                (bool hookedOk, Quote memory hookedBest, address hookedTgt, bytes memory hookedData, uint256 hookedVal)
                = _tryBuildHooked(
                    to,
                    exactOut,
                    tokenIn,
                    tokenOut,
                    swapAmount,
                    slippageBps,
                    deadline,
                    hookPoolFee,
                    hookTickSpacing,
                    hookAddress,
                    beatAmount
                );
                if (hookedOk) {
                    best = hookedBest;
                    target = hookedTgt;
                    callData = hookedData;
                    uint256 hookedQuoted = exactOut ? hookedBest.amountIn : hookedBest.amountOut;
                    amountLimit = SlippageLib.limit(exactOut, hookedQuoted, slippageBps);
                    msgValue = hookedVal;
                    return (best, target, callData, amountLimit, msgValue);
                }
            }

            if (!hasHookless) revert NoRoute();

            uint256 quoted = exactOut ? best.amountIn : best.amountOut;
            amountLimit = SlippageLib.limit(exactOut, quoted, slippageBps);

            (target, callData) = _buildSingleHop(
                best, to, exactOut, tokenIn, tokenOut, swapAmount, amountLimit, deadline
            );
            msgValue = _requiredMsgValue(exactOut, tokenIn, swapAmount, amountLimit);
        }
    }

    /// @dev Wraps `buildBestSwap` in try/catch so a missing route on the direct
    ///      leg doesn't revert the whole ViaToken/ViaETH build.
    ///      Passes zero hooks — ViaETH/ViaToken run their own hooked candidate.
    function _bestSingleHop(
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 amount,
        uint256 slippageBps,
        uint256 deadline
    )
        internal
        returns (
            bool ok,
            Quote memory q,
            address target,
            bytes memory data,
            uint256 amountLimit,
            uint256 msgValue
        )
    {
        try this.buildBestSwap(
            to, exactOut, tokenIn, tokenOut, amount, slippageBps, deadline, 0, int24(0), address(0)
        )
        returns (Quote memory q_, address t_, bytes memory d_, uint256 l_, uint256 v_) {
            return (true, q_, t_, d_, l_, v_);
        } catch {
            return (false, q, address(0), bytes(""), 0, 0);
        }
    }

    // ── V4 hooked pools (exactIn / exactOut single-hop candidate) ──

    /// @dev Quote a V4 hooked pool via the official V4Quoter (unlock simulation,
    ///      including hook callbacks). Returns (0, 0) on failure (`quoteV4` catches).
    function _tryQuoteV4Hooked(
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 amount,
        uint24 fee,
        int24 tick,
        address hook
    ) internal returns (uint256 amountIn, uint256 amountOut) {
        if (V4_QUOTER == address(0)) return (0, 0);
        return quoteV4(exactOut, tokenIn, tokenOut, fee, tick, hook, amount);
    }

    /// @dev Build a hooked route if the quote beats `beatAmount` (or `beatAmount == 0`).
    ///      exactIn: beat on amountOut (higher wins); exactOut: beat on amountIn (lower wins).
    function _tryBuildHooked(
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 slippageBps,
        uint256 deadline,
        uint24 hookPoolFee,
        int24 hookTickSpacing,
        address hookAddress,
        uint256 beatAmount
    )
        internal
        returns (bool ok, Quote memory best, address tgt, bytes memory callData, uint256 val)
    {
        if (hookAddress == address(0) || V4_ROUTER == address(0)) return (false, best, address(0), "", 0);
        (uint256 hookedIn, uint256 hookedOut) = _tryQuoteV4Hooked(
            exactOut, tokenIn, tokenOut, swapAmount, hookPoolFee, hookTickSpacing, hookAddress
        );
        if (!exactOut) {
            if (hookedOut == 0 || (beatAmount != 0 && hookedOut <= beatAmount)) {
                return (false, best, address(0), "", 0);
            }
        } else {
            if (hookedIn == 0 || (beatAmount != 0 && hookedIn >= beatAmount)) {
                return (false, best, address(0), "", 0);
            }
        }
        best = Quote(AMM.UNI_V4_HOOKED, hookPoolFee / 100, hookedIn, hookedOut);
        uint256 quoted = exactOut ? hookedIn : hookedOut;
        uint256 lim = SlippageLib.limit(exactOut, quoted, slippageBps);
        tgt = V4_ROUTER;
        callData = _buildV4Call(
            exactOut,
            to,
            tokenIn,
            tokenOut,
            swapAmount,
            lim,
            deadline,
            hookPoolFee,
            hookTickSpacing,
            hookAddress
        );
        val = _requiredMsgValue(exactOut, tokenIn, swapAmount, lim);
        return (true, best, tgt, callData, val);
    }

    /// @dev Build calldata for a V4 (hookless or hooked) swap via the official V4 Router.
    function _buildV4Call(
        bool exactOut,
        address to,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 amountLimit,
        uint256 deadline,
        uint24 fee,
        int24 tickSpacing,
        address hooks
    ) internal pure returns (bytes memory) {
        // Sort tokens for the V4 pool key (currency0 < currency1)
        (address c0, address c1) = tokenIn < tokenOut ? (tokenIn, tokenOut) : (tokenOut, tokenIn);
        bool zeroForOne = tokenIn == c0;
        IV4PoolKey memory key = IV4PoolKey(c0, c1, fee, tickSpacing, hooks);
        if (!exactOut) {
            return abi.encodeWithSelector(
                IV4Router.swapExactTokensForTokens.selector,
                swapAmount,
                amountLimit,
                zeroForOne,
                key,
                "",
                to,
                deadline
            );
        }
        return abi.encodeWithSelector(
            IV4Router.swapTokensForExactTokens.selector,
            swapAmount,
            amountLimit,
            zeroForOne,
            key,
            "",
            to,
            deadline
        );
    }

    /// @dev Encode a single-hop swap for an official router. May wrap in multicall when
    ///      native unwrap / exactOut refund is required (V3 / Swapr), or for V3 deadline.
    ///      Exact-out eth-in refunds excess native to msg.sender (DEX router behavior).
    function _buildSingleHop(
        Quote memory q,
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 amountLimit,
        uint256 deadline
    ) internal view returns (address target, bytes memory data) {
        target = _targetFor(q.source);
        if (target == address(0)) revert UnsupportedAMM();

        bool ethIn = tokenIn == address(0);
        bool ethOut = tokenOut == address(0);

        if (q.source == AMM.UNI_V4 || q.source == AMM.UNI_V4_HOOKED) {
            uint24 fee = uint24(q.feeBps * 100); // bps -> v3/v4 pips
            int24 spacing = _spacingFromBps(uint16(q.feeBps));
            // feeBps for hooked is already poolFee/100 from builder; spacing passed separately
            // for hooked via dedicated path. Here UNI_V4 uses spacing-from-bps.
            data = _buildV4Call(
                exactOut,
                to,
                tokenIn,
                tokenOut,
                swapAmount,
                amountLimit,
                deadline,
                fee,
                spacing,
                address(0)
            );
            return (target, data);
        }

        address tIn = _wrapToken(q.source, tokenIn);
        address tOut = _wrapToken(q.source, tokenOut);
        address swapRecipient = ethOut ? target : to;

        if (q.source == AMM.UNI_V3) {
            uint24 fee = uint24(q.feeBps * 100); // bps -> v3 pips
            bytes memory swapCall;
            if (!exactOut) {
                swapCall = abi.encodeWithSelector(
                    IV3SwapRouter.exactInputSingle.selector,
                    IV3SwapRouter.ExactInputSingleParams({
                        tokenIn: tIn,
                        tokenOut: tOut,
                        fee: fee,
                        recipient: swapRecipient,
                        amountIn: swapAmount,
                        amountOutMinimum: amountLimit,
                        sqrtPriceLimitX96: 0
                    })
                );
            } else {
                swapCall = abi.encodeWithSelector(
                    IV3SwapRouter.exactOutputSingle.selector,
                    IV3SwapRouter.ExactOutputSingleParams({
                        tokenIn: tIn,
                        tokenOut: tOut,
                        fee: fee,
                        recipient: swapRecipient,
                        amountOut: swapAmount,
                        amountInMaximum: amountLimit,
                        sqrtPriceLimitX96: 0
                    })
                );
            }

            // SwapRouter02 deadline lives on multicall(deadline, data).
            bool needUnwrap = ethOut;
            bool needRefund = ethIn && exactOut;
            uint256 n = 1 + (needUnwrap ? 1 : 0) + (needRefund ? 1 : 0);
            bytes[] memory batch = new bytes[](n);
            uint256 k;
            batch[k++] = swapCall;
            if (needUnwrap) {
                batch[k++] = abi.encodeWithSelector(
                    IV3SwapRouter.unwrapWETH9.selector, exactOut ? swapAmount : amountLimit, to
                );
            }
            if (needRefund) {
                batch[k++] = abi.encodeWithSelector(IV3SwapRouter.refundETH.selector);
            }
            data = abi.encodeWithSelector(IV3SwapRouter.multicall.selector, deadline, batch);
            return (target, data);
        }

        if (q.source == AMM.SWAPR_V3) {
            bytes memory swapCall;
            if (!exactOut) {
                swapCall = abi.encodeWithSelector(
                    IAlgebraSwapRouter.exactInputSingle.selector,
                    IAlgebraSwapRouter.ExactInputSingleParams({
                        tokenIn: tIn,
                        tokenOut: tOut,
                        recipient: swapRecipient,
                        deadline: deadline,
                        amountIn: swapAmount,
                        amountOutMinimum: amountLimit,
                        limitSqrtPrice: 0
                    })
                );
            } else {
                swapCall = abi.encodeWithSelector(
                    IAlgebraSwapRouter.exactOutputSingle.selector,
                    IAlgebraSwapRouter.ExactOutputSingleParams({
                        tokenIn: tIn,
                        tokenOut: tOut,
                        fee: 0, // unused by Algebra; kept for ABI compatibility
                        recipient: swapRecipient,
                        deadline: deadline,
                        amountOut: swapAmount,
                        amountInMaximum: amountLimit,
                        limitSqrtPrice: 0
                    })
                );
            }

            bool needUnwrap = ethOut;
            bool needRefund = ethIn && exactOut;
            if (!needUnwrap && !needRefund) {
                return (target, swapCall);
            }

            uint256 n = 1 + (needUnwrap ? 1 : 0) + (needRefund ? 1 : 0);
            bytes[] memory batch = new bytes[](n);
            uint256 k;
            batch[k++] = swapCall;
            if (needUnwrap) {
                batch[k++] = abi.encodeWithSelector(
                    IAlgebraSwapRouter.unwrapWNativeToken.selector,
                    exactOut ? swapAmount : amountLimit,
                    to
                );
            }
            if (needRefund) {
                batch[k++] = abi.encodeWithSelector(IAlgebraSwapRouter.refundNativeToken.selector);
            }
            data = abi.encodeWithSelector(IAlgebraSwapRouter.multicall.selector, batch);
            return (target, data);
        }

        revert UnsupportedAMM();
    }

    /// @inheritdoc ILensQuoter
    function buildBestSwapViaETH(
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 slippageBps,
        uint256 deadline,
        uint24 hookPoolFee,
        int24 hookTickSpacing,
        address hookAddress
    )
        public
        override
        returns (
            Quote memory a,
            Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        )
    {
        return buildBestSwapViaToken(
            to,
            exactOut,
            tokenIn,
            tokenOut,
            swapAmount,
            slippageBps,
            deadline,
            hookPoolFee,
            hookTickSpacing,
            hookAddress,
            WNATIVE
        );
    }

    /// @inheritdoc ILensQuoter
    function buildBestSwapViaToken(
        address to,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount,
        uint256 slippageBps,
        uint256 deadline,
        uint24 hookPoolFee,
        int24 hookTickSpacing,
        address hookAddress,
        address mid
    )
        public
        override
        returns (
            Quote memory a,
            Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        )
    {
        unchecked {
            require(swapAmount != 0, ZeroAmount());
            if (mid == address(0)) mid = WNATIVE;

            // --- single hop ---
            // WNATIVE mid: native/WNATIVE on either side (DEX routers wrap/unwrap).
            // Other mid: only when one side is already the intermediate.
            bool useSingleHop = mid == WNATIVE
                ? (
                    tokenIn == address(0) || tokenOut == address(0) || tokenIn == WNATIVE
                        || tokenOut == WNATIVE
                )
                : (tokenIn == mid || tokenOut == mid);

            if (useSingleHop) {
                (bool ok, Quote memory best, address tgt, bytes memory callData,, uint256 val) =
                    _bestSingleHop(
                        to, exactOut, tokenIn, tokenOut, swapAmount, slippageBps, deadline
                    );

                // Prefer a V4 hooked pool when it beats the hookless single-hop.
                {
                    uint256 beatAmount = ok ? (exactOut ? best.amountIn : best.amountOut) : 0;
                    (bool hookedOk, Quote memory hookedBest, address hookedTgt, bytes memory hookedData, uint256 hookedVal)
                    = _tryBuildHooked(
                        to,
                        exactOut,
                        tokenIn,
                        tokenOut,
                        swapAmount,
                        slippageBps,
                        deadline,
                        hookPoolFee,
                        hookTickSpacing,
                        hookAddress,
                        beatAmount
                    );
                    if (hookedOk) {
                        ok = true;
                        best = hookedBest;
                        tgt = hookedTgt;
                        callData = hookedData;
                        val = hookedVal;
                    }
                }

                if (!ok) revert NoRoute();

                a = best;
                b = Quote(AMM.UNI_V3, 0, 0, 0);
                target = tgt;
                data = callData;
                msgValue = val;
                return (a, b, target, data, msgValue);
            }

            // --- two-hop on the same venue (path encoding) ---
            // Slippage applies once to the final amount (like a multi-hop exactInput path).
            // exactIn quotes hop2 with hop1's full mid out; exactOut quotes hop1 for the
            // mid amount hop2 needs (no inter-hop pad).
            // A direct hooked pool can still win over the two-hop.
            bool twoOk;
            Quote memory hopA;
            Quote memory hopB;
            {
                (hopA, hopB) = _quoteTwoHopSameVenue(exactOut, tokenIn, mid, tokenOut, swapAmount);
                if (!(hopA.amountIn == 0 && hopA.amountOut == 0) && hopA.source == hopB.source) {
                    if (!exactOut) {
                        twoOk = hopB.amountOut != 0;
                    } else {
                        twoOk = hopB.amountIn != 0 && hopA.amountIn != 0;
                    }
                }
            }

            {
                uint256 beatAmount = twoOk ? (exactOut ? hopA.amountIn : hopB.amountOut) : 0;
                (bool hookedOk, Quote memory hookedBest, address hookedTgt, bytes memory hookedData, uint256 hookedVal)
                = _tryBuildHooked(
                    to,
                    exactOut,
                    tokenIn,
                    tokenOut,
                    swapAmount,
                    slippageBps,
                    deadline,
                    hookPoolFee,
                    hookTickSpacing,
                    hookAddress,
                    beatAmount
                );
                if (hookedOk) {
                    a = hookedBest;
                    b = Quote(AMM.UNI_V3, 0, 0, 0);
                    target = hookedTgt;
                    data = hookedData;
                    msgValue = hookedVal;
                    return (a, b, target, data, msgValue);
                }
            }

            if (!twoOk) revert NoRoute();
            a = hopA;
            b = hopB;

            uint256 amountLimit;
            if (!exactOut) {
                amountLimit = SlippageLib.limit(false, b.amountOut, slippageBps);
            } else {
                amountLimit = SlippageLib.limit(true, a.amountIn, slippageBps);
            }

            (target, data) = _buildTwoHopPath(
                a,
                b,
                to,
                exactOut,
                tokenIn,
                mid,
                tokenOut,
                swapAmount,
                amountLimit,
                deadline
            );
            msgValue = _requiredMsgValue(exactOut, tokenIn, swapAmount, amountLimit);
        }
    }

    /// @dev Quote both legs on the same venue. Prefer V3/Swapr (path-encodable);
    ///      V4 two-hop is not supported via the simple V4 Router API.
    function _quoteTwoHopSameVenue(
        bool exactOut,
        address tokenIn,
        address mid,
        address tokenOut,
        uint256 swapAmount
    ) internal returns (Quote memory a, Quote memory b) {
        // Prefer Swapr when available (Gnosis).
        if (SWAPR_QUOTER != address(0)) {
            if (!exactOut) {
                a = _quoteOnSource(AMM.SWAPR_V3, false, tokenIn, mid, swapAmount);
                if (a.amountOut != 0) {
                    b = _quoteOnSource(AMM.SWAPR_V3, false, mid, tokenOut, a.amountOut);
                    if (b.amountOut != 0) return (a, b);
                }
            } else {
                b = _quoteOnSource(AMM.SWAPR_V3, true, mid, tokenOut, swapAmount);
                if (b.amountIn != 0) {
                    a = _quoteOnSource(AMM.SWAPR_V3, true, tokenIn, mid, b.amountIn);
                    if (a.amountIn != 0) return (a, b);
                }
            }
        }

        // Uni V3 path encoding.
        if (V3_QUOTER != address(0)) {
            if (!exactOut) {
                a = _quoteOnSource(AMM.UNI_V3, false, tokenIn, mid, swapAmount);
                if (a.amountOut != 0) {
                    b = _quoteOnSource(AMM.UNI_V3, false, mid, tokenOut, a.amountOut);
                    if (b.amountOut != 0) return (a, b);
                }
            } else {
                b = _quoteOnSource(AMM.UNI_V3, true, mid, tokenOut, swapAmount);
                if (b.amountIn != 0) {
                    a = _quoteOnSource(AMM.UNI_V3, true, tokenIn, mid, b.amountIn);
                    if (a.amountIn != 0) return (a, b);
                }
            }
        }
    }

    function _quoteOnSource(
        AMM source,
        bool exactOut,
        address tokenIn,
        address tokenOut,
        uint256 swapAmount
    ) internal returns (Quote memory q) {
        if (source == AMM.SWAPR_V3) {
            (uint256 aIn, uint256 aOut, uint256 feeBps) =
                quoteSwapr(exactOut, tokenIn, tokenOut, swapAmount);
            return Quote(AMM.SWAPR_V3, feeBps, aIn, aOut);
        }
        if (source == AMM.UNI_V3) {
            uint24[4] memory fees = [uint24(100), uint24(500), uint24(3000), uint24(10000)];
            Quote[] memory qs = new Quote[](4);
            for (uint256 i; i != 4; ++i) {
                (uint256 aIn, uint256 aOut) =
                    quoteV3(exactOut, tokenIn, tokenOut, fees[i], swapAmount);
                qs[i] = Quote(AMM.UNI_V3, fees[i] / 100, aIn, aOut);
            }
            return _pickBest(exactOut, qs);
        }
        if (source == AMM.UNI_V4) {
            uint24[4] memory v4Fees = [uint24(100), uint24(500), uint24(3000), uint24(10000)];
            int24[4] memory v4Spaces = [int24(1), int24(10), int24(60), int24(200)];
            Quote[] memory qs = new Quote[](4);
            for (uint256 i; i != 4; ++i) {
                (uint256 aIn, uint256 aOut) = quoteV4(
                    exactOut, tokenIn, tokenOut, v4Fees[i], v4Spaces[i], address(0), swapAmount
                );
                qs[i] = Quote(AMM.UNI_V4, uint16(v4Fees[i] / 100), aIn, aOut);
            }
            return _pickBest(exactOut, qs);
        }
        revert UnsupportedAMM();
    }

    function _buildTwoHopPath(
        Quote memory a,
        Quote memory b,
        address to,
        bool exactOut,
        address tokenIn,
        address mid,
        address tokenOut,
        uint256 swapAmount,
        uint256 amountLimit,
        uint256 deadline
    ) internal view returns (address target, bytes memory data) {
        target = _targetFor(a.source);
        if (target == address(0)) revert UnsupportedAMM();

        // V4 multi-hop via simple router methods is not supported — same-venue V4
        // two-hop would need Universal Router / custom path encoding.
        if (a.source == AMM.UNI_V4 || a.source == AMM.UNI_V4_HOOKED) revert NoRoute();

        bool ethIn = tokenIn == address(0);
        bool ethOut = tokenOut == address(0);
        address tIn = ethIn ? WNATIVE : tokenIn;
        address tMid = mid == address(0) ? WNATIVE : mid;
        address tOut = ethOut ? WNATIVE : tokenOut;
        address swapRecipient = ethOut ? target : to;

        if (a.source == AMM.SWAPR_V3) {
            bytes memory path = exactOut
                ? abi.encodePacked(tOut, tMid, tIn)
                : abi.encodePacked(tIn, tMid, tOut);

            bytes memory swapCall;
            if (!exactOut) {
                swapCall = abi.encodeWithSelector(
                    IAlgebraSwapRouter.exactInput.selector,
                    IAlgebraSwapRouter.ExactInputParams({
                        path: path,
                        recipient: swapRecipient,
                        deadline: deadline,
                        amountIn: swapAmount,
                        amountOutMinimum: amountLimit
                    })
                );
            } else {
                swapCall = abi.encodeWithSelector(
                    IAlgebraSwapRouter.exactOutput.selector,
                    IAlgebraSwapRouter.ExactOutputParams({
                        path: path,
                        recipient: swapRecipient,
                        deadline: deadline,
                        amountOut: swapAmount,
                        amountInMaximum: amountLimit
                    })
                );
            }

            bool needUnwrap = ethOut;
            bool needRefund = ethIn && exactOut;
            if (!needUnwrap && !needRefund) {
                return (target, swapCall);
            }

            uint256 n = 1 + (needUnwrap ? 1 : 0) + (needRefund ? 1 : 0);
            bytes[] memory batch = new bytes[](n);
            uint256 k;
            batch[k++] = swapCall;
            if (needUnwrap) {
                batch[k++] = abi.encodeWithSelector(
                    IAlgebraSwapRouter.unwrapWNativeToken.selector,
                    exactOut ? swapAmount : amountLimit,
                    to
                );
            }
            if (needRefund) {
                batch[k++] = abi.encodeWithSelector(IAlgebraSwapRouter.refundNativeToken.selector);
            }
            data = abi.encodeWithSelector(IAlgebraSwapRouter.multicall.selector, batch);
            return (target, data);
        }

        if (a.source == AMM.UNI_V3) {
            uint24 feeA = uint24(a.feeBps * 100); // bps -> v3 pips
            uint24 feeB = uint24(b.feeBps * 100);
            bytes memory path = exactOut
                ? abi.encodePacked(tOut, feeB, tMid, feeA, tIn)
                : abi.encodePacked(tIn, feeA, tMid, feeB, tOut);

            bytes memory swapCall;
            if (!exactOut) {
                swapCall = abi.encodeWithSelector(
                    IV3SwapRouter.exactInput.selector,
                    IV3SwapRouter.ExactInputParams({
                        path: path,
                        recipient: swapRecipient,
                        amountIn: swapAmount,
                        amountOutMinimum: amountLimit
                    })
                );
            } else {
                swapCall = abi.encodeWithSelector(
                    IV3SwapRouter.exactOutput.selector,
                    IV3SwapRouter.ExactOutputParams({
                        path: path,
                        recipient: swapRecipient,
                        amountOut: swapAmount,
                        amountInMaximum: amountLimit
                    })
                );
            }

            bool needUnwrap = ethOut;
            bool needRefund = ethIn && exactOut;
            uint256 n = 1 + (needUnwrap ? 1 : 0) + (needRefund ? 1 : 0);
            bytes[] memory batch = new bytes[](n);
            uint256 k;
            batch[k++] = swapCall;
            if (needUnwrap) {
                batch[k++] = abi.encodeWithSelector(
                    IV3SwapRouter.unwrapWETH9.selector, exactOut ? swapAmount : amountLimit, to
                );
            }
            if (needRefund) {
                batch[k++] = abi.encodeWithSelector(IV3SwapRouter.refundETH.selector);
            }
            data = abi.encodeWithSelector(IV3SwapRouter.multicall.selector, deadline, batch);
            return (target, data);
        }

        revert UnsupportedAMM();
    }

    function limit(bool exactOut, uint256 quoted, uint256 bps)
        public
        pure
        override
        returns (uint256)
    {
        return SlippageLib.limit(exactOut, quoted, bps);
    }
}

// ══════════════════════════════════════════════════════════════════════════════
// General helpers
// ══════════════════════════════════════════════════════════════════════════════

uint160 constant MIN_SQRT_RATIO_PLUS_ONE = 4295128740;
uint160 constant MAX_SQRT_RATIO_MINUS_ONE = 1461446703485210103287273052203988822378723970341;

function _sortTokens(address tokenA, address tokenB)
    pure
    returns (address token0, address token1, bool zeroForOne)
{
    (token0, token1) = (zeroForOne = tokenA < tokenB) ? (tokenA, tokenB) : (tokenB, tokenA);
}

library SlippageLib {
    uint256 constant BPS = 10_000;

    function limit(bool exactOut, uint256 quoted, uint256 bps) internal pure returns (uint256) {
        unchecked {
            if (exactOut) {
                // maxIn = ceil(quotedIn * (1 + bps/BPS))
                return (quoted * (BPS + bps) + BPS - 1) / BPS;
            } else {
                // minOut = floor(quotedOut * (1 - bps/BPS))
                return (quoted * (BPS - bps)) / BPS;
            }
        }
    }
}

// ══════════════════════════════════════════════════════════════════════════════
// Uniswap V3
// ══════════════════════════════════════════════════════════════════════════════

interface IUniswapV3Factory {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
}

/// @title QuoterV2 Interface
/// @notice Supports quoting the calculated amounts from exact input or exact output swaps.
/// @dev These functions are not marked view because they rely on calling non-view functions and
/// reverting to compute the result. They are also not gas efficient and should not be called on-chain.
interface IQuoter {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    /// @notice Returns the amount out received for a given exact input but for a single pool
    function quoteExactInputSingle(QuoteExactInputSingleParams memory params)
        external
        returns (
            uint256 amountOut,
            uint160 sqrtPriceX96After,
            uint32 initializedTicksCrossed,
            uint256 gasEstimate
        );

    struct QuoteExactOutputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amount;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    /// @notice Returns the amount in required to receive the given exact output for a single pool
    function quoteExactOutputSingle(QuoteExactOutputSingleParams memory params)
        external
        returns (
            uint256 amountIn,
            uint160 sqrtPriceX96After,
            uint32 initializedTicksCrossed,
            uint256 gasEstimate
        );
}

interface IV3SwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    struct ExactOutputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
        uint160 sqrtPriceLimitX96;
    }

    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    struct ExactOutputParams {
        bytes path;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
    }

    function exactInputSingle(ExactInputSingleParams calldata params)
        external
        payable
        returns (uint256 amountOut);

    function exactOutputSingle(ExactOutputSingleParams calldata params)
        external
        payable
        returns (uint256 amountIn);

    function exactInput(ExactInputParams calldata params)
        external
        payable
        returns (uint256 amountOut);

    function exactOutput(ExactOutputParams calldata params)
        external
        payable
        returns (uint256 amountIn);

    function multicall(uint256 deadline, bytes[] calldata data)
        external
        payable
        returns (bytes[] memory);

    function unwrapWETH9(uint256 amountMinimum, address recipient) external payable;

    function refundETH() external payable;
}

// ══════════════════════════════════════════════════════════════════════════════
// Uniswap V4
// ══════════════════════════════════════════════════════════════════════════════

/// @dev Subset of Uniswap V4 periphery Quoter (unlock-based simulation).
interface IV4Quoter {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct QuoteExactSingleParams {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 exactAmount;
        bytes hookData;
    }

    function quoteExactInputSingle(QuoteExactSingleParams memory params)
        external
        returns (uint256 amountOut, uint256 gasEstimate);

    function quoteExactOutputSingle(QuoteExactSingleParams memory params)
        external
        returns (uint256 amountIn, uint256 gasEstimate);
}

/// @dev Pool key + V4 Router surface used when encoding swaps (hookless or hooked).
struct IV4PoolKey {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
}

interface IV4Router {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        bool zeroForOne,
        IV4PoolKey calldata poolKey,
        bytes calldata hookData,
        address to,
        uint256 deadline
    ) external payable returns (int256);

    function swapTokensForExactTokens(
        uint256 amountOut,
        uint256 amountInMax,
        bool zeroForOne,
        IV4PoolKey calldata poolKey,
        bytes calldata hookData,
        address to,
        uint256 deadline
    ) external payable returns (int256);
}

// ══════════════════════════════════════════════════════════════════════════════
// Swapr V3 (Algebra)
// ══════════════════════════════════════════════════════════════════════════════

bytes32 constant SWAPR_POOL_INIT_CODE_HASH =
    0xbce37a54eab2fcd71913a0d40723e04238970e7fc1159bfd58ad5b79531697e7;

interface ISwaprQuoter {
    function quoteExactInputSingle(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint160 sqrtPriceLimitX96
    ) external returns (uint256 amountOut);

    function quoteExactOutputSingle(
        address tokenIn,
        address tokenOut,
        uint256 amountOut,
        uint160 sqrtPriceLimitX96
    ) external returns (uint256 amountIn);
}

interface IAlgebraSwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 limitSqrtPrice;
    }

    /// @dev Unlike `ExactInputSingleParams`, this one keeps the `uint24 fee` slot inherited
    /// from the Uniswap V3 fork. Algebra ignores the value, but it is part of the deployed
    /// router's ABI: dropping it changes the selector from 0xdb3e2198 to 0x61d4d5b3, which
    /// the router does not implement, and the call reverts with no data.
    struct ExactOutputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountOut;
        uint256 amountInMaximum;
        uint160 limitSqrtPrice;
    }

    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    struct ExactOutputParams {
        bytes path;
        address recipient;
        uint256 deadline;
        uint256 amountOut;
        uint256 amountInMaximum;
    }

    function exactInputSingle(ExactInputSingleParams calldata params)
        external
        payable
        returns (uint256 amountOut);

    function exactOutputSingle(ExactOutputSingleParams calldata params)
        external
        payable
        returns (uint256 amountIn);

    function exactInput(ExactInputParams calldata params)
        external
        payable
        returns (uint256 amountOut);

    function exactOutput(ExactOutputParams calldata params)
        external
        payable
        returns (uint256 amountIn);

    function multicall(bytes[] calldata data) external payable returns (bytes[] memory results);

    function unwrapWNativeToken(uint256 amountMinimum, address recipient) external payable;

    function refundNativeToken() external payable;
}

interface IAlgebraPoolState {
    function globalState()
        external
        view
        returns (
            uint160 price,
            int24 tick,
            uint16 fee,
            uint16 timepointIndex,
            uint8 communityFeeToken0,
            uint8 communityFeeToken1,
            bool unlocked
        );
}
