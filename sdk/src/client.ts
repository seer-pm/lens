// Lens SDK — client

import { encodeFunctionData, parseAbi, isAddressEqual, zeroAddress } from "viem";
import type { PublicClient, Address, Abi } from "viem";
import {
  CHAINS, GNOSIS_sDAI,
  GNOSIS_SDAI_SWAP_ROUTER, SDAI_SWAP_ROUTER_ABI,
  AMM, LENS_QUOTER_ABI,
  AMM_NAMES,
  defaultDeadline,
  type ChainId,
  type QuoteParams,
  type QuoteResult,
} from "./index.js";
import { assertSwapExecutable } from "./gasGuard.js";
import { InsufficientLiquidityError } from "./errors.js";

// viem's parseAbi (abitype) doesn't support inline `tuple(...)` syntax,
// so rewrite the shared quoter ABI strings to use a named struct.
const QUOTE_TUPLE = "tuple(uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut)";
const QUOTE_STRUCT = "struct Quote { uint8 source; uint256 feeBps; uint256 amountIn; uint256 amountOut; }";

/** Rewrites inline `tuple(...)` quoter ABI lines to a named `Quote` struct for `parseAbi`. */
const toQuoterAbi = (lines: readonly string[]): Abi =>
  parseAbi([QUOTE_STRUCT, ...lines.map((l) => l.split(QUOTE_TUPLE).join("Quote"))]);

const quoterAbi = toQuoterAbi(LENS_QUOTER_ABI);
const sDaiSwapRouterAbi = parseAbi(SDAI_SWAP_ROUTER_ABI);
const sDaiVaultAbi = parseAbi([
  "function previewDeposit(uint256 assets) view returns (uint256)",
  "function previewMint(uint256 shares) view returns (uint256)",
  "function previewRedeem(uint256 shares) view returns (uint256)",
  "function previewWithdraw(uint256 assets) view returns (uint256)",
]);

export {
  ETH, GNOSIS_sDAI, AMM, AMM_NAMES,
  CHAINS, GNOSIS_SDAI_SWAP_ROUTER, SDAI_SWAP_ROUTER_ABI,
  LENS_QUOTER_ABI, defaultDeadline,
  InsufficientLiquidityError,
  SwapRevertsError,
} from "./index.js";
export type { QuoteResult, BaseQuoteParams, QuoteParams, ChainId } from "./index.js";
export { assertSwapExecutable } from "./gasGuard.js";

const DEFAULT_SLIPPAGE = 50; // 0.5%

/** Sender for simulating quotes that have no recipient; the gas guard funds it by override. */
const PREVIEW_SENDER = "0x0000000000000000000000000000000000001111" as const;

type QuoteStruct = { source: number; feeBps: bigint; amountIn: bigint; amountOut: bigint };
type BestSwapResult = readonly [
  QuoteStruct,
  QuoteStruct,
  Address,
  `0x${string}`,
  bigint,
];
type BuildBestSwapResult = readonly [QuoteStruct, Address, `0x${string}`, bigint, bigint];

/** Resolves a human-readable AMM name from an on-chain `source` id. */
function ammName(source: number): string {
  return (AMM_NAMES as Record<number, string>)[source] || `AMM #${source}`;
}

/**
 * Maps a `buildBestSwapViaETH` / `buildBestSwapViaToken` return value to `QuoteResult`.
 * Hop B is zeroed for single-hop; `b.amountOut > 0` means a real two-hop
 * route, so final `amountOut` comes from hop B.
 */
function mapViaResult(value: BestSwapResult): QuoteResult {
  const [a, b, target, data, msgValue] = value;
  const isTwoHop = b.amountOut > 0n;
  return {
    amountIn: a.amountIn,
    amountOut: isTwoHop ? b.amountOut : a.amountOut,
    target: target as string,
    data: data as string,
    msgValue: msgValue ?? 0n,
    isTwoHop,
    sourceA: ammName(a.source),
    sourceB: isTwoHop ? ammName(b.source) : null,
  };
}

/**
 * True when either endpoint is native (`address(0)`) or the chain's wrapped native.
 * On non-Gnosis those pairs use ViaETH; on Gnosis they use ViaToken(sDAI).
 * Pure ERC20↔ERC20 uses `buildBestSwap`.
 */
