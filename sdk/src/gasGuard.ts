// Post-quote gas executability check (block gas limit / thin pools)

import {
  encodeAbiParameters,
  isAddressEqual,
  keccak256,
  maxUint256,
  numberToHex,
  zeroAddress,
  type Address,
  type Hex,
  type PublicClient,
  type StateOverride,
} from "viem";
import { InsufficientLiquidityError, SwapRevertsError } from "./errors.js";
import type { QuoteResult } from "./index.js";

/** Fraction of block.gasLimit the swap is allowed to consume (90%). */
export const GAS_LIMIT_BPS = 9000n;

/**
 * `[balanceOf, allowance]` mapping slots of the ERC20 layouts the guard overrides:
 * - `[0, 1]` OpenZeppelin ERC20 (sDAI, sUSDS).
 * - `[3, 4]` WETH9 (WXDAI) and Seer's wrapped outcome tokens, which keep name, symbol
 *   and decimals in slots 0–2.
 * Writing both is harmless in a simulation: the unused slots are never read.
 */
export const ERC20_LAYOUTS = [[0n, 1n], [3n, 4n]] as const;

export function erc20BalanceSlot(owner: Address, mappingSlot = 0n): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "uint256" }],
      [owner, mappingSlot],
    ),
  );
}

export function erc20AllowanceSlot(owner: Address, spender: Address, mappingSlot = 1n): Hex {
  const inner = keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "uint256" }],
      [owner, mappingSlot],
    ),
  );
  return keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "bytes32" }],
      [spender, inner],
    ),
  );
}

/** stateDiff so `owner` can pay `spender` at least `amount` without a prior approve. */
export function erc20SpendOverride(
  token: Address,
  owner: Address,
  spender: Address,
  amount: bigint,
): StateOverride[number] {
  const bal = numberToHex(amount > 0n ? amount : 1n, { size: 32 });
  const max = numberToHex(maxUint256, { size: 32 });
  return {
    address: token,
    stateDiff: ERC20_LAYOUTS.flatMap(([balanceSlot, allowanceSlot]) => [
      { slot: erc20BalanceSlot(owner, balanceSlot), value: bal },
      { slot: erc20AllowanceSlot(owner, spender, allowanceSlot), value: max },
    ]),
  };
}

function isNative(token: string): boolean {
  return isAddressEqual(token as Address, zeroAddress);
}

/**
 * Builds state overrides so the router sim does not depend on a prior approve.
 * Native `tokenIn` only needs a funded account for `msg.value` + gas.
 */
export function buildSwapStateOverride(params: {
  account: Address;
  tokenIn: string;
  amountIn: bigint;
  target: Address;
  msgValue: bigint;
}): StateOverride {
  const { account, tokenIn, amountIn, target, msgValue } = params;
  const overrides: StateOverride = [
    {
      address: account,
      balance: msgValue + 10n ** 18n,
    },
  ];
  if (!isNative(tokenIn)) {
    overrides.push(
      erc20SpendOverride(tokenIn as Address, account, target, amountIn),
    );
  }
  return overrides;
}

function maxGasForBlock(gasLimit: bigint): bigint {
  return (gasLimit * GAS_LIMIT_BPS) / 10000n;
}

/** Scratch address for the override-support probe; holds no real code on any chain. */
const PROBE_ADDRESS = "0x0000000000000000000000000000000000f0f0f0" as const;
/** Runtime that returns uint256(1): PUSH1 01, PUSH1 00, MSTORE, PUSH1 20, PUSH1 00, RETURN. */
const PROBE_CODE = "0x600160005260206000f3" as const;
const ONE_WORD = numberToHex(1n, { size: 32 });

const BALANCE_OF_SELECTOR = "0x70a08231";
const ALLOWANCE_SELECTOR = "0xdd62ed3e";

function encodeAddressArgs(...args: Address[]): Hex {
  return encodeAbiParameters(
    args.map(() => ({ type: "address" }) as const),
    args,
  );
}

/** `true` when the node applied our `code` override — i.e. it honours state overrides at all. */
async function nodeAppliesStateOverrides(client: PublicClient): Promise<boolean> {
  try {
    const res = await client.call({
      to: PROBE_ADDRESS,
      data: "0x",
      stateOverride: [{ address: PROBE_ADDRESS, code: PROBE_CODE }],
    });
    return res.data === ONE_WORD;
  } catch {
    return false;
  }
}

