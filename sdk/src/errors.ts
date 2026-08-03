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
