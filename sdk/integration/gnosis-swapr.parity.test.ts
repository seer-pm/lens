import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { zeroAddress } from "viem";
import { startFork, type ForkContext } from "./setup/anvil.js";
import { assertExact } from "./helpers/assert.js";
import {
  ETH,
  GNOSIS_OUTCOME,
  GNOSIS_sDAI,
  GNOSIS_WETH,
  GNOSIS_WXDAI,
} from "./helpers/tokens.js";
import { Lens } from "../src/client.js";
import {
  configureSwaprRpc,
  quoteSwaprOfficial,
  quoteSwaprTwoHopExactIn,
} from "./refs/swaprQuote.js";
import { lensQuoteSwapr } from "./helpers/lensQuoter.js";

/** Small amounts to stay within outcome pool liquidity. */
const SDAI_IN = 100_000_000_000_000_000n; // 0.1 sDAI
const OUTCOME_IN = 100_000_000_000_000_000n; // 0.1 outcome
const XDAI_IN = 100_000_000_000_000_000n; // 0.1 xDAI / wxDAI
const WETH_IN = 10_000_000_000_000_000n; // 0.01 WETH (smoke)

const RECIPIENT = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

describe("Gnosis Seer parity: Lens.quote vs SwaprV3Trade", () => {
  let fork: ForkContext;
  let lens: Lens;

  beforeAll(async () => {
    fork = await startFork("gnosis");
    configureSwaprRpc(fork.rpcUrl);
    lens = new Lens(fork.publicClient, 100, fork.lensQuoter);
  }, 300_000);

  afterAll(async () => {
    await fork?.stop();
  });

  describe("sDAI <> OUTCOME (direct)", () => {
    it("exact-in sDAI→OUTCOME matches Swapr single-hop (via Lens.quote path)", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_sDAI,
        tokenOut: GNOSIS_OUTCOME,
        amount: SDAI_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(false);

      // Anti-regression: must not leak sDAI→WXDAI convertToAssets-ish mid quote.
      const wxdaiOut = await quoteSwaprOfficial({
        tokenIn: GNOSIS_sDAI,
        tokenOut: GNOSIS_WXDAI,
        decimalsIn: 18,
        decimalsOut: 18,
        symbolIn: "sDAI",
        symbolOut: "WXDAI",
        amount: SDAI_IN,
        exactOut: false,
      });
      expect(z.amountOut).not.toBe(wxdaiOut.amountOut);

      const sdk = await quoteSwaprOfficial({
        tokenIn: GNOSIS_sDAI,
        tokenOut: GNOSIS_OUTCOME,
        decimalsIn: 18,
        decimalsOut: 18,
        symbolIn: "sDAI",
        symbolOut: "YES",
        amount: SDAI_IN,
        exactOut: false,
      });
      assertExact(z.amountOut, sdk.amountOut, "sDAI→OUTCOME amountOut");
      assertExact(z.amountIn, sdk.amountIn, "sDAI→OUTCOME amountIn");
    });

    it("exact-in OUTCOME→sDAI matches Swapr single-hop", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_OUTCOME,
        tokenOut: GNOSIS_sDAI,
        amount: OUTCOME_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(false);

      const sdk = await quoteSwaprOfficial({
        tokenIn: GNOSIS_OUTCOME,
        tokenOut: GNOSIS_sDAI,
        decimalsIn: 18,
        decimalsOut: 18,
        symbolIn: "YES",
        symbolOut: "sDAI",
        amount: OUTCOME_IN,
        exactOut: false,
      });
      assertExact(z.amountOut, sdk.amountOut, "OUTCOME→sDAI amountOut");
    });
  });

  describe("wxDAI <> OUTCOME (via sDAI)", () => {
    it("exact-in wxDAI→OUTCOME matches two-hop Swapr via sDAI", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_WXDAI,
        tokenOut: GNOSIS_OUTCOME,
        amount: XDAI_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(true);

      const sdk = await quoteSwaprTwoHopExactIn({
        client: fork.publicClient,
        tokenIn: GNOSIS_WXDAI,
        mid: GNOSIS_sDAI,
        tokenOut: GNOSIS_OUTCOME,
        amount: XDAI_IN,
      });
      assertExact(z.amountOut, sdk.amountOut, "wxDAI→OUTCOME via sDAI amountOut");
    });

    it("exact-in OUTCOME→wxDAI matches two-hop Swapr via sDAI", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_OUTCOME,
        tokenOut: GNOSIS_WXDAI,
        amount: OUTCOME_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(true);

      const sdk = await quoteSwaprTwoHopExactIn({
        client: fork.publicClient,
        tokenIn: GNOSIS_OUTCOME,
        mid: GNOSIS_sDAI,
        tokenOut: GNOSIS_WXDAI,
        amount: OUTCOME_IN,
      });
      assertExact(z.amountOut, sdk.amountOut, "OUTCOME→wxDAI via sDAI amountOut");
    });
  });

  describe("xDAI <> OUTCOME (via sDAI)", () => {
    it("exact-in xDAI→OUTCOME matches two-hop Swapr via sDAI", async () => {
      const z = await lens.quote({
        tokenIn: ETH,
        tokenOut: GNOSIS_OUTCOME,
        amount: XDAI_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(true);
      expect(z.msgValue).toBe(XDAI_IN);

      const sdk = await quoteSwaprTwoHopExactIn({
        client: fork.publicClient,
        tokenIn: GNOSIS_WXDAI,
        mid: GNOSIS_sDAI,
        tokenOut: GNOSIS_OUTCOME,
        amount: XDAI_IN,
      });
      assertExact(z.amountOut, sdk.amountOut, "xDAI→OUTCOME via sDAI amountOut");
    });

    it("exact-in OUTCOME→xDAI matches two-hop Swapr via sDAI", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_OUTCOME,
        tokenOut: ETH,
        amount: OUTCOME_IN,
        recipient: RECIPIENT,
      });
      expect(z.amountOut).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(true);

      const sdk = await quoteSwaprTwoHopExactIn({
        client: fork.publicClient,
        tokenIn: GNOSIS_OUTCOME,
        mid: GNOSIS_sDAI,
        tokenOut: GNOSIS_WXDAI,
        amount: OUTCOME_IN,
      });
      assertExact(z.amountOut, sdk.amountOut, "OUTCOME→xDAI via sDAI amountOut");
    });
  });

  /**
   * Regression: Swapr's `ExactOutputSingleParams` carries a `uint24 fee` that
   * `ExactInputSingleParams` does not. Encoding the fee-less Algebra shape yields
   * selector 0x61d4d5b3, which the deployed router does not implement, so every
   * exact-out swap reverted with no data.
   *
   * `Lens.quote` runs the executability guard, so these also assert the built
   * calldata actually simulates against the live router.
   */
  describe("exact-out (Swapr ExactOutputSingleParams ABI)", () => {
    /** exactOutputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160)) */
    const EXACT_OUTPUT_SINGLE = "0xdb3e2198";

    const OUTCOME_OUT = 100_000_000_000_000_000n; // 0.1 outcome
    const SDAI_OUT = 100_000_000_000_000_000n; // 0.1 sDAI

    it("exact-out sDAI→OUTCOME builds calldata the Swapr router accepts", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_sDAI,
        tokenOut: GNOSIS_OUTCOME,
        amount: OUTCOME_OUT,
        recipient: RECIPIENT,
        exactOut: true,
      });

      expect(z.amountOut).toBe(OUTCOME_OUT);
      expect(z.amountIn).toBeGreaterThan(0n);
      expect(z.isTwoHop).toBe(false);
      expect(z.target.toLowerCase()).toBe(fork.swapRouter.toLowerCase());
      expect(z.data.slice(0, 10)).toBe(EXACT_OUTPUT_SINGLE);
    });

    it("exact-out OUTCOME→sDAI builds calldata the Swapr router accepts", async () => {
      const z = await lens.quote({
        tokenIn: GNOSIS_OUTCOME,
        tokenOut: GNOSIS_sDAI,
        amount: SDAI_OUT,
        recipient: RECIPIENT,
        exactOut: true,
      });

      expect(z.amountOut).toBe(SDAI_OUT);
      expect(z.amountIn).toBeGreaterThan(0n);
      expect(z.target.toLowerCase()).toBe(fork.swapRouter.toLowerCase());
      expect(z.data.slice(0, 10)).toBe(EXACT_OUTPUT_SINGLE);
    });
  });

  describe("smoke WETH", () => {
    it("exact-in WETH→WXDAI still matches Swapr", async () => {
      const z = await lensQuoteSwapr(fork.publicClient, fork.lensQuoter, {
        exactOut: false,
        tokenIn: GNOSIS_WETH,
        tokenOut: GNOSIS_WXDAI,
        swapAmount: WETH_IN,
      });
      expect(z.amountOut).toBeGreaterThan(0n);

      const sdk = await quoteSwaprOfficial({
        tokenIn: GNOSIS_WETH,
        tokenOut: GNOSIS_WXDAI,
        decimalsIn: 18,
        decimalsOut: 18,
        symbolIn: "WETH",
        symbolOut: "WXDAI",
        amount: WETH_IN,
        exactOut: false,
      });
      assertExact(z.amountOut, sdk.amountOut, "WETH→WXDAI smoke amountOut");
    });

    it("exact-in xDAI→WETH still matches Swapr", async () => {
      const z = await lensQuoteSwapr(fork.publicClient, fork.lensQuoter, {
        exactOut: false,
        tokenIn: zeroAddress,
        tokenOut: GNOSIS_WETH,
        swapAmount: XDAI_IN,
      });
      expect(z.amountOut).toBeGreaterThan(0n);

      const sdk = await quoteSwaprOfficial({
        tokenIn: GNOSIS_WXDAI,
        tokenOut: GNOSIS_WETH,
        decimalsIn: 18,
        decimalsOut: 18,
        symbolIn: "WXDAI",
        symbolOut: "WETH",
        amount: XDAI_IN,
        exactOut: false,
      });
      assertExact(z.amountOut, sdk.amountOut, "xDAI→WETH smoke amountOut");
    });
  });
});
