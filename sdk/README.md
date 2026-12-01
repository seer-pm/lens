# @seer-pm/lens

TypeScript SDK for **trading Seer market tokens** — outcome ERC20s vs Seer collateral — on Ethereum, Optimism, Gnosis, and Base. Wraps the on-chain LensQuoter to pick the best route on Seer’s venues (UniV3, UniV4 with/without hooks, Swapr) and returns ready-to-send calldata for **official** DEX routers.

Typical trades: **collateral ↔ outcome** (`sDAI` / `sUSDS` ↔ outcome). On Gnosis, **native (xDAI) or WXDAI ↔ outcome** routes via `sDAI`.

## Install

```bash
npm install @seer-pm/lens
```

## Quick Start

Outcome addresses come from [Seer markets](https://app.seer.pm). Collateral is chain-specific (`sDAI` on Gnosis, `sUSDS` on Optimism/Base).

```typescript
import { Lens, ETH, GNOSIS_sDAI } from "@seer-pm/lens/client";
import { createPublicClient, http, parseEther } from "viem";
import { gnosis } from "viem/chains";

const publicClient = createPublicClient({ chain: gnosis, transport: http() });
const lens = new Lens(publicClient, 100);

// Collateral → outcome (single-hop on Swapr)
const q = await lens.quote({
  tokenIn: GNOSIS_sDAI,
  tokenOut: outcomeToken, // from a Seer market
  amount: parseEther("10"),
  recipient: account.address,
  slippageBps: 100,
});
// q.amountOut — show to user / check before send
// Approve the venue router (q.target) for tokenIn first if needed.
await walletClient.sendTransaction({
  to: q.target,
  data: q.data,
  value: q.msgValue,
});
```

Same pattern on Optimism (`10`) or Base (`8453`) with that chain’s collateral (`sUSDS`) and Uni V3/V4 venues.

### Native / WXDAI → outcome (Gnosis)

On Gnosis, **native (xDAI) or WXDAI ↔ ERC20** uses `ViaToken(sDAI)` directly — typically a two-hop `WXDAI ↔ sDAI ↔ outcome` on Swapr (single-hop when sDAI is already an endpoint). Pure ERC20 ↔ ERC20 (e.g. sDAI → outcome) uses `buildBestSwap` only. Pass `intermediate` only to force a different mid. Two-hop routes use same-venue path encoding on the official Swapr router; `slippageBps` applies once to the final minOut/maxIn.

```typescript
import { Lens, ETH } from "@seer-pm/lens/client";

const quote = await lens.quote({
  tokenIn: ETH, // xDAI
  tokenOut: outcomeToken,
  amount: parseEther("1"),
  recipient: account.address,
});
// quote.isTwoHop === true  → WXDAI → sDAI → outcome
```

Requires a LensQuoter that exposes `buildBestSwapViaToken`.

Native/WXDAI ↔ outcome trades (anything but ↔ sDAI) go through the `SDaiSwapRouter` (`GNOSIS_SDAI_SWAP_ROUTER`, 0x6037005a4aE6781758209A5E5CfF400C92630e4C) instead: xDAI/WXDAI ↔ sDAI through the sDAI vault, sDAI ↔ outcome on Swapr, in one call to `quote.target`. Exact-out trades pull the slippage-padded maximum up front and refund the rest, so approve `target` for that maximum (`limit(true, amountIn, slippageBps)`), not for `amountIn`. A quote with `recipient` set to the zero address is a preview: it is not simulated, and its calldata reverts, so quote again with the real recipient before sending.

### Constants Only

```typescript
import { CHAINS, LENS_QUOTER_ABI, AMM, ETH, GNOSIS_sDAI } from "@seer-pm/lens";

CHAINS[10].v3SwapRouter; // Optimism SwapRouter02
CHAINS[10].lensQuoter;
```

## API

### `Lens` class

Exported from `@seer-pm/lens/client`.

#### `constructor(client, chainId)`

- **client**: a viem `PublicClient`
- **chainId**: `1` | `10` | `100` | `8453`

#### `quote(params): Promise<QuoteResult>`

Builds official-router calldata for Seer trade shapes:

- **collateral ↔ outcome** (ERC20 ↔ ERC20) → direct `buildBestSwap` (optional V4 hooked candidate)
- **native / wrapped-native ↔ outcome** → on Gnosis, `ViaToken(sDAI)` directly; elsewhere `buildBestSwapViaETH`
- **`intermediate` set** → two-hop (or one-hop) via that mid (`buildBestSwapViaToken`)

Pass `exactOut: true` for exact-out quotes (`amount` = desired output; `result.amountIn` = required input). Optional `hookPoolFee` / `hookTickSpacing` / `hookAddress` enable a V4 hooked-pool candidate on exactIn or exactOut (including ERC20↔ERC20).

```typescript
const result = await lens.quote({
  tokenIn: ETH, // xDAI on Gnosis
  tokenOut: outcomeToken,
  amount: parseEther("1"),
  recipient: "0x...",
  slippageBps: 50,
});

result.amountIn;
result.amountOut;
result.target; // official DEX router
result.data;
result.msgValue;
result.isTwoHop;
result.sourceA;

await walletClient.sendTransaction({
  to: result.target,
  data: result.data,
  value: result.msgValue,
});
```

### Errors

After building calldata, `quote` simulates the swap with a gas cap of **90% of `block.gasLimit`** (using ERC20 allowance/balance state overrides so a prior `approve` is not required).

If the AMM quotes successfully but the swap would exceed that cap — typical of a very thin concentrated-liquidity pool — it throws **`InsufficientLiquidityError`** (`code: "INSUFFICIENT_LIQUIDITY"`). Try a smaller `amount`.

```typescript
import { Lens, InsufficientLiquidityError } from "@seer-pm/lens/client";

try {
  const q = await lens.quote({ /* ... */ });
} catch (e) {
  if (e instanceof InsufficientLiquidityError) {
    // Pool too thin for this size — reduce amount and retry
  }
  throw e;
}
```

## Supported venues

Venues match Seer’s liquidity per chain: Swapr on Gnosis; Uniswap V3/V4 on Ethereum, Optimism, and Base.

| Chain | UniV3 | UniV4 | UniV4 hooked | Swapr |
|---|---|---|---|---|
| Ethereum / Base / Optimism | yes | yes | via hook args | no |
| Gnosis | no | no | no | yes |

## Exports

| Import | Contents |
|---|---|
| `@seer-pm/lens` | Constants, ABIs, types, `CHAINS`, `ETH`, `GNOSIS_sDAI`, `InsufficientLiquidityError` |
| `@seer-pm/lens/client` | `Lens` + re-exports (peer: viem ^2) |

## Contracts

`CHAINS.lensQuoter` points at the deployed quoter. After a new deploy, update `sdk/src/index.ts` and rebuild.

```bash
forge script script/Deploy.s.sol:Deploy --rpc-url ethereum --broadcast
forge script script/Deploy.s.sol:Deploy --rpc-url op --broadcast
forge script script/Deploy.s.sol:Deploy --rpc-url base --broadcast
forge script script/Deploy.s.sol:Deploy --rpc-url gnosis --broadcast
```
