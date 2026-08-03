import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { zeroAddress, type Address, type Hex } from "viem";
import { FeeAmount } from "@uniswap/v3-sdk";
import {
  ANVIL_ADDRESS,
  DEX,
  startFork,
  LENS_QUOTER_ABI,
  type ForkContext,
} from "./setup/anvil.js";
import { assertExact } from "./helpers/assert.js";
import {
  balanceOf,
  fundNative,
  OP_USDC,
  OP_WETH,
} from "./helpers/tokens.js";
import { lensQuoteV3, lensQuoteV4 } from "./helpers/lensQuoter.js";
import { quoteV3Official } from "./refs/v3Quote.js";
import { quoteV4Official } from "./refs/v4Quote.js";

const FACTORY_ABI = [
  {
    type: "function",
    name: "getPool",
    stateMutability: "view",
    inputs: [
      { name: "tokenA", type: "address" },
      { name: "tokenB", type: "address" },
      { name: "fee", type: "uint24" },
    ],
    outputs: [{ name: "pool", type: "address" }],
  },
] as const;

const ETH_IN = 50_000_000_000_000_000n; // 0.05 ETH
const USDC_OUT_TARGET = 50_000_000n; // 50 USDC

/**
 * Shared OP Anvil fork for V3 + V4 (one fork avoids public-RPC rate limits).
 */
