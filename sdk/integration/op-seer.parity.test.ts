import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { zeroAddress } from "viem";
import {
  DEX,
  startFork,
  type ForkContext,
} from "./setup/anvil.js";
import { assertExact } from "./helpers/assert.js";
import {
  OP_OUTCOME,
  OP_OUTCOME_FEE,
  OP_sUSDS,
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

describe("OP Seer parity: sUSDS <> OUTCOME vs QuoterV2", () => {
  let fork: ForkContext;

  beforeAll(async () => {
    fork = await startFork("op");

    const pool = await fork.publicClient.readContract({
      address: DEX.optimism.v3Factory,
      abi: FACTORY_ABI,
      functionName: "getPool",
      args: [OP_sUSDS, OP_OUTCOME, OP_OUTCOME_FEE],
    });
    expect(pool, "expected sUSDS/OUTCOME V3 pool on OP").not.toBe(zeroAddress);
  }, 300_000);

  afterAll(async () => {
    await fork?.stop();
  });

  it("exact-in sUSDS→OUTCOME matches QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: OP_sUSDS,
      tokenOut: OP_OUTCOME,
      fee: OP_OUTCOME_FEE,
      swapAmount: SUSDS_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v3Quoter,
      tokenIn: OP_sUSDS,
      tokenOut: OP_OUTCOME,
      fee: OP_OUTCOME_FEE,
      amount: SUSDS_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 18,
    });
    assertExact(z.amountOut, sdk.amountOut, "OP sUSDS→OUTCOME amountOut");
  });

  it("exact-in OUTCOME→sUSDS matches QuoterV2", async () => {
    const z = await lensQuoteV3(fork.publicClient, fork.lensQuoter, {
      exactOut: false,
      tokenIn: OP_OUTCOME,
      tokenOut: OP_sUSDS,
      fee: OP_OUTCOME_FEE,
      swapAmount: OUTCOME_IN,
    });
    expect(z.amountOut).toBeGreaterThan(0n);

    const sdk = await quoteV3Official(fork.publicClient, {
      chainId: fork.chainId,
      quoter: DEX.optimism.v3Quoter,
      tokenIn: OP_OUTCOME,
      tokenOut: OP_sUSDS,
      fee: OP_OUTCOME_FEE,
      amount: OUTCOME_IN,
      exactOut: false,
      decimalsIn: 18,
      decimalsOut: 18,
    });
    assertExact(z.amountOut, sdk.amountOut, "OP OUTCOME→sUSDS amountOut");
  });
});