function involvesNativeOrWnative(
  tokenIn: string,
  tokenOut: string,
  wnative: Address,
): boolean {
  return (
    isAddressEqual(tokenIn as Address, zeroAddress)
    || isAddressEqual(tokenOut as Address, zeroAddress)
    || isAddressEqual(tokenIn as Address, wnative)
    || isAddressEqual(tokenOut as Address, wnative)
  );
}

/** Mirrors `SlippageLib.limit` in LensQuoter: ceil max-in for exactOut, floor min-out for exactIn. */
function slippageLimit(exactOut: boolean, quoted: bigint, bps: number): bigint {
  const b = BigInt(bps);
  return exactOut ? (quoted * (10_000n + b) + 9_999n) / 10_000n : (quoted * (10_000n - b)) / 10_000n;
}

/**
 * Lens SDK client: quotes best routes via the unified on-chain LensQuoter
 * and builds ready-to-send txs for official DEX routers.
 */
export class Lens {
  private client: PublicClient;
  private chainId: ChainId;
  private lensQuoter: Address;
  private wnative: Address;
  private quoterAbi: Abi;
  private sDaiSwapRouter: Address;

  /**
   * @param client - viem public client for the target chain
   * @param chainId - chain id (`1` | `10` | `100` | `8453`)
   * @param lensQuoter - optional LensQuoter address; defaults to `CHAINS[chainId].lensQuoter`
   * @param sDaiSwapRouter - optional Gnosis SDaiSwapRouter; defaults to `GNOSIS_SDAI_SWAP_ROUTER`
   */
  constructor(
    client: PublicClient,
    chainId: ChainId,
    lensQuoter?: Address,
    sDaiSwapRouter?: Address,
  ) {
    this.client = client;
    this.chainId = chainId;
    const chain = CHAINS[chainId];
    this.lensQuoter = lensQuoter ?? (chain.lensQuoter as Address);
    this.wnative = chain.wnative as Address;
    this.quoterAbi = quoterAbi;
    this.sDaiSwapRouter = sDaiSwapRouter ?? GNOSIS_SDAI_SWAP_ROUTER;
  }

  private isNativeOrWnative(token: string): boolean {
    return isAddressEqual(token as Address, zeroAddress) || isAddressEqual(token as Address, this.wnative);
  }

  /** sDAI vault preview (`previewDeposit` etc.); vault rates are exact, not pool quotes. */
  private async previewVault(
    functionName: "previewDeposit" | "previewMint" | "previewRedeem" | "previewWithdraw",
    amount: bigint,
  ): Promise<bigint> {
    return this.client.readContract({
      address: GNOSIS_sDAI,
      abi: sDaiVaultAbi,
      functionName,
      args: [amount],
    }) as Promise<bigint>;
  }

  /** Single-hop Swapr quote; the SDaiSwapRouter only swaps on Swapr. */
  private async quoteSwapr(
    exactOut: boolean,
    tokenIn: string,
    tokenOut: string,
    amount: bigint,
  ): Promise<QuoteStruct> {
    const [best] = await this.client.readContract({
      address: this.lensQuoter,
      abi: this.quoterAbi,
      functionName: "buildBestSwap",
      args: [
        this.lensQuoter, exactOut,
        tokenIn as Address, tokenOut as Address,
        amount, 0n, defaultDeadline(),
        0, 0, zeroAddress,
      ],
    }) as BuildBestSwapResult;
    if (best.source !== AMM.SWAPR_V3) throw new Error("No Swapr route for sDAI leg");
    return best;
  }

