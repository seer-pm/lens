import { describe, it, expect, vi } from "vitest";
import { decodeFunctionData, parseAbi, zeroAddress } from "viem";
import type { Address, PublicClient } from "viem";
import {
  Lens,
  GNOSIS_sDAI,
  ETH,
  CHAINS,
  InsufficientLiquidityError,
  SwapRevertsError,
  SDAI_SWAP_ROUTER_ABI,
} from "./client.js";
import {
  assertSwapExecutable,
  erc20AllowanceSlot,
  erc20BalanceSlot,
  erc20SpendOverride,
  GAS_LIMIT_BPS,
} from "./gasGuard.js";

const RECIPIENT = "0x1111111111111111111111111111111111111111";
const TOKEN_A = "0x2222222222222222222222222222222222222222";
const TOKEN_B = "0x3333333333333333333333333333333333333333";
const CALL_DATA = "0xabcdef01";
const TARGET = "0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45";
const SDAI = GNOSIS_sDAI;
const OP_WETH = CHAINS[10].wnative;
const GNOSIS_WXDAI = CHAINS[100].wnative;

const bestQuote = {
  source: 0,
  feeBps: 30n,
  amountIn: 1_000_000n,
  amountOut: 2_000_000n,
};

const emptyB = { source: 0, feeBps: 0n, amountIn: 0n, amountOut: 0n };

/** Default gas guard: unlimited + capped calls succeed; estimate under cap. */
function gasGuardOk() {
  return {
    getBlock: async () => ({ gasLimit: 30_000_000n }),
    call: async () => ({ data: "0x" as const }),
    estimateGas: async () => 200_000n,
  };
}

function mockClient(handlers: {
  viaEth?: () => Promise<unknown>;
  viaToken?: (args: unknown[]) => Promise<unknown>;
  buildBestSwap?: (args: unknown[]) => Promise<unknown>;
  vault?: (functionName: string, amount: bigint) => bigint;
  getBlock?: () => Promise<{ gasLimit: bigint }>;
  call?: (args: unknown) => Promise<unknown>;
  estimateGas?: (args: unknown) => Promise<bigint>;
}): PublicClient {
  const gas = gasGuardOk();
  return {
    readContract: async ({
      functionName,
      args,
    }: {
      functionName: string;
      args?: unknown[];
    }) => {
      if (functionName === "buildBestSwapViaETH") {
        if (!handlers.viaEth) throw new Error("unexpected ViaETH");
        return handlers.viaEth();
      }
      if (functionName === "buildBestSwapViaToken") {
        if (!handlers.viaToken) throw new Error("unexpected ViaToken");
        return handlers.viaToken(args ?? []);
      }
      if (functionName === "buildBestSwap") {
        if (!handlers.buildBestSwap) throw new Error("unexpected buildBestSwap");
        return handlers.buildBestSwap(args ?? []);
      }
      if (functionName.startsWith("preview")) {
        if (!handlers.vault) throw new Error(`unexpected ${functionName}`);
        return handlers.vault(functionName, (args ?? [])[0] as bigint);
      }
      throw new Error(`unexpected ${functionName}`);
    },
    getBlock: handlers.getBlock ?? gas.getBlock,
    call: handlers.call ?? gas.call,
    estimateGas: handlers.estimateGas ?? gas.estimateGas,
  } as unknown as PublicClient;
}

