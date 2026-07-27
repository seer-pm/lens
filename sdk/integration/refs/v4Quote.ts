import { Ether, Token } from "@uniswap/sdk-core";
import { Pool } from "@uniswap/v4-sdk";
import {
  decodeFunctionResult,
  encodeFunctionData,
  parseAbi,
  zeroAddress,
  type Address,
  type PublicClient,
} from "viem";

// Quoter uses struct QuoteExactSingleParams — match LensQuoter / IV4Quoter layout
const V4_QUOTER_STRUCT_ABI = parseAbi([
  "function quoteExactInputSingle(( (address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks) poolKey, bool zeroForOne, uint128 exactAmount, bytes hookData ) params) returns (uint256 amountOut, uint256 gasEstimate)",
  "function quoteExactOutputSingle(( (address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks) poolKey, bool zeroForOne, uint128 exactAmount, bytes hookData ) params) returns (uint256 amountIn, uint256 gasEstimate)",
]);

export interface V4QuoteParams {
  chainId: number;
  quoter: Address;
  /** Native = address(0); do not wrap to WETH for V4. */
  tokenIn: Address;
  tokenOut: Address;
  fee: number;
  tickSpacing: number;
  hooks?: Address;
  amount: bigint;
  exactOut: boolean;
  decimalsIn: number;
  decimalsOut: number;
}

function toCurrency(chainId: number, token: Address, decimals: number, symbol: string) {
  if (token === zeroAddress) {
    return Ether.onChain(chainId);
  }
  return new Token(chainId, token, decimals, symbol);
}

function currencyAddr(c: string): Address {
  // v4-sdk PoolKey stores ADDRESS_ZERO for native
  if (!c || c === "NATIVE" || c.toLowerCase() === zeroAddress) {
    return zeroAddress;
  }
  return c as Address;
}

/**
 * Official Uni V4 quote: Pool.getPoolKey from v4-sdk → V4Quoter eth_call.
 * PoolKey.currency0/1 are address strings (native = 0x0).
 */
export async function quoteV4Official(
  client: PublicClient,
  p: V4QuoteParams,
): Promise<{ amountIn: bigint; amountOut: bigint }> {
  const currencyIn = toCurrency(p.chainId, p.tokenIn, p.decimalsIn, "IN");
  const currencyOut = toCurrency(p.chainId, p.tokenOut, p.decimalsOut, "OUT");
  const hooks = p.hooks ?? zeroAddress;

  const poolKey = Pool.getPoolKey(currencyIn, currencyOut, p.fee, p.tickSpacing, hooks);

  const currency0 = currencyAddr(poolKey.currency0);
  const currency1 = currencyAddr(poolKey.currency1);

  const inAddr = p.tokenIn.toLowerCase();
  const zeroForOne = inAddr === currency0.toLowerCase();

  const params = {
    poolKey: {
      currency0,
      currency1,
      fee: poolKey.fee,
      tickSpacing: poolKey.tickSpacing,
      hooks: poolKey.hooks as Address,
    },
    zeroForOne,
    exactAmount: p.amount,
    hookData: "0x" as `0x${string}`,
  };

  const data = encodeFunctionData({
    abi: V4_QUOTER_STRUCT_ABI,
    functionName: p.exactOut ? "quoteExactOutputSingle" : "quoteExactInputSingle",
    args: [params],
  });

  const raw = await client.call({ to: p.quoter, data });
  if (!raw.data) throw new Error("V4 Quoter returned empty data");

  if (!p.exactOut) {
    const decoded = decodeFunctionResult({
      abi: V4_QUOTER_STRUCT_ABI,
      functionName: "quoteExactInputSingle",
      data: raw.data,
    });
    return { amountIn: p.amount, amountOut: decoded[0] };
  }

  const decoded = decodeFunctionResult({
    abi: V4_QUOTER_STRUCT_ABI,
    functionName: "quoteExactOutputSingle",
    data: raw.data,
  });
  return { amountIn: decoded[0], amountOut: p.amount };
}

/** Standard Uni V4 fee → tickSpacing mapping used by LensQuoter._spacingFromBps. */
export const V4_FEE_SPACING: { fee: number; tickSpacing: number }[] = [
  { fee: 100, tickSpacing: 1 },
  { fee: 500, tickSpacing: 10 },
  { fee: 3000, tickSpacing: 60 },
  { fee: 10000, tickSpacing: 200 },
];
