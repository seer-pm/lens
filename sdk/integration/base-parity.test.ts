import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { zeroAddress } from "viem";
import {
  DEX,
  startFork,
  type ForkContext,
} from "./setup/anvil.js";
import { assertExact } from "./helpers/assert.js";
import {
  BASE_OUTCOME,
  BASE_OUTCOME_FEE,
  BASE_sUSDS,
} from "./helpers/tokens.js";
import { quoteV3Official } from "./refs/v3Quote.js";
import { lensQuoteV3 } from "./helpers/lensQuoter.js";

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

const SUSDS_IN = 100_000_000_000_000_000n; // 0.1 sUSDS
const OUTCOME_IN = 100_000_000_000_000_000n; // 0.1 outcome

describe("Base Seer parity: sUSDS <> OUTCOME vs QuoterV2", () => {
  let fork: ForkContext;

  beforeAll(async () => {
    fork = await startFork("base");

    const pool = await fork.publicClient.readContract({
      address: DEX.base.v3Factory,
      abi: FACTORY_ABI,
      functionName: "getPool",
      args: [BASE_sUSDS, BASE_OUTCOME, BASE_OUTCOME_FEE],
    });
    expect(pool, "expected sUSDS/OUTCOME V3 pool on Base").not.toBe(zeroAddress);
  }, 300_000);

  afterAll(async () => {
    await fork?.stop();
  });

  it("exact-in sUSDS→OUTCOME matches QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: BASE_sUSDS,
      tokenOut: BASE_OUTCOME,
      fee: BASE_OUTCOME_FEE,
      swapAmount: SUSDS_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.base.v3Quoter,
      tokenIn: BASE_sUSDS,
      tokenOut: BASE_OUTCOME,
      fee: BASE_OUTCOME_FEE,
      amount: SUSDS_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 18,
    });
    assertExact(z.amountOut, sdk.amountOut, "Base sUSDS→OUTCOME amountOut");
  });

  it("exact-in OUTCOME→sUSDS matches QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: BASE_OUTCOME,
      tokenOut: BASE_sUSDS,
      fee: BASE_OUTCOME_FEE,
      swapAmount: OUTCOME_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.base.v3Quoter,
      tokenIn: BASE_OUTCOME,
      tokenOut: BASE_sUSDS,
      fee: BASE_OUTCOME_FEE,
      amount: OUTCOME_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 18,
    });
    assertExact(z.amountOut, sdk.amountOut, "Base OUTCOME→sUSDS amountOut");
  });
});