describe("quote ERC20 ↔ ERC20", () => {
  it("uses buildBestSwap only (no ViaETH)", async () => {
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const client = mockClient({
      viaEth,
      buildBestSwap: async () => [bestQuote, TARGET, CALL_DATA, 1_990_000n, 0n],
    });

    const lens = new Lens(client, 10);
    const result = await lens.quote({
      tokenIn: TOKEN_A,
      tokenOut: TOKEN_B,
      amount: 1_000_000n,
      recipient: RECIPIENT,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(result.amountIn).toBe(1_000_000n);
    expect(result.amountOut).toBe(2_000_000n);
    expect(result.isTwoHop).toBe(false);
    expect(result.sourceB).toBeNull();
    expect(result.target).toBe(TARGET);
    expect(result.data).toBe(CALL_DATA);
    expect(result.msgValue).toBe(0n);
  });

  it("forwards V4 hook args to buildBestSwap", async () => {
    const HOOK = "0x8D34ff3de81395859E14267f2678a3044344D040";
    const buildBestSwap = vi.fn(async () => [bestQuote, TARGET, CALL_DATA, 1_990_000n, 0n]);
    const client = mockClient({ buildBestSwap });

    const lens = new Lens(client, 8453);
    await lens.quote({
      tokenIn: TOKEN_A,
      tokenOut: TOKEN_B,
      amount: 1_000_000n,
      recipient: RECIPIENT,
      hookPoolFee: 3000,
      hookTickSpacing: 60,
      hookAddress: HOOK,
    });

    expect(buildBestSwap).toHaveBeenCalledOnce();
    const args = buildBestSwap.mock.calls[0]![0] as unknown[];
    // [to, exactOut, tokenIn, tokenOut, amount, slippageBps, deadline, hookPoolFee, hookTickSpacing, hookAddress]
    expect(args[7]).toBe(3000);
    expect(args[8]).toBe(60);
    expect(args[9]).toBe(HOOK);
  });

  it("uses buildBestSwap for sDAI ↔ ERC20 (no ViaETH, no ViaToken)", async () => {
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const viaToken = vi.fn(async () => {
      throw new Error("should not call ViaToken");
    });
    const directOut = 1_965_842_001_073_086_400n;
    const client = mockClient({
      viaEth,
      viaToken,
      buildBestSwap: async () => [
        { source: 3, feeBps: 30n, amountIn: 10n ** 18n, amountOut: directOut },
        TARGET,
        CALL_DATA,
        directOut,
        0n,
      ],
    });

    const lens = new Lens(client, 100);
    const result = await lens.quote({
      tokenIn: SDAI,
      tokenOut: TOKEN_B,
      amount: 10n ** 18n,
      recipient: RECIPIENT,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(viaToken).not.toHaveBeenCalled();
    expect(result.isTwoHop).toBe(false);
    expect(result.amountOut).toBe(directOut);
    expect(result.data).toBe(CALL_DATA);
  });

  it("rethrows when buildBestSwap fails", async () => {
    const directError = new Error("NoRoute");
    const client = mockClient({
      buildBestSwap: async () => {
        throw directError;
      },
    });

    const lens = new Lens(client, 10);
    await expect(
      lens.quote({
        tokenIn: TOKEN_A,
        tokenOut: TOKEN_B,
        amount: 1_000_000n,
        recipient: RECIPIENT,
      }),
    ).rejects.toBe(directError);
  });
});

describe("quote native / WNATIVE ↔ ERC20 (non-Gnosis)", () => {
  it("uses ViaETH for native ↔ ERC20", async () => {
    const buildBestSwap = vi.fn(async () => {
      throw new Error("should not be called");
    });
    const viaQuote = {
      source: 0,
      feeBps: 30n,
      amountIn: 1_000_000n,
      amountOut: 9_000_000n,
    };
    const client = mockClient({
      viaEth: async () => [viaQuote, emptyB, TARGET, "0xac9650d8aa", 1_000_000n],
      buildBestSwap,
    });

    const lens = new Lens(client, 10);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: TOKEN_B,
      amount: 1_000_000n,
      recipient: RECIPIENT,
    });

    expect(result.amountOut).toBe(9_000_000n);
    expect(result.target).toBe(TARGET);
    expect(result.data).toBe("0xac9650d8aa");
    expect(buildBestSwap).not.toHaveBeenCalled();
  });

  it("uses ViaETH for WNATIVE ↔ ERC20", async () => {
    const viaQuote = {
      source: 0,
      feeBps: 30n,
      amountIn: 1_000_000n,
      amountOut: 5_000_000n,
    };
    const client = mockClient({
      viaEth: async () => [viaQuote, emptyB, TARGET, "0xwrap", 0n],
    });

    const lens = new Lens(client, 10);
    const result = await lens.quote({
      tokenIn: OP_WETH,
      tokenOut: TOKEN_B,
      amount: 1_000_000n,
      recipient: RECIPIENT,
    });

    expect(result.amountOut).toBe(5_000_000n);
    expect(result.data).toBe("0xwrap");
  });

  it("rethrows ViaETH error (no sDAI path)", async () => {
    const viaEthError = new Error("NoRoute");
    const buildBestSwap = vi.fn(async () => {
      throw new Error("should not be called");
    });
    const viaToken = vi.fn(async () => {
      throw new Error("should not call ViaToken");
    });
    const client = mockClient({
      viaEth: async () => {
        throw viaEthError;
      },
      buildBestSwap,
      viaToken,
    });

    const lens = new Lens(client, 10);
    await expect(
      lens.quote({
        tokenIn: ETH,
        tokenOut: TOKEN_B,
        amount: 1_000_000n,
        recipient: RECIPIENT,
      }),
    ).rejects.toBe(viaEthError);
    expect(buildBestSwap).not.toHaveBeenCalled();
    expect(viaToken).not.toHaveBeenCalled();
  });
});

describe("quote native / WXDAI ↔ ERC20 (Gnosis, SDaiSwapRouter disabled)", () => {
  it("uses ViaToken(sDAI) directly for xDAI ↔ ERC20 (no ViaETH)", async () => {
    const hop1 = { source: 3, feeBps: 30n, amountIn: 10n, amountOut: 9n };
    const hop2 = { source: 3, feeBps: 30n, amountIn: 9n, amountOut: 8n };
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const buildBestSwap = vi.fn(async () => {
      throw new Error("should not be called");
    });
    const viaToken = vi.fn(async (args: unknown[]) => {
      expect(args[args.length - 1]).toBe(SDAI);
      return [hop1, hop2, TARGET, "0xsdai", 10n];
    });
    const client = mockClient({
      viaEth,
      buildBestSwap,
      viaToken,
    });

    const lens = new Lens(client, 100, undefined, zeroAddress);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: TOKEN_B,
      amount: 10n,
      recipient: RECIPIENT,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(buildBestSwap).not.toHaveBeenCalled();
    expect(viaToken).toHaveBeenCalled();
    expect(result.isTwoHop).toBe(true);
    expect(result.amountOut).toBe(8n);
    expect(result.msgValue).toBe(10n);
  });

  it("uses ViaToken(sDAI) directly for WXDAI ↔ ERC20 (no ViaETH)", async () => {
    const hop1 = { source: 3, feeBps: 30n, amountIn: 10n, amountOut: 9n };
    const hop2 = { source: 3, feeBps: 30n, amountIn: 9n, amountOut: 8n };
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const viaToken = vi.fn(async (args: unknown[]) => {
      expect(args[args.length - 1]).toBe(SDAI);
      return [hop1, hop2, TARGET, "0xsdai", 0n];
    });
    const client = mockClient({
      viaEth,
      viaToken,
    });

    const lens = new Lens(client, 100, undefined, zeroAddress);
    const result = await lens.quote({
      tokenIn: GNOSIS_WXDAI,
      tokenOut: TOKEN_B,
      amount: 10n,
      recipient: RECIPIENT,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(viaToken).toHaveBeenCalled();
    expect(result.amountOut).toBe(8n);
  });

  it("uses ViaToken(sDAI) for xDAI ↔ sDAI (single-hop mid endpoint)", async () => {
    const hop = { source: 3, feeBps: 30n, amountIn: 10n, amountOut: 9n };
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const viaToken = vi.fn(async (args: unknown[]) => {
      expect(args[args.length - 1]).toBe(SDAI);
      return [hop, emptyB, TARGET, "0xsdai-single", 10n];
    });
    const client = mockClient({
      viaEth,
      viaToken,
    });

    const lens = new Lens(client, 100, undefined, zeroAddress);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: SDAI,
      amount: 10n,
      recipient: RECIPIENT,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(viaToken).toHaveBeenCalled();
    expect(result.isTwoHop).toBe(false);
    expect(result.amountOut).toBe(9n);
    expect(result.msgValue).toBe(10n);
  });

  it("rethrows ViaToken error", async () => {
    const viaTokenError = new Error("NoRoute");
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const client = mockClient({
      viaEth,
      viaToken: async () => {
        throw viaTokenError;
      },
    });

    const lens = new Lens(client, 100, undefined, zeroAddress);
    await expect(
      lens.quote({
        tokenIn: ETH,
        tokenOut: TOKEN_B,
        amount: 10n,
        recipient: RECIPIENT,
      }),
    ).rejects.toBe(viaTokenError);
    expect(viaEth).not.toHaveBeenCalled();
  });
});

describe("quote native / WXDAI ↔ ERC20 via sDAI vault (Gnosis SDaiSwapRouter)", () => {
  const ROUTER = "0x4444444444444444444444444444444444444444";
  const routerAbi = parseAbi(SDAI_SWAP_ROUTER_ABI);
  const DEADLINE = 1_900_000_000n;
  const swapr = (amountIn: bigint, amountOut: bigint) =>
    [{ source: 3, feeBps: 1n, amountIn, amountOut }, TARGET, "0xunused", 0n, 0n];
  const decode = (data: string) =>
    decodeFunctionData({ abi: routerAbi, data: data as `0x${string}` });
  const noViaToken = vi.fn(async () => {
    throw new Error("should not use the Swapr WXDAI/sDAI pool");
  });

  it("buys with xDAI exact-in: deposit quote, then sDAI → outcome", async () => {
    const buildBestSwap = vi.fn(async (args: unknown[]) => {
      // [to, exactOut, tokenIn, tokenOut, amount, ...]
      expect(args.slice(1, 5)).toEqual([false, SDAI, TOKEN_B, 7_877n]);
      return swapr(7_877n, 1_000_000n);
    });
    const client = mockClient({
      viaToken: noViaToken,
      buildBestSwap,
      vault: (fn, amount) => {
        expect([fn, amount]).toEqual(["previewDeposit", 10_000n]);
        return 7_877n;
      },
    });

    const lens = new Lens(client, 100, undefined, ROUTER);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: TOKEN_B,
      amount: 10_000n,
      recipient: RECIPIENT,
      slippageBps: 100,
      deadline: DEADLINE,
    });

    expect(result).toMatchObject({
      amountIn: 10_000n,
      amountOut: 1_000_000n,
      target: ROUTER,
      msgValue: 10_000n,
      isTwoHop: true,
    });
    expect(decode(result.data)).toEqual({
      functionName: "buyExactIn",
      args: [zeroAddress, 10_000n, TOKEN_B, 990_000n, RECIPIENT, DEADLINE],
    });
  });

  it("buys with xDAI exact-out: sends the slippage-padded max as msg.value", async () => {
    const client = mockClient({
      viaToken: noViaToken,
      buildBestSwap: async (args) => {
        expect(args.slice(1, 5)).toEqual([true, SDAI, TOKEN_B, 500n]);
        return swapr(3_000n, 500n);
      },
      vault: (fn, amount) => {
        expect([fn, amount]).toEqual(["previewMint", 3_000n]);
        return 3_809n;
      },
    });

    const lens = new Lens(client, 100, undefined, ROUTER);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: TOKEN_B,
      amount: 500n,
      exactOut: true,
      recipient: RECIPIENT,
      slippageBps: 100,
      deadline: DEADLINE,
    });

    // ceil(3809 * 1.01) = 3848: the same max-in the Seer SDK derives from amountIn.
    expect(result).toMatchObject({ amountIn: 3_809n, amountOut: 500n, msgValue: 3_848n });
    expect(decode(result.data)).toEqual({
      functionName: "buyExactOut",
      args: [zeroAddress, 3_848n, TOKEN_B, 500n, RECIPIENT, DEADLINE],
    });
  });

  it("sells to WXDAI exact-in: outcome → sDAI, then redeem quote", async () => {
    const client = mockClient({
      viaToken: noViaToken,
      buildBestSwap: async (args) => {
        expect(args.slice(1, 5)).toEqual([false, TOKEN_B, SDAI, 1_000n]);
        return swapr(1_000n, 40n);
      },
      vault: (fn, amount) => {
        expect([fn, amount]).toEqual(["previewRedeem", 40n]);
        return 51n;
      },
    });

    const lens = new Lens(client, 100, undefined, ROUTER);
    const result = await lens.quote({
      tokenIn: TOKEN_B,
      tokenOut: GNOSIS_WXDAI,
      amount: 1_000n,
      recipient: RECIPIENT,
      slippageBps: 100,
      deadline: DEADLINE,
    });

    expect(result).toMatchObject({ amountIn: 1_000n, amountOut: 51n, msgValue: 0n });
    expect(decode(result.data)).toEqual({
      functionName: "sellExactIn",
      args: [TOKEN_B, 1_000n, GNOSIS_WXDAI, 50n, RECIPIENT, DEADLINE],
    });
  });

  it("sells to xDAI exact-out: withdraw quote sizes the sDAI the swap must produce", async () => {
    const simulations: { stateOverride?: { address: string; stateDiff?: { value: string }[] }[] }[] = [];
    const client = mockClient({
      call: async (args) => {
        simulations.push(args as (typeof simulations)[number]);
        return { data: "0x" };
      },
      viaToken: noViaToken,
      buildBestSwap: async (args) => {
        expect(args.slice(1, 5)).toEqual([true, TOKEN_B, SDAI, 3_939n]);
        return swapr(777n, 3_939n);
      },
      vault: (fn, amount) => {
        expect([fn, amount]).toEqual(["previewWithdraw", 5_000n]);
        return 3_939n;
      },
    });

    const lens = new Lens(client, 100, undefined, ROUTER);
    const result = await lens.quote({
      tokenIn: TOKEN_B,
      tokenOut: ETH,
      amount: 5_000n,
      exactOut: true,
      recipient: RECIPIENT,
      slippageBps: 100,
      deadline: DEADLINE,
    });

    expect(result).toMatchObject({ amountIn: 777n, amountOut: 5_000n, msgValue: 0n });
    expect(decode(result.data)).toEqual({
      functionName: "sellExactOut",
      args: [TOKEN_B, 785n, zeroAddress, 5_000n, RECIPIENT, DEADLINE],
    });
    // The router pulls the padded max up front, so the gas guard must fund that, not 777.
    const tokenOverride = simulations[0]!.stateOverride!.find((o) => o.address === TOKEN_B)!;
    expect(BigInt(tokenOverride.stateDiff![0]!.value)).toBe(785n);
  });

  it("quotes without an account: skips the simulation the router would reject", async () => {
    const call = vi.fn(async () => ({ data: "0x" as const }));
    const client = mockClient({
      viaToken: noViaToken,
      buildBestSwap: async () => swapr(7_877n, 1_000_000n),
      vault: () => 7_877n,
      call,
    });
    const lens = new Lens(client, 100, undefined, ROUTER);
    const params = { tokenIn: ETH, tokenOut: TOKEN_B, amount: 10_000n };

    const preview = await lens.quote({ ...params, recipient: zeroAddress });
    expect(preview.amountOut).toBe(1_000_000n);
    expect(call).not.toHaveBeenCalled();

    // A real recipient is still simulated.
    await lens.quote({ ...params, recipient: RECIPIENT });
    expect(call).toHaveBeenCalled();
  });

  it("keeps ViaToken(sDAI) for xDAI ↔ sDAI", async () => {
    const hop = { source: 3, feeBps: 30n, amountIn: 10n, amountOut: 9n };
    const viaToken = vi.fn(async () => [hop, emptyB, TARGET, "0xsdai-single", 10n]);
    const client = mockClient({ viaToken });

    const lens = new Lens(client, 100, undefined, ROUTER);
    const result = await lens.quote({ tokenIn: ETH, tokenOut: SDAI, amount: 10n, recipient: RECIPIENT });

    expect(viaToken).toHaveBeenCalled();
    expect(result.target).toBe(TARGET);
  });
});

