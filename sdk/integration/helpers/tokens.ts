import {
  encodeFunctionData,
  getAddress,
  maxUint256,
  zeroAddress,
  type Address,
  type PublicClient,
  type TestClient,
  type WalletClient,
} from "viem";
import { ERC20_ABI } from "../setup/anvil.js";

export const ETH = zeroAddress;

export const OP_USDC = "0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85" as Address;
export const OP_WETH = "0x4200000000000000000000000000000000000006" as Address;
/** Optimism Seer collateral (sUSDS). */
export const OP_sUSDS = "0xb5B2dc7fd34C249F4be7fB1fCea07950784229e0" as Address;
/**
 * Seer outcome on Optimism (fee tier 100 pool vs sUSDS).
 * Market: "What will be the juror weight..." (chain 10).
 */
export const OP_OUTCOME = "0x5bcDfCa3F241791f3d6372385924178f59618238" as Address;
export const OP_OUTCOME_FEE = 100;

export const GNOSIS_WXDAI = "0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d" as Address;
export const GNOSIS_USDC = "0xDDAfbb505ad214D7b80b1f830fcCc89B60fb7A83" as Address;
export const GNOSIS_WETH = "0x6A023CCd1ff6F2045C3309768eAd9E68F978f6e1" as Address;
/** Gnosis Seer collateral (sDAI). */
export const GNOSIS_sDAI = "0xaf204776c7245bF4147c2612BF6e5972Ee483701" as Address;
/**
 * Seer YES outcome on Gnosis (Swapr pool vs sDAI).
 * Market: https://app.seer.pm/markets/100/0x5f97bf663a31053900924e83e1dd14711ef63a98
 * ("Will the EU membership negotiations question pass in Iceland’s 2026 referendum?")
 */
export const GNOSIS_OUTCOME = "0x98d07e713e5363aFeD9B3F53761654afcC4a81c7" as Address;

/** Base Seer collateral (sUSDS). */
export const BASE_sUSDS = "0x5875eEE11Cf8398102FdAd704C9E96607675467a" as Address;
/**
 * Seer outcome on Base (fee tier 100 pool vs sUSDS).
 * Top-liquidity Base market from Seer markets-search.
 */
export const BASE_OUTCOME = "0xfA83A72D0F02A35E144cacD72A2e835B886D1ab3" as Address;
export const BASE_OUTCOME_FEE = 100;

export const MIN_SQRT_RATIO_PLUS_ONE = 4295128740n;
export const MAX_SQRT_RATIO_MINUS_ONE =
  1461446703485210103287273052203988822378723970341n;

export function sqrtLimit(tokenIn: Address, tokenOut: Address): bigint {
  const a = getAddress(tokenIn).toLowerCase();
  const b = getAddress(tokenOut).toLowerCase();
  return a < b ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;
}

export async function balanceOf(
  client: PublicClient,
  token: Address,
  owner: Address,
): Promise<bigint> {
  if (token === zeroAddress) {
    return client.getBalance({ address: owner });
  }
  return client.readContract({
    address: token,
    abi: ERC20_ABI,
    functionName: "balanceOf",
    args: [owner],
  });
}

export async function fundNative(
  testClient: TestClient,
  to: Address,
  amount: bigint,
): Promise<void> {
  await testClient.setBalance({ address: to, value: amount });
}

export async function fundErc20FromHolder(
  publicClient: PublicClient,
  walletClient: WalletClient,
  testClient: TestClient,
  token: Address,
  holder: Address,
  to: Address,
  amount: bigint,
): Promise<void> {
  const bal = await balanceOf(publicClient, token, holder);
  if (bal < amount) {
    throw new Error(`Holder ${holder} has ${bal} of ${token}, need ${amount}`);
  }

  await testClient.impersonateAccount({ address: holder });
  await testClient.setBalance({ address: holder, value: 10n ** 18n });

  const data = encodeFunctionData({
    abi: ERC20_ABI,
    functionName: "transfer",
    args: [to, amount],
  });

  const hash = await walletClient.sendTransaction({
    account: holder,
    to: token,
    data,
    chain: walletClient.chain,
  });
  await publicClient.waitForTransactionReceipt({ hash });
  await testClient.stopImpersonatingAccount({ address: holder });
}

export async function approveMax(
  publicClient: PublicClient,
  walletClient: WalletClient,
  token: Address,
  spender: Address,
): Promise<void> {
  if (token === zeroAddress) return;
  const hash = await walletClient.writeContract({
    address: token,
    abi: ERC20_ABI,
    functionName: "approve",
    args: [spender, maxUint256],
    account: walletClient.account!,
    chain: walletClient.chain,
  });
  await publicClient.waitForTransactionReceipt({ hash });
}
