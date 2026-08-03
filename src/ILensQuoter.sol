// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @title ILensQuoter
/// @notice External interface for the unified LensQuoter (single bytecode, all chains).
///         Venues (Uniswap V3, Uniswap V4, Uniswap V4 hooked pools, Swapr V3/Algebra)
///         are enabled per-deployment via constructor-set immutables; a zero address
///         for a venue's dependency disables that venue everywhere in the interface.
///         Builders encode calldata for official DEX routers.
interface ILensQuoter {
    // ══════════════════════════════════════════════════════════════════════════════
    // TYPES
    // ══════════════════════════════════════════════════════════════════════════════

    enum AMM {
        UNI_V3,
        UNI_V4,
        UNI_V4_HOOKED,
        SWAPR_V3
    }

    struct Quote {
        AMM source;
        uint256 feeBps;
        uint256 amountIn;
        uint256 amountOut;
    }

    // ══════════════════════════════════════════════════════════════════════════════
    // ERRORS
    // ══════════════════════════════════════════════════════════════════════════════

    error NoRoute();
    error ZeroAmount();
    error UnsupportedAMM();

    // ══════════════════════════════════════════════════════════════════════════════
    // IMMUTABLES
    // ══════════════════════════════════════════════════════════════════════════════

    /// @notice Wrapped native token (WETH / WXDAI)
    function WNATIVE() external view returns (address);

    /// @notice Uniswap V3 factory (address(0) if unavailable on this chain)
    function V3_FACTORY() external view returns (address);

    /// @notice Uniswap V3 QuoterV2 (address(0) if unavailable on this chain)
    function V3_QUOTER() external view returns (address);

    /// @notice Uniswap V3 SwapRouter02 (address(0) if unavailable on this chain)
    function V3_SWAP_ROUTER() external view returns (address);

    /// @notice Uniswap V4 PoolManager (address(0) if unavailable on this chain)
    function V4_POOL_MANAGER() external view returns (address);

    /// @notice Uniswap V4 Quoter (address(0) if unavailable on this chain)
    function V4_QUOTER() external view returns (address);

    /// @notice Uniswap V4 Router for V4 / hooked swaps
    function V4_ROUTER() external view returns (address);

    /// @notice Swapr Algebra pool deployer (address(0) if unavailable on this chain)
    function SWAPR_POOL_DEPLOYER() external view returns (address);

    /// @notice Swapr on-chain quoter (address(0) if unavailable on this chain)
    function SWAPR_QUOTER() external view returns (address);

    /// @notice Swapr Algebra SwapRouter (address(0) if unavailable on this chain)
    function SWAPR_SWAP_ROUTER() external view returns (address);

    // ══════════════════════════════════════════════════════════════════════════════
    // QUOTING
    // ══════════════════════════════════════════════════════════════════════════════

    /// @notice Price-only: quote every enabled venue and return the best result.
    /// @dev Use for UIs, analytics, or to fetch `allQuotes` alongside a builder.
    ///      Does not build swap calldata — pair with a builder when you need an
    ///      executable swap. `quotes` is sized from enabled venues
    ///      (V3_QUOTER / V4_QUOTER / SWAPR_QUOTER != address(0)).
    /// @param exactOut Whether quoting exact output
    /// @param tokenIn Input token (address(0) for native)
    /// @param tokenOut Output token (address(0) for native)
    /// @param swapAmount Amount to quote (input for exactIn, output for exactOut)
    /// @return best Best available quote across enabled venues
    /// @return quotes All venue quotes (zero amounts mean unavailable)
    function getQuotes(bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount)
        external
        returns (Quote memory best, Quote[] memory quotes);

    // ══════════════════════════════════════════════════════════════════════════════
    // BUILDERS
    // ══════════════════════════════════════════════════════════════════════════════

