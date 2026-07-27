// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @dev Per-chain dependency addresses for unified LensQuoter deploys.
library ChainConfig {
    struct Dex {
        address wnative;
        address v3Factory;
        address v3Quoter;
        address v3SwapRouter;
        address v4PoolManager;
        address v4Quoter;
        address v4Router;
        address swaprPoolDeployer;
        address swaprQuoter;
        address swaprSwapRouter;
    }

    address constant ZERO = address(0);

    // Vanity V4 Router used on Uniswap deployments that expose it.
    address constant V4_ROUTER = 0x00000000000044a361Ae3cAc094c9D1b14Eece97;

    // SwapRouter02 — same address on Mainnet / Optimism (and several other L2s).
    address constant V3_SWAP_ROUTER_02 = 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45;

    // SwapRouter02 on Base (different deployment).
    address constant V3_SWAP_ROUTER_02_BASE = 0x2626664c2603336E57B271c5C0b26F421741e481;

    // Swapr Algebra SwapRouter on Gnosis.
    address constant SWAPR_SWAP_ROUTER = 0xfFB643E73f280B97809A8b41f7232AB401a04ee1;

    function mainnet() internal pure returns (Dex memory d) {
        d = Dex({
            wnative: 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
            v3Factory: 0x1F98431c8aD98523631AE4a59f267346ea31F984,
            v3Quoter: 0x61fFE014bA17989E743c5F6cB21bF9697530B21e,
            v3SwapRouter: V3_SWAP_ROUTER_02,
            v4PoolManager: 0x000000000004444c5dc75cB358380D2e3dE08A90,
            v4Quoter: 0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203,
            v4Router: V4_ROUTER,
            swaprPoolDeployer: ZERO,
            swaprQuoter: ZERO,
            swaprSwapRouter: ZERO
        });
    }

    function optimism() internal pure returns (Dex memory d) {
        d = Dex({
            wnative: 0x4200000000000000000000000000000000000006,
            v3Factory: 0x1F98431c8aD98523631AE4a59f267346ea31F984,
            v3Quoter: 0x61fFE014bA17989E743c5F6cB21bF9697530B21e,
            v3SwapRouter: V3_SWAP_ROUTER_02,
            v4PoolManager: 0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3,
            v4Quoter: 0x1f3131A13296FB91C90870043742C3CDBFF1A8d7,
            v4Router: V4_ROUTER,
            swaprPoolDeployer: ZERO,
            swaprQuoter: ZERO,
            swaprSwapRouter: ZERO
        });
    }

    function base() internal pure returns (Dex memory d) {
        d = Dex({
            wnative: 0x4200000000000000000000000000000000000006,
            v3Factory: 0x33128a8fC17869897dcE68Ed026d694621f6FDfD,
            v3Quoter: 0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a,
            v3SwapRouter: V3_SWAP_ROUTER_02_BASE,
            v4PoolManager: 0x498581fF718922c3f8e6A244956aF099B2652b2b,
            v4Quoter: 0x0d5e0F971ED27FBfF6c2837bf31316121532048D,
            v4Router: V4_ROUTER,
            swaprPoolDeployer: ZERO,
            swaprQuoter: ZERO,
            swaprSwapRouter: ZERO
        });
    }

    function gnosis() internal pure returns (Dex memory d) {
        d = Dex({
            wnative: 0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d,
            v3Factory: ZERO,
            v3Quoter: ZERO,
            v3SwapRouter: ZERO,
            v4PoolManager: ZERO,
            v4Quoter: ZERO,
            v4Router: ZERO,
            swaprPoolDeployer: 0xC1b576AC6Ec749d5Ace1787bF9Ec6340908ddB47,
            swaprQuoter: 0xcBaD9FDf0D2814659Eb26f600EFDeAF005Eda0F7,
            swaprSwapRouter: SWAPR_SWAP_ROUTER
        });
    }
}
