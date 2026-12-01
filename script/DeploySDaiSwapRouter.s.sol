// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {Script, console2} from "forge-std/Script.sol";
import {ChainConfig} from "./ChainConfig.sol";
import {SDaiSwapRouter} from "../src/SDaiSwapRouter.sol";

interface IAllowance {
    function allowance(address owner, address spender) external view returns (uint256);
}

/// @notice Deploy SDaiSwapRouter on Gnosis.
///
///   forge script script/DeploySDaiSwapRouter.s.sol:DeploySDaiSwapRouter --rpc-url gnosis --account seer-deployer --broadcast -vvvv --verify
///
/// After broadcast, set `GNOSIS_SDAI_SWAP_ROUTER` in sdk/src/index.ts and rebuild the SDK.
contract DeploySDaiSwapRouter is Script {
    address constant SDAI = 0xaf204776c7245bF4147c2612BF6e5972Ee483701;

    function run() external returns (SDaiSwapRouter router) {
        require(block.chainid == 100, "SDaiSwapRouter is Gnosis only");
        ChainConfig.Dex memory d = ChainConfig.gnosis();
        // The constructor checks sDAI's asset but not the router's code.
        require(d.swaprSwapRouter.code.length != 0, "Swapr router has no code");

        vm.startBroadcast();
        router = new SDaiSwapRouter(d.wnative, SDAI, d.swaprSwapRouter);
        vm.stopBroadcast();

        // The constructor doesn't check its approvals' return values; check what they left.
        require(
            IAllowance(d.wnative).allowance(address(router), SDAI) == type(uint256).max,
            "WXDAI -> sDAI allowance"
        );
        require(
            IAllowance(SDAI).allowance(address(router), d.swaprSwapRouter) == type(uint256).max,
            "sDAI -> Swapr allowance"
        );

        console2.log("SDaiSwapRouter:", address(router));
        console2.log("WXDAI:         ", router.WXDAI());
        console2.log("sDAI:          ", router.SDAI());
        console2.log("SWAPR_ROUTER:  ", router.SWAPR_ROUTER());
    }
}