describe("OP Uni V3/V4 parity vs official SDKs", () => {
  let fork: ForkContext;
  let v4Fee: number;
  let v4TickSpacing: number;

  beforeAll(async () => {
    fork = await startFork("op");

    const v3Pool = await fork.publicClient.readContract({
      address: DEX.optimism.v3Factory,
      abi: FACTORY_ABI,
      functionName: "getPool",
      args: [OP_WETH, OP_USDC, FeeAmount.LOW],
    });
    expect(v3Pool).not.toBe(zeroAddress);

    const probeOrder = [
      { fee: 500, tickSpacing: 10 },
      { fee: 3000, tickSpacing: 60 },
      { fee: 100, tickSpacing: 1 },
      { fee: 10000, tickSpacing: 200 },
    ];
    let found: { fee: number; tickSpacing: number } | undefined;
    for (const pair of probeOrder) {
      try {
        const q = await lensQuoteV4(fork.publicClient, fork.lensQuoter, {
          exactOut: false,
          tokenIn: zeroAddress,
          tokenOut: OP_USDC,
          fee: pair.fee,
          tickSpacing: pair.tickSpacing,
          hooks: zeroAddress,
          swapAmount: ETH_IN,
        });
        if (q.amountOut > 0n) {
          found = pair;
          break;
        }
      } catch {
        // try next
      }
    }
    expect(found, "expected a liquid Uni V4 ETH/USDC pool on OP").toBeTruthy();
    v4Fee = found!.fee;
    v4TickSpacing = found!.tickSpacing;
  }, 300_000);

  afterAll(async () => {
    await fork?.stop();
  });

  describe("smoke WETH/USDC", () => {
  it("V3 exact-in ETH→USDC fee 500: quote matches SwapQuoter→QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: FeeAmount.LOW,
      swapAmount: ETH_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v3Quoter,
      tokenIn: OP_WETH,
      tokenOut: OP_USDC,
      fee: FeeAmount.LOW,
      amount: ETH_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 6,
    });

    assertExact(z.amountOut, sdk.amountOut, "V3 exactIn amountOut");
    assertExact(z.amountIn, sdk.amountIn, "V3 exactIn amountIn");
  });

  it("V3 exact-out USDC←ETH fee 500: quote matches SwapQuoter→QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: true,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: FeeAmount.LOW,
      swapAmount: USDC_OUT_TARGET,
    });
    expect(z.amountIn).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v3Quoter,
      tokenIn: OP_WETH,
      tokenOut: OP_USDC,
      fee: FeeAmount.LOW,
      amount: USDC_OUT_TARGET,
      exactOut: true,
      decimalsIn: 18,
      decimalsOut: 6,
    });

    assertExact(z.amountIn, sdk.amountIn, "V3 exactOut amountIn");
    assertExact(z.amountOut, sdk.amountOut, "V3 exactOut amountOut");
  });

  it("buildBestSwap exact-in ETH→USDC realizes quoted amountOut", async () => {
    const user = ANVIL_ADDRESS as Address;
    const snap = await fork.testClient.snapshot();
    try {
      await fundNative(fork.testClient, user, ETH_IN + 10n ** 18n);
      const usdcBefore = await balanceOf(fork.publicClient, OP_USDC, user);
      const deadline = BigInt(Math.floor(Date.now() / 1000) + 600);

      const { result } = await fork.publicClient.simulateContract({
        address: fork.lensQuoter,
        abi: LENS_QUOTER_ABI,
        functionName: "buildBestSwap",
        args: [user, false, zeroAddress, OP_USDC, ETH_IN, 0n, deadline, 0, 0, zeroAddress],
      });
      const [best, target, callData, , msgValue] = result as readonly [
        { amountOut: bigint },
        Address,
        Hex,
        bigint,
        bigint,
      ];

      const hash = await fork.walletClient.sendTransaction({
        to: target,
        data: callData,
        value: msgValue,
        account: fork.walletClient.account!,
        chain: fork.walletClient.chain,
      });
      await fork.publicClient.waitForTransactionReceipt({ hash });

      const usdcAfter = await balanceOf(fork.publicClient, OP_USDC, user);
      assertExact(usdcAfter - usdcBefore, best.amountOut, "best-swap delta vs quote");
    } finally {
      await fork.testClient.revert({ id: snap });
    }
  });

  it("V3 USDC→ETH fee 500: quote matches SwapQuoter→QuoterV2", async () => {
    const usdcIn = 100_000_000n;

    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: OP_USDC,
      tokenOut: zeroAddress,
      fee: FeeAmount.LOW,
      swapAmount: usdcIn,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v3Quoter,
      tokenIn: OP_USDC,
      tokenOut: OP_WETH,
      fee: FeeAmount.LOW,
      amount: usdcIn,
      exactOut: false,
      decimalsIn: 6,
      decimalsOut: 18,
    });
    assertExact(z.amountOut, sdk.amountOut, "V3 USDC→ETH amountOut");
  });

  it("V4 exact-in ETH→USDC: quote matches v4-sdk PoolKey + V4Quoter", async () => {
    const z = await lensQuoteV4(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: v4Fee,
      tickSpacing: v4TickSpacing,
      hooks: zeroAddress,
      swapAmount: ETH_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV4Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v4Quoter,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: v4Fee,
      tickSpacing: v4TickSpacing,
      amount: ETH_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 6,
    });

    assertExact(z.amountOut, sdk.amountOut, "V4 exactIn amountOut");
    assertExact(z.amountIn, sdk.amountIn, "V4 exactIn amountIn");
  });

  it("V4 exact-out USDC←ETH: quote matches V4Quoter", async () => {
    const z = await lensQuoteV4(fork.publicClient, fork.lensQuoter, {
      exactOut: true,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: v4Fee,
      tickSpacing: v4TickSpacing,
      hooks: zeroAddress,
      swapAmount: USDC_OUT_TARGET,
    });
    expect(z.amountIn).toBeGreaterThan(0n);

    const sdk = await quoteV4Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v4Quoter,
      tokenIn: zeroAddress,
      tokenOut: OP_USDC,
      fee: v4Fee,
      tickSpacing: v4TickSpacing,
      amount: USDC_OUT_TARGET,
      exactOut: true,
      decimalsIn: 18,
      decimalsOut: 6,
    });

    assertExact(z.amountIn, sdk.amountIn, "V4 exactOut amountIn");
    assertExact(z.amountOut, sdk.amountOut, "V4 exactOut amountOut");
  });
  }); // smoke WETH/USDC
});