  /**
   * Gnosis xDAI/WXDAI ↔ ERC20 through the sDAI vault and the SDaiSwapRouter. The vault converts
   * at its share price, so the only priced leg is sDAI ↔ ERC20 on Swapr, and `slippageBps`
   * applies once to the final min-out / max-in.
   */
  private async viaSavingsVault(params: {
    recipient: string;
    exactOut: boolean;
    tokenIn: string;
    tokenOut: string;
    amount: bigint;
    slippageBps: number;
    deadline: bigint;
  }): Promise<{ result: QuoteResult; pullAmount: bigint }> {
    const { recipient, exactOut, tokenIn, tokenOut, amount, slippageBps, deadline } = params;
    const buy = this.isNativeOrWnative(tokenIn);
    const collateral = (buy ? tokenIn : tokenOut) as Address;
    const token = (buy ? tokenOut : tokenIn) as Address;
    const sendsNative = buy && isAddressEqual(collateral, zeroAddress);

    let amountIn: bigint;
    let amountOut: bigint;
    let data: `0x${string}`;
    let msgValue = 0n;
    // What the router pulls up front: the slippage-padded max on exact-out.
    let pullAmount: bigint;

    if (buy && !exactOut) {
      const shares = await this.previewVault("previewDeposit", amount);
      amountIn = amount;
      amountOut = (await this.quoteSwapr(false, GNOSIS_sDAI, token, shares)).amountOut;
      data = encodeFunctionData({
        abi: sDaiSwapRouterAbi,
        functionName: "buyExactIn",
        args: [collateral, amountIn, token, slippageLimit(false, amountOut, slippageBps), recipient as Address, deadline],
      });
      pullAmount = amountIn;
      if (sendsNative) msgValue = amountIn;
    } else if (buy) {
      const shares = (await this.quoteSwapr(true, GNOSIS_sDAI, token, amount)).amountIn;
      amountIn = await this.previewVault("previewMint", shares);
      amountOut = amount;
      const amountInMax = slippageLimit(true, amountIn, slippageBps);
      data = encodeFunctionData({
        abi: sDaiSwapRouterAbi,
        functionName: "buyExactOut",
        args: [collateral, amountInMax, token, amountOut, recipient as Address, deadline],
      });
      pullAmount = amountInMax;
      if (sendsNative) msgValue = amountInMax;
    } else if (!exactOut) {
      const shares = (await this.quoteSwapr(false, token, GNOSIS_sDAI, amount)).amountOut;
      amountIn = amount;
      amountOut = await this.previewVault("previewRedeem", shares);
      data = encodeFunctionData({
        abi: sDaiSwapRouterAbi,
        functionName: "sellExactIn",
        args: [token, amountIn, collateral, slippageLimit(false, amountOut, slippageBps), recipient as Address, deadline],
      });
      pullAmount = amountIn;
    } else {
      const shares = await this.previewVault("previewWithdraw", amount);
      amountIn = (await this.quoteSwapr(true, token, GNOSIS_sDAI, shares)).amountIn;
      amountOut = amount;
      pullAmount = slippageLimit(true, amountIn, slippageBps);
      data = encodeFunctionData({
        abi: sDaiSwapRouterAbi,
        functionName: "sellExactOut",
        args: [token, pullAmount, collateral, amountOut, recipient as Address, deadline],
      });
    }

    const swapr = AMM_NAMES[AMM.SWAPR_V3];
    const result: QuoteResult = {
      amountIn,
      amountOut,
      target: this.sDaiSwapRouter,
      data,
      msgValue,
      isTwoHop: true,
      sourceA: buy ? "sDAI vault" : swapr,
      sourceB: buy ? swapr : "sDAI vault",
    };
    return { result, pullAmount };
  }

  /**
   * Builds calldata for a two-hop (or one-hop if mid is unused) route via a
   * mid token — used when the caller sets `intermediate`, or as the default
   * Gnosis path for native/WXDAI↔ERC20 (`mid = GNOSIS_sDAI`).
   */
  private async viaToken(
    params: {
      recipient: string;
      exactOut: boolean;
      tokenIn: string;
      tokenOut: string;
      amount: bigint;
      slippageBps: number;
      deadline: bigint;
      hookPoolFee: number;
      hookTickSpacing: number;
      hookAddress: string;
      mid: string;
    },
  ): Promise<BestSwapResult> {
    return this.client.readContract({
      address: this.lensQuoter,
      abi: this.quoterAbi,
      functionName: "buildBestSwapViaToken",
      args: [
        params.recipient as Address,
        params.exactOut,
        params.tokenIn as Address,
        params.tokenOut as Address,
        params.amount,
        BigInt(params.slippageBps),
        params.deadline,
        params.hookPoolFee,
        params.hookTickSpacing,
        params.hookAddress as Address,
        params.mid as Address,
      ],
    }) as Promise<BestSwapResult>;
  }

