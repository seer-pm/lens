import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import path from "node:path";
import {
  createPublicClient,
  createTestClient,
  createWalletClient,
  http,
  parseAbi,
  type Address,
  type PublicClient,
  type TestClient,
  type WalletClient,
  type Chain,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { base, gnosis, optimism } from "viem/chains";

/** Anvil default account #0 */
export const ANVIL_PK =
  "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80" as const;
export const ANVIL_ADDRESS = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266" as const;

export const RPC = {
  op: process.env.OP_RPC_URL ?? "https://mainnet.optimism.io",
  opFallbacks: [
    "https://optimism.drpc.org",
    "https://1rpc.io/op",
    "https://optimism.llamarpc.com",
  ],
  gnosis: process.env.GNOSIS_RPC_URL ?? "https://rpc.gnosischain.com",
  gnosisFallbacks: [] as string[],
  base: process.env.BASE_RPC_URL ?? "https://mainnet.base.org",
  baseFallbacks: [
    "https://base.drpc.org",
    "https://1rpc.io/base",
    "https://base.llamarpc.com",
  ],
} as const;

export const DEX = {
  optimism: {
    wnative: "0x4200000000000000000000000000000000000006" as Address,
    v3Factory: "0x1F98431c8aD98523631AE4a59f267346ea31F984" as Address,
    v3Quoter: "0x61fFE014bA17989E743c5F6cB21bF9697530B21e" as Address,
    v3SwapRouter: "0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45" as Address,
    v4PoolManager: "0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3" as Address,
    v4Quoter: "0x1f3131A13296FB91C90870043742C3CDBFF1A8d7" as Address,
    v4Router: "0x00000000000044a361Ae3cAc094c9D1b14Eece97" as Address,
    swaprPoolDeployer: "0x0000000000000000000000000000000000000000" as Address,
    swaprQuoter: "0x0000000000000000000000000000000000000000" as Address,
    swaprSwapRouter: "0x0000000000000000000000000000000000000000" as Address,
  },
  base: {
    wnative: "0x4200000000000000000000000000000000000006" as Address,
    v3Factory: "0x33128a8fC17869897dcE68Ed026d694621f6FDfD" as Address,
    v3Quoter: "0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a" as Address,
    v3SwapRouter: "0x2626664c2603336E57B271c5C0b26F421741e481" as Address,
    v4PoolManager: "0x498581fF718922c3f8e6A244956aF099B2652b2b" as Address,
    v4Quoter: "0x0d5e0F971ED27FBfF6c2837bf31316121532048D" as Address,
    v4Router: "0x00000000000044a361Ae3cAc094c9D1b14Eece97" as Address,
    swaprPoolDeployer: "0x0000000000000000000000000000000000000000" as Address,
    swaprQuoter: "0x0000000000000000000000000000000000000000" as Address,
    swaprSwapRouter: "0x0000000000000000000000000000000000000000" as Address,
  },
  gnosis: {
    wnative: "0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d" as Address,
    v3Factory: "0x0000000000000000000000000000000000000000" as Address,
    v3Quoter: "0x0000000000000000000000000000000000000000" as Address,
    v3SwapRouter: "0x0000000000000000000000000000000000000000" as Address,
    v4PoolManager: "0x0000000000000000000000000000000000000000" as Address,
    v4Quoter: "0x0000000000000000000000000000000000000000" as Address,
    v4Router: "0x0000000000000000000000000000000000000000" as Address,
    swaprPoolDeployer: "0xC1b576AC6Ec749d5Ace1787bF9Ec6340908ddB47" as Address,
    swaprQuoter: "0xcBaD9FDf0D2814659Eb26f600EFDeAF005Eda0F7" as Address,
    swaprSwapRouter: "0xfFB643E73f280B97809A8b41f7232AB401a04ee1" as Address,
  },
} as const;

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");

export type ForkKind = "op" | "gnosis" | "base";

const FORK_META: Record<
  ForkKind,
  { chain: Chain; dex: (typeof DEX)[keyof typeof DEX]; primary: string; fallbacks: readonly string[] }
> = {
  op: { chain: optimism, dex: DEX.optimism, primary: RPC.op, fallbacks: RPC.opFallbacks },
  gnosis: { chain: gnosis, dex: DEX.gnosis, primary: RPC.gnosis, fallbacks: RPC.gnosisFallbacks },
  base: { chain: base, dex: DEX.base, primary: RPC.base, fallbacks: RPC.baseFallbacks },
};

export interface ForkContext {
  kind: ForkKind;
  rpcUrl: string;
  chainId: number;
  publicClient: PublicClient;
  walletClient: WalletClient;
  testClient: TestClient;
  lensQuoter: Address;
  /** Primary venue router for this fork (V3 on OP/Base, Swapr on Gnosis). */
  swapRouter: Address;
  stop: () => Promise<void>;
}

function freePort(): number {
  return 18_000 + Math.floor(Math.random() * 1000);
}

async function waitForRpc(url: string, timeoutMs = 60_000): Promise<void> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const res = await fetch(url, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
      });
      if (res.ok) return;
    } catch {
      // retry
    }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`Anvil did not become ready at ${url}`);
}

