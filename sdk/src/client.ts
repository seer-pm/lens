// Lens SDK — client

import { parseAbi, isAddressEqual, zeroAddress } from "viem";
import type { PublicClient, Address, Abi } from "viem";
import {
  CHAINS, GNOSIS_sDAI,
  LENS_QUOTER_ABI,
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

export {
  ETH, GNOSIS_sDAI, AMM, AMM_NAMES,
  CHAINS,
  LENS_QUOTER_ABI, defaultDeadline,
  InsufficientLiquidityError,
  SwapRevertsError,
} from "./index.js";
export type { QuoteResult, BaseQuoteParams, QuoteParams, ChainId } from "./index.js";
export { assertSwapExecutable } from "./gasGuard.js";

const DEFAULT_SLIPPAGE = 50; // 0.5%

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

  /**
   * @param client - viem public client for the target chain
   * @param chainId - chain id (`1` | `10` | `100` | `8453`)
   * @param lensQuoter - optional LensQuoter address; defaults to `CHAINS[chainId].lensQuoter`
   */
  constructor(client: PublicClient, chainId: ChainId, lensQuoter?: Address) {
    this.client = client;
    this.chainId = chainId;
    const chain = CHAINS[chainId];
    this.lensQuoter = lensQuoter ?? (chain.lensQuoter as Address);
    this.wnative = chain.wnative as Address;
    this.quoterAbi = quoterAbi;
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

    // Caller forced a mid token: skip native/ERC20 cascade.
    if (intermediate) {
      result = mapViaResult(await this.viaToken({ ...routeArgs, mid: intermediate }));
    } else {
      const useViaEth = involvesNativeOrWnative(tokenIn, tokenOut, this.wnative);

      if (useViaEth) {
        // Gnosis (Seer): outcomes trade vs sDAI — skip ViaETH entirely.
        if (this.chainId === 100) {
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

    await assertSwapExecutable(this.client, {
      account: recipient as Address,
      tokenIn,
      amountIn: result.amountIn,
      result,
    });

    return result;
  }
}