describe("quote with intermediate", () => {
  it("uses buildBestSwapViaToken when intermediate is set", async () => {
    const hop1 = { source: 3, feeBps: 30n, amountIn: 1n, amountOut: 2n };
    const hop2 = { source: 3, feeBps: 30n, amountIn: 2n, amountOut: 3n };
    const viaEth = vi.fn(async () => {
      throw new Error("should not call ViaETH");
    });
    const viaToken = vi.fn(async () => [hop1, hop2, TARGET, "0xcalldata", 1n]);
    const client = mockClient({
      viaEth,
      viaToken,
    });

    const lens = new Lens(client, 100);
    const result = await lens.quote({
      tokenIn: ETH,
      tokenOut: TOKEN_B,
      amount: 1n,
      recipient: RECIPIENT,
      intermediate: SDAI,
    });

    expect(viaEth).not.toHaveBeenCalled();
    expect(viaToken).toHaveBeenCalled();
    expect(result.isTwoHop).toBe(true);
    expect(result.amountOut).toBe(3n);
    expect(result.data).toBe("0xcalldata");
  });
});

describe("InsufficientLiquidityError", () => {
  it("has stable code and name", () => {
    const err = new InsufficientLiquidityError();
    expect(err).toBeInstanceOf(Error);
    expect(err).toBeInstanceOf(InsufficientLiquidityError);
    expect(err.name).toBe("InsufficientLiquidityError");
    expect(err.code).toBe("INSUFFICIENT_LIQUIDITY");
    expect(err.message).toMatch(/smaller amount/i);
  });
});

