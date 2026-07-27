// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {Script, console2} from "forge-std/Script.sol";
import {ChainConfig} from "./ChainConfig.sol";
import {LensQuoter} from "../src/LensQuoter.sol";

/// @notice Deploy unified LensQuoter for the current chainid.
///
/// Examples:
///   forge script script/Deploy.s.sol:Deploy --rpc-url ethereum --account seer-deployer --broadcast -vvvv --verify
///   forge script script/Deploy.s.sol:Deploy --rpc-url op --account seer-deployer --broadcast -vvvv --verify
///   forge script script/Deploy.s.sol:Deploy --rpc-url base --account seer-deployer --broadcast -vvvv --verify
///   forge script script/Deploy.s.sol:Deploy --rpc-url gnosis --account seer-deployer --broadcast -vvvv --verify
contract Deploy is Script {
    function run() external {
        ChainConfig.Dex memory d = _config();

        vm.startBroadcast();

        address quoter = address(
            new LensQuoter(
                d.wnative,
                d.v3Factory,
                d.v3Quoter,
                d.v3SwapRouter,
                d.v4PoolManager,
                d.v4Quoter,
                d.v4Router,
                d.swaprPoolDeployer,
                d.swaprQuoter,
                d.swaprSwapRouter
            )
        );

        vm.stopBroadcast();

        console2.log("=== Unified deployment ===");
        console2.log("chainId:     ", block.chainid);
        console2.log("LensQuoter:     ", quoter);
        console2.log("WNATIVE:     ", d.wnative);
        console2.log("V3_FACTORY:  ", d.v3Factory);
        console2.log("V3_QUOTER:   ", d.v3Quoter);
        console2.log("V3_ROUTER:   ", d.v3SwapRouter);
        console2.log("V4_PM:       ", d.v4PoolManager);
        console2.log("V4_QUOTER:   ", d.v4Quoter);
        console2.log("V4_ROUTER:   ", d.v4Router);
        console2.log("SWAPR_DEP:   ", d.swaprPoolDeployer);
        console2.log("SWAPR_QUOTER:", d.swaprQuoter);
        console2.log("SWAPR_ROUTER:", d.swaprSwapRouter);
    }

    function _config() internal view returns (ChainConfig.Dex memory) {
        uint256 id = block.chainid;
        if (id == 1) return ChainConfig.mainnet();
        if (id == 10) return ChainConfig.optimism();
        if (id == 8453) return ChainConfig.base();
        if (id == 100) return ChainConfig.gnosis();
        revert("unsupported chain");
    }
}
