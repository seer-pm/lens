/** Assert two amounts are identical (exact parity). */
export function assertExact(actual: bigint, expected: bigint, label: string): void {
  if (actual !== expected) {
    throw new Error(`${label}: expected ${expected}, got ${actual} (delta ${actual - expected})`);
  }
}

/** Soft equality allowing 1 wei (for rare quoter rounding paths). Prefer assertExact. */
export function assertAlmostExact(actual: bigint, expected: bigint, label: string): void {
  const delta = actual > expected ? actual - expected : expected - actual;
  if (delta > 1n) {
    throw new Error(`${label}: expected ~${expected}, got ${actual} (delta ${delta})`);
  }
}
