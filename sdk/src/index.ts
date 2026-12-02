// Lens SDK — Core constants, ABIs, types, token list (zero dependencies)

// ---- Chain config ----

/** Unified AMM enum (same ordinals on every chain). */
export enum AMM {
  UNI_V3 = 0,
  UNI_V4 = 1,
  UNI_V4_HOOKED = 2,
  SWAPR_V3 = 3,
}

export const AMM_NAMES: Record<AMM, string> = {
  [AMM.UNI_V3]: "Uniswap V3",
  [AMM.UNI_V4]: "Uniswap V4",
  [AMM.UNI_V4_HOOKED]: "Uniswap V4 Hooked",
  [AMM.SWAPR_V3]: "Swapr V3",
};

/** Shared LensQuoter ABI for the unified contract on all chains. */
export const LENS_QUOTER_ABI = [
  "function buildBestSwapViaETH(address to, bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount, uint256 slippageBps, uint256 deadline, uint24 hookPoolFee, int24 hookTickSpacing, address hookAddress) returns (tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) a, tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) b, address target, bytes data, uint256 msgValue)",
  "function buildBestSwapViaToken(address to, bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount, uint256 slippageBps, uint256 deadline, uint24 hookPoolFee, int24 hookTickSpacing, address hookAddress, address mid) returns (tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) a, tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) b, address target, bytes data, uint256 msgValue)",
  "function buildBestSwap(address to, bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount, uint256 slippageBps, uint256 deadline, uint24 hookPoolFee, int24 hookTickSpacing, address hookAddress) returns (tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) best, address target, bytes callData, uint256 amountLimit, uint256 msgValue)",
  "function V3_SWAP_ROUTER() view returns (address)",
  "function V4_ROUTER() view returns (address)",
  "function SWAPR_SWAP_ROUTER() view returns (address)",
  "function V4_QUOTER() view returns (address)",
  // Custom errors from ILensQuoter.sol, so viem decodes reverts by name instead of a bare selector.
  "error NoRoute()",
  "error ZeroAmount()",
  "error UnsupportedAMM()",
] as const;

/** Per-chain LensQuoter, official DEX routers, and wrapped native. */
export const CHAINS = {
  1: {
    lensQuoter: "0xaCE2C61E250c2d019b9Ed7FEf6A441022D6Ec7d2",
    v3SwapRouter: "0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45",
    v4Router: "0x00000000000044a361Ae3cAc094c9D1b14Eece97",
    swaprSwapRouter: "0x0000000000000000000000000000000000000000",
    wnative: "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2",
  },
  10: {
    lensQuoter: "0x591aF101cAf2b7351C74c25F5E64bC2E062D2843",
    v3SwapRouter: "0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45",
    v4Router: "0x00000000000044a361Ae3cAc094c9D1b14Eece97",
    swaprSwapRouter: "0x0000000000000000000000000000000000000000",
    wnative: "0x4200000000000000000000000000000000000006",
  },
  100: {
    lensQuoter: "0x82150d38288e53AfcF20a5eEee47682c5Ef796d8",
    v3SwapRouter: "0x0000000000000000000000000000000000000000",
    v4Router: "0x0000000000000000000000000000000000000000",
    swaprSwapRouter: "0xfFB643E73f280B97809A8b41f7232AB401a04ee1",
    wnative: "0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d",
  },
  8453: {
    lensQuoter: "0x591aF101cAf2b7351C74c25F5E64bC2E062D2843",
    v3SwapRouter: "0x2626664c2603336E57B271c5C0b26F421741e481",
    v4Router: "0x00000000000044a361Ae3cAc094c9D1b14Eece97",
    swaprSwapRouter: "0x0000000000000000000000000000000000000000",
    wnative: "0x4200000000000000000000000000000000000006",
  },
} as const;

export type ChainId = keyof typeof CHAINS;

export const ETH = "0x0000000000000000000000000000000000000000" as const;

/** Gnosis sDAI — default ViaToken mid for native/WXDAI↔ERC20 on Gnosis (Seer). */
export const GNOSIS_sDAI = "0xaf204776c7245bF4147c2612BF6e5972Ee483701" as const;

/**
 * Gnosis SDaiSwapRouter (`src/SDaiSwapRouter.sol`): xDAI/WXDAI ↔ sDAI through the sDAI vault,
 * sDAI ↔ outcome on Swapr, in one call. Set to zero to fall back to
 * `buildBestSwapViaToken(sDAI)` for native/WXDAI routes.
 */
export const GNOSIS_SDAI_SWAP_ROUTER = "0x6037005a4aE6781758209A5E5CfF400C92630e4C" as const;

export const SDAI_SWAP_ROUTER_ABI = [
  "function buyExactIn(address collateral, uint256 amountIn, address tokenOut, uint256 amountOutMin, address recipient, uint256 deadline) payable returns (uint256 amountOut)",
  "function buyExactOut(address collateral, uint256 amountInMax, address tokenOut, uint256 amountOut, address recipient, uint256 deadline) payable returns (uint256 amountIn)",
  "function sellExactIn(address tokenIn, uint256 amountIn, address collateral, uint256 amountOutMin, address recipient, uint256 deadline) returns (uint256 amountOut)",
  "function sellExactOut(address tokenIn, uint256 amountInMax, address collateral, uint256 amountOut, address recipient, uint256 deadline) returns (uint256 amountIn)",
] as const;

// ---- Types ----

export interface QuoteResult {
  amountIn: bigint;
  amountOut: bigint;
  /** Official DEX router to call. */
  target: string;
  /** Ready-to-send calldata for `target`. */
  data: string;
  msgValue: bigint;
  isTwoHop: boolean;
  sourceA: string;
  sourceB: string | null;
}

export interface BaseQuoteParams {
  tokenIn: string;
  tokenOut: string;
  amount: bigint;
}

export interface QuoteParams extends BaseQuoteParams {
  recipient: string;
  slippageBps?: number;
  deadline?: bigint;
  /** false = exactIn (default); true = exactOut. `amount` is amountIn or desired amountOut accordingly. */
  exactOut?: boolean;
  /** Optional V4 hooked-pool candidate (exactIn/exactOut; can beat the primary route). */
  hookPoolFee?: number;
  hookTickSpacing?: number;
  hookAddress?: string;
  /**
   * Intermediate token for two-hop routes (`buildBestSwapViaToken`).
   * When set, skips the native/ERC20 cascade. On Gnosis, native/WXDAI↔ERC20
   * already defaults to ViaToken(sDAI); use this only to force a different mid.
   */
  intermediate?: string;
}

// ---- Errors ----

export { InsufficientLiquidityError, SwapRevertsError } from "./errors.js";

// ---- Helpers ----

export function defaultDeadline(): bigint {
  return BigInt(Math.trunc(Date.now() / 1000) + 300);
}
