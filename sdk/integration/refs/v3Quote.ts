import {
  CurrencyAmount,
  Percent,
  Token,
  TradeType,
  WETH9,
} from "@uniswap/sdk-core";
import { FeeAmount, Pool, Route, SwapQuoter } from "@uniswap/v3-sdk";
import {
  decodeFunctionResult,
  parseAbi,
  type Address,
  type PublicClient,
} from "viem";
import { sqrtLimit } from "../helpers/tokens.js";

const QUOTER_V2_ABI = parseAbi([
  "function quoteExactInputSingle((address tokenIn, address tokenOut, uint256 amountIn, uint24 fee, uint160 sqrtPriceLimitX96) params) returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)",
  "function quoteExactOutputSingle((address tokenIn, address tokenOut, uint256 amount, uint24 fee, uint160 sqrtPriceLimitX96) params) returns (uint256 amountIn, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)",
]);

/** Dummy pool state — only fee/tokens are used by SwapQuoter encoding. */
function dummyPool(tokenA: Token, tokenB: Token, fee: FeeAmount): Pool {
  return new Pool(tokenA, tokenB, fee, "79228162514264337593543950336", "1000000000000000000", 0);
}

export interface V3QuoteParams {
  chainId: number;
  quoter: Address;
  /** Wrapped token in (WETH, not native). */
  tokenIn: Address;
  tokenOut: Address;
  fee: FeeAmount;
  amount: bigint;
  exactOut: boolean;
  /** decimals for encoding CurrencyAmount */
  decimalsIn: number;
  decimalsOut: number;
}

/**
 * Official Uni V3 quote path: SwapQuoter.quoteCallParameters → QuoterV2 eth_call.
 * Uses the same sqrtPriceLimitX96 bounds as LensQuoter.
 */
export async function quoteV3Official(
  client: PublicClient,
  p: V3QuoteParams,
): Promise<{ amountIn: bigint; amountOut: bigint }> {
  const tokenIn = new Token(p.chainId, p.tokenIn, p.decimalsIn);
  const tokenOut = new Token(p.chainId, p.tokenOut, p.decimalsOut);
  const pool = dummyPool(tokenIn, tokenOut, p.fee);
  const route = new Route([pool], tokenIn, tokenOut);

  const amount = p.exactOut
    ? CurrencyAmount.fromRawAmount(tokenOut, p.amount.toString())
    : CurrencyAmount.fromRawAmount(tokenIn, p.amount.toString());

  const limit = sqrtLimit(p.tokenIn, p.tokenOut);
  const { calldata } = SwapQuoter.quoteCallParameters(route, amount, p.exactOut
    ? TradeType.EXACT_OUTPUT
    : TradeType.EXACT_INPUT, {
    useQuoterV2: true,
    sqrtPriceLimitX96: limit.toString(),
  });

  const raw = await client.call({
    to: p.quoter,
    data: calldata as `0x${string}`,
  });
  if (!raw.data) throw new Error("V3 QuoterV2 returned empty data");

  if (!p.exactOut) {
    const decoded = decodeFunctionResult({
      abi: QUOTER_V2_ABI,
      functionName: "quoteExactInputSingle",
      data: raw.data,
    });
    return { amountIn: p.amount, amountOut: decoded[0] };
  }

  const decoded = decodeFunctionResult({
    abi: QUOTER_V2_ABI,
    functionName: "quoteExactOutputSingle",
    data: raw.data,
  });
  return { amountIn: decoded[0], amountOut: p.amount };
}

export { FeeAmount, WETH9, Percent };