async function readWord(
  client: PublicClient,
  to: Address,
  data: Hex,
  stateOverride: StateOverride,
): Promise<Hex | undefined> {
  try {
    const res = await client.call({ to, data, stateOverride });
    return res.data;
  } catch {
    return undefined;
  }
}

/**
 * Confirms the overrides that make the swap payable actually took effect.
 *
 * `erc20SpendOverride` guesses the storage layout (see `ERC20_LAYOUTS`). For a token
 * that lays its storage out differently the
 * injected balance/allowance never lands, and the swap then reverts for reasons that
 * have nothing to do with the router — so we must not blame the calldata.
 */
async function swapOverridesApplied(params: {
  client: PublicClient;
  account: Address;
  tokenIn: string;
  amountIn: bigint;
  target: Address;
  stateOverride: StateOverride;
}): Promise<boolean> {
  const { client, account, tokenIn, amountIn, target, stateOverride } = params;

  if (!(await nodeAppliesStateOverrides(client))) return false;
  if (isNative(tokenIn)) return true; // only the plain `balance` override is involved

  const token = tokenIn as Address;
  const expectedBalance = numberToHex(amountIn > 0n ? amountIn : 1n, { size: 32 });

  const balance = await readWord(
    client,
    token,
    `${BALANCE_OF_SELECTOR}${encodeAddressArgs(account).slice(2)}`,
    stateOverride,
  );
  if (balance !== expectedBalance) return false;

  const allowance = await readWord(
    client,
    token,
    `${ALLOWANCE_SELECTOR}${encodeAddressArgs(account, target).slice(2)}`,
    stateOverride,
  );
  return allowance === numberToHex(maxUint256, { size: 32 });
}

function revertDetail(error: unknown): string | undefined {
  if (!(error instanceof Error)) return undefined;
  const short = (error as { shortMessage?: string }).shortMessage;
  return (short ?? error.message).split("\n")[0]?.trim() || undefined;
}

/**
 * After LensQuoter builds calldata, verify the swap fits in a block.
 *
 * 1. `eth_call` with ERC20 allowance/balance overrides (no prior approve needed).
 * 2. If that succeeds, repeat with `gas = 90% of block.gasLimit`.
 * 3. Unlimited OK + capped fail → {@link InsufficientLiquidityError}.
 * 4. If the unlimited sim reverts, re-check that the overrides applied. If they
 *    did, the router really rejects the calldata → {@link SwapRevertsError}. If
 *    they did not (non-standard token storage, RPC without state overrides), skip
 *    quietly — never false-positive as liquidity.
 */
export async function assertSwapExecutable(
  client: PublicClient,
  params: {
    account: Address;
    tokenIn: string;
    amountIn: bigint;
    result: QuoteResult;
  },
): Promise<void> {
  const { account, tokenIn, amountIn, result } = params;
  const target = result.target as Address;
  const data = result.data as Hex;

  let block: { gasLimit: bigint };
  try {
    block = await client.getBlock({ blockTag: "latest" });
  } catch {
    return;
  }
  const maxGas = maxGasForBlock(block.gasLimit);
  if (maxGas === 0n) return;

  const stateOverride = buildSwapStateOverride({
    account,
    tokenIn,
    amountIn,
    target,
    msgValue: result.msgValue,
  });

  const base = {
    account,
    to: target,
    data,
    value: result.msgValue,
    stateOverride,
  } as const;

  try {
    await client.call(base);
  } catch (e) {
    const applied = await swapOverridesApplied({
      client,
      account,
      tokenIn,
      amountIn,
      target,
      stateOverride,
    });
    if (!applied) return;
    throw new SwapRevertsError({ cause: e, detail: revertDetail(e) });
  }

  try {
    await client.call({ ...base, gas: maxGas });
  } catch {
    throw new InsufficientLiquidityError();
  }

  try {
    const gas = await client.estimateGas(base);
    if (gas > maxGas) throw new InsufficientLiquidityError();
  } catch (e) {
    if (e instanceof InsufficientLiquidityError) throw e;
  }
}