  /**
   * Finds a swap route via LensQuoter and returns amounts plus ready-to-send
   * calldata for an official DEX router.
   *
   * Route selection by request shape:
   * - `intermediate` set → `buildBestSwapViaToken(mid)` only
   * - native / WNATIVE ↔ ERC20 → on Gnosis, `ViaToken(sDAI)` directly;
   *   elsewhere `buildBestSwapViaETH`
   * - ERC20 ↔ ERC20 → `buildBestSwap` only (optional V4 hooked candidate)
   *
   * After building calldata, simulates the swap with a gas cap of 90% of
   * `block.gasLimit`. Thin pools that quote but cannot fit in a block throw
   * {@link InsufficientLiquidityError}.
   */
  async quote(params: QuoteParams): Promise<QuoteResult> {
    const {
      tokenIn, tokenOut, amount, recipient,
      slippageBps = DEFAULT_SLIPPAGE, deadline = defaultDeadline(),
      exactOut = false,
      hookPoolFee = 0, hookTickSpacing = 0, hookAddress = zeroAddress,
      intermediate,
    } = params;

    const routeArgs = {
      recipient, exactOut, tokenIn, tokenOut, amount,
      slippageBps, deadline, hookPoolFee, hookTickSpacing, hookAddress,
    };

    let result: QuoteResult;
    // Token amount the gas guard funds the simulated sender with.
    let simulatedAmountIn: bigint | undefined;

    // Caller forced a mid token: skip native/ERC20 cascade.
    if (intermediate) {
      result = mapViaResult(await this.viaToken({ ...routeArgs, mid: intermediate }));
    } else {
      const useViaEth = involvesNativeOrWnative(tokenIn, tokenOut, this.wnative);

      if (useViaEth) {
        // Gnosis (Seer): outcomes trade vs sDAI — skip ViaETH entirely. Convert xDAI/WXDAI
        // through the sDAI vault when the SDaiSwapRouter is deployed; the Swapr WXDAI/sDAI
        // pool is too thin to route through.
        const otherSide = this.isNativeOrWnative(tokenIn) ? tokenOut : tokenIn;
        const useVault = !isAddressEqual(this.sDaiSwapRouter, zeroAddress)
          && !this.isNativeOrWnative(otherSide)
          && !isAddressEqual(otherSide as Address, GNOSIS_sDAI);
        if (this.chainId === 100 && useVault) {
          ({ result, pullAmount: simulatedAmountIn } = await this.viaSavingsVault(routeArgs));
        } else if (this.chainId === 100) {
          result = mapViaResult(await this.viaToken({ ...routeArgs, mid: GNOSIS_sDAI }));
        } else {
          // Other chains: single-hop ViaETH (router wrap/unwrap).
          const value = await this.client.readContract({
            address: this.lensQuoter,
            abi: this.quoterAbi,
            functionName: "buildBestSwapViaETH",
            args: [
              recipient as Address, exactOut,
              tokenIn as Address, tokenOut as Address,
              amount, BigInt(slippageBps), deadline,
              hookPoolFee, hookTickSpacing, hookAddress as Address,
            ],
          }) as BestSwapResult;
          result = mapViaResult(value);
        }
      } else {
        // Pure ERC20 ↔ ERC20: direct single-hop only (optional V4 hooked candidate).
        const [best, target, callData, _amountLimit, msgValue] = await this.client.readContract({
          address: this.lensQuoter,
          abi: this.quoterAbi,
          functionName: "buildBestSwap",
          args: [
            recipient as Address, exactOut,
            tokenIn as Address, tokenOut as Address,
            amount, BigInt(slippageBps), deadline,
            hookPoolFee, hookTickSpacing, hookAddress as Address,
          ],
        }) as BuildBestSwapResult;

        result = {
          amountIn: best.amountIn,
          amountOut: best.amountOut,
          target: target as string,
          data: callData as string,
          msgValue: msgValue ?? 0n,
          isTwoHop: false,
          sourceA: ammName(best.source),
          sourceB: null,
        };
      }
    }

    // A quote without an account (Seer passes recipient 0 when no wallet is connected) is a
    // preview: callers rebuild it for the real recipient before signing. Simulate it from a
    // placeholder sender, because tokens such as sDAI reject transfers from address(0). The
    // SDaiSwapRouter rejects recipient 0 whoever sends, so its previews aren't simulated.
    const isPreview = isAddressEqual(recipient as Address, zeroAddress);
    if (!(isPreview && simulatedAmountIn !== undefined)) {
      await assertSwapExecutable(this.client, {
        account: isPreview ? PREVIEW_SENDER : (recipient as Address),
        tokenIn,
        amountIn: simulatedAmountIn ?? result.amountIn,
        result,
      });
    }

    return result;
  }
}