describe("assertSwapExecutable", () => {
  const result = {
    amountIn: 1_000_000n,
    amountOut: 2_000_000n,
    target: TARGET,
    data: CALL_DATA,
    msgValue: 0n,
    isTwoHop: false,
    sourceA: "Uniswap V3",
    sourceB: null,
  };

  it("passes when capped call succeeds", async () => {
    const client = mockClient({});
    await expect(
      assertSwapExecutable(client, {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: 1_000_000n,
        result,
      }),
    ).resolves.toBeUndefined();
  });

  it("throws InsufficientLiquidityError when unlimited ok but gas-capped fails", async () => {
    let calls = 0;
    const client = mockClient({
      getBlock: async () => ({ gasLimit: 17_000_000n }),
      call: async (args: unknown) => {
        calls++;
        const gas = (args as { gas?: bigint }).gas;
        if (gas !== undefined) throw new Error("out of gas");
        return { data: "0x" };
      },
    });

    await expect(
      assertSwapExecutable(client, {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: 1_000_000n,
        result,
      }),
    ).rejects.toBeInstanceOf(InsufficientLiquidityError);
    expect(calls).toBe(2);
  });

  it("throws when estimateGas exceeds 90% of block gas limit", async () => {
    const gasLimit = 17_000_000n;
    const client = mockClient({
      getBlock: async () => ({ gasLimit }),
      call: async () => ({ data: "0x" }),
      estimateGas: async () => (gasLimit * GAS_LIMIT_BPS) / 10000n + 1n,
    });

    await expect(
      assertSwapExecutable(client, {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: 1_000_000n,
        result,
      }),
    ).rejects.toBeInstanceOf(InsufficientLiquidityError);
  });

  const PROBE_ADDRESS = "0x0000000000000000000000000000000000f0f0f0";
  const WORD_ONE = `0x${"0".repeat(63)}1`;
  const WORD_MAX = `0x${"f".repeat(64)}`;
  const AMOUNT_IN = 1_000_000n;
  const WORD_AMOUNT_IN = `0x${AMOUNT_IN.toString(16).padStart(64, "0")}`;

  /**
   * Simulates the override-verification probes: the code-override support check,
   * `balanceOf` and `allowance`. The swap call itself always reverts.
   */
  function revertingSwapClient(
    overrides: { probe?: string; balance?: string; allowance?: string } = {},
  ) {
    return mockClient({
      call: async (args: unknown) => {
        const { to, data } = args as { to: string; data: string };
        if (to === PROBE_ADDRESS) return { data: overrides.probe ?? WORD_ONE };
        if (data.startsWith("0x70a08231"))
          return { data: overrides.balance ?? WORD_AMOUNT_IN };
        if (data.startsWith("0xdd62ed3e"))
          return { data: overrides.allowance ?? WORD_MAX };
        throw new Error("execution reverted");
      },
    });
  }

  it("throws SwapRevertsError when the sim reverts and the overrides applied", async () => {
    const err = await assertSwapExecutable(revertingSwapClient(), {
      account: RECIPIENT,
      tokenIn: TOKEN_A,
      amountIn: AMOUNT_IN,
      result,
    }).then(
      () => null,
      (e) => e,
    );

    expect(err).toBeInstanceOf(SwapRevertsError);
    expect(err.code).toBe("SWAP_REVERTS");
    expect(err.message).toMatch(/execution reverted/);
  });

  it("skips when the sim reverts but the balance override did not apply", async () => {
    await expect(
      assertSwapExecutable(revertingSwapClient({ balance: WORD_ONE }), {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: AMOUNT_IN,
        result,
      }),
    ).resolves.toBeUndefined();
  });

  it("skips when the sim reverts but the allowance override did not apply", async () => {
    await expect(
      assertSwapExecutable(revertingSwapClient({ allowance: WORD_ONE }), {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: AMOUNT_IN,
        result,
      }),
    ).resolves.toBeUndefined();
  });

  it("skips when the node ignores state overrides", async () => {
    await expect(
      assertSwapExecutable(revertingSwapClient({ probe: "0x" }), {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: AMOUNT_IN,
        result,
      }),
    ).resolves.toBeUndefined();
  });

  it("skips (no throw) when every simulation call fails", async () => {
    const client = mockClient({
      call: async () => {
        throw new Error("STF");
      },
    });

    await expect(
      assertSwapExecutable(client, {
        account: RECIPIENT,
        tokenIn: TOKEN_A,
        amountIn: AMOUNT_IN,
        result,
      }),
    ).resolves.toBeUndefined();
  });

  it("OZ allowance slot matches known sDAI layout", () => {
    // owner 0xd6a2… spender Swapr router — slot 1 mapping (see on-chain SLOAD)
    const slot = erc20AllowanceSlot(
      "0xd6a2a456B48836f38ACE550C59c421CA24f1681A",
      "0xfFB643E73f280B97809A8b41f7232AB401a04ee1",
    );
    expect(slot).toBe(
      "0x33b3adb4a5673f68e82576e64286f524e166ebc668549687138b90c7acdd9543",
    );
    const bal = erc20BalanceSlot("0xd6a2a456B48836f38ACE550C59c421CA24f1681A");
    expect(bal).toBe(
      "0x347b3de84698c21cd517cbf53bb0cba9073a415c87ebea176822b883a4537d08",
    );
  });

  it("spend override also covers the WETH9 layout of WXDAI and Seer outcomes", () => {
    // Slots read on Gnosis: WXDAI.balanceOf(sDAI) and WXDAI.allowance(SDaiSwapRouter, sDAI).
    const ROUTER = "0x6037005a4aE6781758209A5E5CfF400C92630e4C";
    const slots = (owner: Address, spender: Address) =>
      erc20SpendOverride(GNOSIS_WXDAI, owner, spender, 5n).stateDiff!.map((d) => d.slot);
    expect(slots(SDAI, ROUTER)).toContain(
      "0x47a19d7457eadde1e11791ee9e59b4f24b02d358e262933dd2f335578382e239",
    );
    expect(slots(ROUTER, SDAI)).toContain(
      "0x01fe45e9ffbb76761f943daa65a225b86bf8e49c4e6cc1f8031ecb30908b3ba6",
    );
  });
});

