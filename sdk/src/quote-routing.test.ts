import { describe, it, expect, vi } from "vitest";
import type { PublicClient } from "viem";
import { Lens, GNOSIS_sDAI, ETH, CHAINS } from "./client.js";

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

function mockClient(handlers: {
  viaEth?: () => Promise<unknown>;
  viaToken?: (args: unknown[]) => Promise<unknown>;
  buildBestSwap?: (args: unknown[]) => Promise<unknown>;
}): PublicClient {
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
      throw new Error(`unexpected ${functionName}`);
    },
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

describe("quote native / WXDAI ↔ ERC20 (Gnosis)", () => {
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

    const lens = new Lens(client, 100);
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

    const lens = new Lens(client, 100);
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

    const lens = new Lens(client, 100);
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

    const lens = new Lens(client, 100);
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
