import { type Address, type PublicClient } from "viem";
import { LENS_QUOTER_ABI } from "../setup/anvil.js";

/** Matches ILensQuoter.AMM */
const AMM = {
  UNI_V3: 0,
  UNI_V4: 1,
  UNI_V4_HOOKED: 2,
  SWAPR_V3: 3,
} as const;

type QuoteTuple = {
  source: number;
  feeBps: bigint;
  amountIn: bigint;
  amountOut: bigint;
};

async function getQuotes(
  client: PublicClient,
  lensQuoter: Address,
  exactOut: boolean,
  tokenIn: Address,
  tokenOut: Address,
  swapAmount: bigint,
): Promise<{ best: QuoteTuple; quotes: readonly QuoteTuple[] }> {
  const { result } = await client.simulateContract({
    address: lensQuoter,
    abi: LENS_QUOTER_ABI,
    functionName: "getQuotes",
    args: [exactOut, tokenIn, tokenOut, swapAmount],
  });
  return { best: result[0] as QuoteTuple, quotes: result[1] as readonly QuoteTuple[] };
}

function pickVenue(
  quotes: readonly QuoteTuple[],
  source: number,
  feeBps?: number,
): { amountIn: bigint; amountOut: bigint } {
  const match = quotes.find(
    (q) =>
      Number(q.source) === source
      && (feeBps === undefined || Number(q.feeBps) === feeBps),
  );
  if (!match) return { amountIn: 0n, amountOut: 0n };
  return { amountIn: match.amountIn, amountOut: match.amountOut };
}

/** V3 fee tier (e.g. 500) → Quote.feeBps (e.g. 5). */
export async function lensQuoteV3(
  client: PublicClient,
  lensQuoter: Address,
  args: {
    exactOut: boolean;
    tokenIn: Address;
    tokenOut: Address;
    fee: number;
    swapAmount: bigint;
  },
): Promise<{ amountIn: bigint; amountOut: bigint }> {
  const { quotes } = await getQuotes(
    client,
    lensQuoter,
    args.exactOut,
    args.tokenIn,
    args.tokenOut,
    args.swapAmount,
  );
  return pickVenue(quotes, AMM.UNI_V3, args.fee / 100);
}

export async function lensQuoteV4(
  client: PublicClient,
  lensQuoter: Address,
  args: {
    exactOut: boolean;
    tokenIn: Address;
    tokenOut: Address;
    fee: number;
    tickSpacing: number;
    hooks: Address;
    swapAmount: bigint;
  },
): Promise<{ amountIn: bigint; amountOut: bigint }> {
  // Hooked / non-standard fee+spacing pairs are not in getQuotes; pass them via
  // buildBestSwap / ViaETH / ViaToken. Standard hookless V4 tiers only here.
  void args.tickSpacing;
  void args.hooks;
  const { quotes } = await getQuotes(
    client,
    lensQuoter,
    args.exactOut,
    args.tokenIn,
    args.tokenOut,
    args.swapAmount,
  );
  return pickVenue(quotes, AMM.UNI_V4, args.fee / 100);
}

export async function lensQuoteSwapr(
  client: PublicClient,
  lensQuoter: Address,
  args: {
    exactOut: boolean;
    tokenIn: Address;
    tokenOut: Address;
    swapAmount: bigint;
  },
): Promise<{ amountIn: bigint; amountOut: bigint; feeBps: bigint }> {
  const { quotes } = await getQuotes(
    client,
    lensQuoter,
    args.exactOut,
    args.tokenIn,
    args.tokenOut,
    args.swapAmount,
  );
  const match = quotes.find((q) => Number(q.source) === AMM.SWAPR_V3);
  if (!match) return { amountIn: 0n, amountOut: 0n, feeBps: 0n };
  return {
    amountIn: match.amountIn,
    amountOut: match.amountOut,
    feeBps: match.feeBps,
  };
}

export async function zGetQuotes(
  client: PublicClient,
  lensQuoter: Address,
  exactOut: boolean,
  tokenIn: Address,
  tokenOut: Address,
  swapAmount: bigint,
) {
  return getQuotes(client, lensQuoter, exactOut, tokenIn, tokenOut, swapAmount);
}