describe("quote gas guard integration", () => {
  it("surfaces InsufficientLiquidityError from quote()", async () => {
    let calls = 0;
    const client = mockClient({
      buildBestSwap: async () => [bestQuote, TARGET, CALL_DATA, 1_990_000n, 0n],
      getBlock: async () => ({ gasLimit: 17_000_000n }),
      call: async (args: unknown) => {
        calls++;
        if ((args as { gas?: bigint }).gas !== undefined) {
          throw new Error("OOG");
        }
        return { data: "0x" };
      },
    });

    const lens = new Lens(client, 10);
    await expect(
      lens.quote({
        tokenIn: TOKEN_A,
        tokenOut: TOKEN_B,
        amount: 1_000_000n,
        recipient: RECIPIENT,
      }),
    ).rejects.toMatchObject({ code: "INSUFFICIENT_LIQUIDITY" });
    expect(calls).toBe(2);
  });

  it("simulates a quote without a recipient from a nonzero sender", async () => {
    // sDAI and other OpenZeppelin 5 tokens revert transfers from address(0).
    const senders: string[] = [];
    const client = mockClient({
      buildBestSwap: async () => [bestQuote, TARGET, CALL_DATA, 1_990_000n, 0n],
      call: async (args: unknown) => {
        const { account } = args as { account?: string };
        if (account !== undefined) senders.push(account);
        return { data: "0x" };
      },
    });

    const lens = new Lens(client, 100);
    const result = await lens.quote({
      tokenIn: SDAI,
      tokenOut: TOKEN_B,
      amount: 1_000_000n,
      recipient: zeroAddress,
    });

    expect(result.amountOut).toBe(2_000_000n);
    expect(senders.length).toBeGreaterThan(0);
    expect(senders).not.toContain(zeroAddress);
  });
});