async function startAnvil(forkUrl: string, chainId: number): Promise<{
  proc: ChildProcessWithoutNullStreams;
  rpcUrl: string;
  stop: () => Promise<void>;
}> {
  const port = freePort();
  const rpcUrl = `http://127.0.0.1:${port}`;
  const proc = spawn(
    "anvil",
    [
      "--fork-url",
      forkUrl,
      "--port",
      String(port),
      "--chain-id",
      String(chainId),
      "--gas-limit",
      "300000000",
      "--silent",
    ],
    { stdio: ["ignore", "pipe", "pipe"] },
  );

  const stop = async () => {
    if (proc.killed) return;
    proc.kill("SIGTERM");
    await new Promise<void>((resolve) => {
      proc.once("exit", () => resolve());
      setTimeout(() => {
        if (!proc.killed) proc.kill("SIGKILL");
        resolve();
      }, 2000);
    });
  };

  const rl = createInterface({ input: proc.stderr });
  const errors: string[] = [];
  rl.on("line", (line) => errors.push(line));

  try {
    await waitForRpc(rpcUrl);
  } catch (e) {
    await stop();
    throw new Error(
      `Failed to start anvil: ${e instanceof Error ? e.message : e}\n${errors.join("\n")}`,
    );
  }

  return { proc, rpcUrl, stop };
}

async function startAnvilWithFallbacks(
  kind: ForkKind,
): Promise<{ rpcUrl: string; stop: () => Promise<void> }> {
  const meta = FORK_META[kind];
  const urls = [meta.primary, ...meta.fallbacks];
  let lastError: unknown;
  for (const forkUrl of urls) {
    try {
      return await startAnvil(forkUrl, meta.chain.id);
    } catch (e) {
      lastError = e;
      console.warn(`[anvil] fork failed for ${forkUrl}: ${e instanceof Error ? e.message : e}`);
    }
  }
  throw lastError instanceof Error ? lastError : new Error(String(lastError));
}

function runForgeCreate(
  contractPath: string,
  rpcUrl: string,
  constructorArgs: string[],
): Promise<Address> {
  return new Promise((resolve, reject) => {
    const args = [
      "create",
      contractPath,
      "--rpc-url",
      rpcUrl,
      "--private-key",
      ANVIL_PK,
      "--broadcast",
      "--json",
      "--constructor-args",
      ...constructorArgs,
    ];
    const proc = spawn("forge", args, { cwd: REPO_ROOT, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    proc.stdout.on("data", (d) => {
      stdout += d.toString();
    });
    proc.stderr.on("data", (d) => {
      stderr += d.toString();
    });
    proc.on("exit", (code) => {
      if (code !== 0) {
        reject(new Error(`forge create ${contractPath} failed (${code}): ${stderr || stdout}`));
        return;
      }
      const jsonStart = stdout.indexOf("{");
      if (jsonStart < 0) {
        reject(new Error(`forge create: no JSON in output: ${stdout}`));
        return;
      }
      try {
        const parsed = JSON.parse(stdout.slice(jsonStart)) as { deployedTo?: string };
        if (!parsed.deployedTo) {
          reject(new Error(`forge create: missing deployedTo: ${stdout}`));
          return;
        }
        resolve(parsed.deployedTo as Address);
      } catch (e) {
        reject(new Error(`forge create: bad JSON: ${stdout}\n${e}`));
      }
    });
  });
}

async function deployLensQuoter(
  rpcUrl: string,
  dex: (typeof DEX)[keyof typeof DEX],
): Promise<Address> {
  return runForgeCreate("src/LensQuoter.sol:LensQuoter", rpcUrl, [
    dex.wnative,
    dex.v3Factory,
    dex.v3Quoter,
    dex.v3SwapRouter,
    dex.v4PoolManager,
    dex.v4Quoter,
    dex.v4Router,
    dex.swaprPoolDeployer,
    dex.swaprQuoter,
    dex.swaprSwapRouter,
  ]);
}

export async function startFork(kind: ForkKind): Promise<ForkContext> {
  const meta = FORK_META[kind];
  const { chain, dex } = meta;

  const { rpcUrl, stop } = await startAnvilWithFallbacks(kind);
  const lensQuoter = await deployLensQuoter(rpcUrl, dex);

  const account = privateKeyToAccount(ANVIL_PK);
  const transport = http(rpcUrl, { timeout: 180_000, retryCount: 1 });

  const publicClient = createPublicClient({ chain, transport });
  const walletClient = createWalletClient({ chain, transport, account });
  const testClient = createTestClient({ chain, transport, mode: "anvil" });

  const swapRouter = (
    kind === "gnosis" ? dex.swaprSwapRouter : dex.v3SwapRouter
  ) as Address;

  return {
    kind,
    rpcUrl,
    chainId: chain.id,
    publicClient: publicClient as PublicClient,
    walletClient: walletClient as WalletClient,
    testClient: testClient as TestClient,
    lensQuoter,
    swapRouter,
    stop,
  };
}

export const LENS_QUOTER_ABI = parseAbi([
  "function getQuotes(bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount) returns ((uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) best, (uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut)[] quotes)",
  "function buildBestSwap(address to, bool exactOut, address tokenIn, address tokenOut, uint256 swapAmount, uint256 slippageBps, uint256 deadline, uint24 hookPoolFee, int24 hookTickSpacing, address hookAddress) returns ((uint8 source, uint256 feeBps, uint256 amountIn, uint256 amountOut) best, address target, bytes callData, uint256 amountLimit, uint256 msgValue)",
]);

export const ERC20_ABI = parseAbi([
  "function balanceOf(address) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function transfer(address to, uint256 amount) returns (bool)",
  "function decimals() view returns (uint8)",
]);
