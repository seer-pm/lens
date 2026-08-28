/**
 * Thrown when a route quotes successfully but the swap cannot execute within
 * the chain's block gas limit — typically a thin concentrated-liquidity pool
 * that would cross too many ticks for the requested size.
 */
export class InsufficientLiquidityError extends Error {
  readonly code = "INSUFFICIENT_LIQUIDITY" as const;

  constructor(
    message = "Swap too large for available liquidity (would exceed block gas limit). Try a smaller amount.",
  ) {
    super(message);
    this.name = "InsufficientLiquidityError";
  }
}

/**
 * Thrown when the pre-flight simulation shows the built calldata reverts, and the
 * state overrides that make it executable are confirmed to have applied — so the
 * revert is the router's, not an artifact of the simulation.
 *
 * Sending such a swap would waste gas and surface as an opaque wallet failure.
 */
export class SwapRevertsError extends Error {
  readonly code = "SWAP_REVERTS" as const;

  constructor(
    options?: { cause?: unknown; detail?: string },
    message = "Swap simulation reverted; the router rejected the built calldata.",
  ) {
    super(options?.detail ? `${message} (${options.detail})` : message, {
      cause: options?.cause,
    });
    this.name = "SwapRevertsError";
  }
}