    /// @notice Build a single-hop call to the official DEX router for the best direct route
    ///         (UNI_V3 / UNI_V4 / SWAPR_V3 / optional UNI_V4_HOOKED). No intermediate hop.
    /// @dev Prefer when you want one calldata blob and do not need (or cannot use)
    ///      a WNATIVE/mid bridge. Reverts `NoRoute` if no venue has liquidity.
    ///      Optional V4 hooked exactIn/exactOut candidate can beat the hookless single-hop.
    /// @param to Recipient of the swap output
    /// @param exactOut Whether this is an exact output swap
    /// @param tokenIn Input token (address(0) for native)
    /// @param tokenOut Output token (address(0) for native)
    /// @param swapAmount Amount to swap
    /// @param slippageBps Slippage tolerance in basis points
    /// @param deadline Transaction deadline encoded into calldata
    /// @param hookPoolFee V4 hooked pool fee (ignored if hookAddress is address(0))
    /// @param hookTickSpacing V4 hooked pool tick spacing
    /// @param hookAddress Hook contract to consider as a candidate (address(0) to skip)
    /// @return best Winning quote
    /// @return target Official router to call (`V3_SWAP_ROUTER` / `V4_ROUTER` / `SWAPR_SWAP_ROUTER`)
    /// @return callData Encoded call for `target`
    /// @return amountLimit Slippage-adjusted limit
    /// @return msgValue Native value required for the call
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
        external
        returns (
            Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        );

    /// @notice Build a ready-to-send official-router call via WNATIVE as the mid.
    /// @dev Default path when bridging through ETH/WETH (or chain native wrap).
    ///      Equivalent to `buildBestSwapViaToken` with `mid = WNATIVE`:
    ///      single-hop if either side is already native/WNATIVE; otherwise
    ///      `tokenIn → WNATIVE → tokenOut` on the **same** venue (cross-venue two-hop
    ///      is not supported). Supports optional V4 hooked exactIn/exactOut candidate (direct
    ///      hop, can beat single-hop or two-hop).
    ///      Exact-out eth-in refunds excess native to `msg.sender` (DEX router behavior).
    /// @param to Final recipient of tokenOut
    /// @param exactOut Whether this is an exact output swap
    /// @param tokenIn Input token (address(0) for native)
    /// @param tokenOut Output token (address(0) for native)
    /// @param swapAmount Amount to swap
    /// @param slippageBps Slippage tolerance in basis points on the **final** amount
    /// @param deadline Transaction deadline encoded into calldata
    /// @param hookPoolFee V4 hooked pool fee (ignored if hookAddress is address(0))
    /// @param hookTickSpacing V4 hooked pool tick spacing
    /// @param hookAddress Hook contract to consider as a candidate (address(0) to skip)
    /// @return a First-leg (or sole) quote
    /// @return b Second-leg quote (empty amounts for single-hop)
    /// @return target Official router to call
    /// @return data Ready-to-send calldata for `target`
    /// @return msgValue Native value required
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
        external
        returns (
            Quote memory a,
            Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        );

    /// @notice Build a ready-to-send official-router call with a configurable mid token.
    /// @dev Use when the bridge is not WNATIVE (e.g. sDAI on Gnosis), or when one
    ///      side is already `mid`. `mid == address(0)` defaults to WNATIVE (same as
    ///      ViaETH). Two-hop routes must use the **same** venue for both legs and are
    ///      encoded as a multi-hop path on that venue's router. Optional V4 hooked
    ///      exactIn/exactOut candidate competes as a direct hop against single-hop and two-hop.
    ///      Exact-out eth-in refunds excess native to `msg.sender` (DEX router behavior).
    /// @param to Final recipient of tokenOut
    /// @param exactOut Whether this is an exact output swap
    /// @param tokenIn Input token (address(0) for native)
    /// @param tokenOut Output token (address(0) for native)
    /// @param swapAmount Amount to swap
    /// @param slippageBps Slippage tolerance in basis points on the **final** amount
    /// @param deadline Transaction deadline encoded into calldata
    /// @param hookPoolFee V4 hooked pool fee (ignored if hookAddress is address(0))
    /// @param hookTickSpacing V4 hooked pool tick spacing
    /// @param hookAddress Hook contract to consider as a candidate (address(0) to skip)
    /// @param mid Intermediate ERC20 (address(0) defaults to WNATIVE)
    /// @return a First-leg (or sole) quote
    /// @return b Second-leg quote (empty amounts for single-hop)
    /// @return target Official router to call
    /// @return data Ready-to-send calldata for `target`
    /// @return msgValue Native value required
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
        external
        returns (
            Quote memory a,
            Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        );

    /// @notice Slippage helper: maxIn for exactOut, minOut for exactIn
    /// @param exactOut Whether applying exact-out slippage math
    /// @param quoted Quoted amount (input for exactOut, output for exactIn)
    /// @param bps Slippage tolerance in basis points
    /// @return Slippage-adjusted limit
    function limit(bool exactOut, uint256 quoted, uint256 bps) external pure returns (uint256);
}
