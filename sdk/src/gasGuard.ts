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
import { InsufficientLiquidityError } from "./errors.js";
import type { QuoteResult } from "./index.js";

/** Fraction of block.gasLimit the swap is allowed to consume (90%). */
export const GAS_LIMIT_BPS = 9000n;

/**
 * OpenZeppelin ERC20 layout: `balanceOf` at mapping slot 0, `allowance` at 1.
 * Covers sDAI and most Seer collateral / outcome tokens.
 */
export function erc20BalanceSlot(owner: Address): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "uint256" }],
      [owner, 0n],
    ),
  );
}

export function erc20AllowanceSlot(owner: Address, spender: Address): Hex {
  const inner = keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "uint256" }],
      [owner, 1n],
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
  const bal = amount > 0n ? amount : 1n;
  return {
    address: token,
    stateDiff: [
      { slot: erc20BalanceSlot(owner), value: numberToHex(bal, { size: 32 }) },
      {
        slot: erc20AllowanceSlot(owner, spender),
        value: numberToHex(maxUint256, { size: 32 }),
      },
    ],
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

/**
 * After LensQuoter builds calldata, verify the swap fits in a block.
 *
 * 1. `eth_call` with ERC20 allowance/balance overrides (no prior approve needed).
 * 2. If that succeeds, repeat with `gas = 90% of block.gasLimit`.
 * 3. Unlimited OK + capped fail → {@link InsufficientLiquidityError}.
 * 4. If the unlimited sim fails (non-standard token storage, flaky RPC), skip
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
  } catch {
    return;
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
