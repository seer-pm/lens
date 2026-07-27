import {
  ChainId,
  CurrencyAmount,
  Percent,
  Token,
  TokenAmount,
  TradeType,
  configureRpcProviders,
  SwaprV3Trade,
} from "@swapr/sdk";
import { parseAbi, type Address, type PublicClient } from "viem";
import { sqrtLimit } from "../helpers/tokens.js";

const SLIPPAGE = new Percent("50", "10000"); // 0.5%

/** Official Swapr Algebra Quoter on Gnosis. */
export const SWAPR_QUOTER = "0xcBaD9FDf0D2814659Eb26f600EFDeAF005Eda0F7" as Address;

const SWAPR_QUOTER_ABI = parseAbi([
  "function quoteExactInputSingle(address tokenIn, address tokenOut, uint256 amountIn, uint160 limitSqrtPrice) returns (uint256 amountOut)",
  "function quoteExactOutputSingle(address tokenIn, address tokenOut, uint256 amountOut, uint160 limitSqrtPrice) returns (uint256 amountIn)",
]);

export function configureSwaprRpc(rpcUrl: string): void {
  configureRpcProviders({ [ChainId.GNOSIS]: rpcUrl });
}

export interface SwaprQuoteParams {
  tokenIn: Address;
  tokenOut: Address;
  decimalsIn: number;
  decimalsOut: number;
  symbolIn: string;
  symbolOut: string;
  amount: bigint;
  exactOut: boolean;
}

/**
 * Official Swapr quote path matching Seer: SwaprV3Trade.getQuote(..., isSingleHop=true).
 * Call configureSwaprRpc(anvilUrl) before first quote so the Algebra quoter hits the fork.
 */
export async function quoteSwaprOfficial(
  p: SwaprQuoteParams,
): Promise<{ amountIn: bigint; amountOut: bigint }> {
  const tokenIn = new Token(ChainId.GNOSIS, p.tokenIn, p.decimalsIn, p.symbolIn);
  const tokenOut = new Token(ChainId.GNOSIS, p.tokenOut, p.decimalsOut, p.symbolOut);

  if (!p.exactOut) {
    const amountIn = new TokenAmount(tokenIn, p.amount.toString());
    const trade = await SwaprV3Trade.getQuote(
      {
        amount: amountIn,
        quoteCurrency: tokenOut,
        maximumSlippage: SLIPPAGE,
        tradeType: TradeType.EXACT_INPUT,
      },
      undefined,
      true,
    );
    if (!trade) throw new Error("SwaprV3Trade.getQuote returned null (exactIn)");
    return {
      amountIn: p.amount,
      amountOut: BigInt(trade.outputAmount.raw.toString()),
    };
  }

  const amountOut = new TokenAmount(tokenOut, p.amount.toString());
  const trade = await SwaprV3Trade.getQuote(
    {
      amount: amountOut,
      quoteCurrency: tokenIn,
      maximumSlippage: SLIPPAGE,
      tradeType: TradeType.EXACT_OUTPUT,
    },
    undefined,
    true,
  );
  if (!trade) throw new Error("SwaprV3Trade.getQuote returned null (exactOut)");
  return {
    amountIn: BigInt(trade.inputAmount.raw.toString()),
    amountOut: p.amount,
  };
}

/**
 * Direct Algebra quoter eth_call (exact wei amounts, Lens sqrtPriceLimit bounds).
 * Prefer this for multi-hop composition — SwaprV3Trade uses toSignificant() and rounds.
 */
export async function quoteSwaprQuoterExactIn(
  client: PublicClient,
  tokenIn: Address,
  tokenOut: Address,
  amountIn: bigint,
): Promise<bigint> {
  return client.readContract({
    address: SWAPR_QUOTER,
    abi: SWAPR_QUOTER_ABI,
    functionName: "quoteExactInputSingle",
    args: [tokenIn, tokenOut, amountIn, sqrtLimit(tokenIn, tokenOut)],
  });
}

export interface SwaprTwoHopParams {
  client: PublicClient;
  tokenIn: Address;
  mid: Address;
  tokenOut: Address;
  amount: bigint;
}

/**
 * Compose two single-hop quoter calls (exact-in): tokenIn→mid then mid→tokenOut.
 * Mirrors LensQuoter `_quoteTwoHopSameVenue` with the same sqrtPriceLimit as Lens.
 */
export async function quoteSwaprTwoHopExactIn(
  p: SwaprTwoHopParams,
): Promise<{ amountIn: bigint; amountMid: bigint; amountOut: bigint }> {
  const amountMid = await quoteSwaprQuoterExactIn(p.client, p.tokenIn, p.mid, p.amount);
  if (amountMid === 0n) throw new Error("Swapr two-hop hop1 returned 0");
  const amountOut = await quoteSwaprQuoterExactIn(p.client, p.mid, p.tokenOut, amountMid);
  if (amountOut === 0n) throw new Error("Swapr two-hop hop2 returned 0");
  return { amountIn: p.amount, amountMid, amountOut };
}

export { CurrencyAmount, ChainId };
