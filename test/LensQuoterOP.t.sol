// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import "forge-std/Test.sol";
import {ILensQuoter} from "../src/ILensQuoter.sol";
import {LensQuoter} from "../src/LensQuoter.sol";
import {ChainConfig} from "../script/ChainConfig.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// @notice Fork tests for unified LensQuoter on Optimism (V3 + V4).
contract LensQuoterOPTest is Test {
    LensQuoter quoter;
    address v3Router;
    address v4Router;

    uint256 DEADLINE;
    address constant USER = address(0xBEEF);

    address constant OP_USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    address constant OP_WETH = 0x4200000000000000000000000000000000000006;
    address constant OP_LINK = 0x4200000000000000000000000000000000000042;

    uint256 constant USDC_IN = 100e6;
    uint256 constant ETH_IN = 0.05 ether;

    function setUp() public {
        vm.createSelectFork(vm.rpcUrl("op"));

        ChainConfig.Dex memory d = ChainConfig.optimism();
        v3Router = d.v3SwapRouter;
        v4Router = d.v4Router;
        quoter = new LensQuoter(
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
        );

        DEADLINE = block.timestamp + 20 minutes;

        vm.deal(USER, 10 ether);
        deal(OP_USDC, USER, 10_000e6);
        deal(OP_LINK, USER, 10_000e18);

        vm.startPrank(USER);
        IERC20(OP_USDC).approve(v3Router, type(uint256).max);
        IERC20(OP_LINK).approve(v3Router, type(uint256).max);
        IERC20(OP_USDC).approve(v4Router, type(uint256).max);
        IERC20(OP_LINK).approve(v4Router, type(uint256).max);
        vm.stopPrank();
    }

    function testGetQuotes_ExactIn_ETHtoUSDC() public {
        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            quoter.getQuotes(false, address(0), OP_USDC, ETH_IN);

        assertGt(best.amountOut, 0, "best quote should have output");
        assertEq(best.amountIn, ETH_IN, "best quote input should match");
        assertEq(quotes.length, 8, "should have 8 venue quotes (4 V3 + 4 V4)");
    }

    function testGetQuotes_ExactOut_USDCtoETH() public {
        (ILensQuoter.Quote memory best,) = quoter.getQuotes(true, OP_USDC, address(0), 50e6);

        assertGt(best.amountIn, 0, "best quote should require input");
        assertEq(best.amountOut, 50e6, "best quote output should match target");
    }

    function testBuildBestSwap_ExactIn_USDCtoWETH() public {
        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(USER, false, OP_USDC, OP_WETH, USDC_IN, 50, DEADLINE, 0, int24(0), address(0));

        assertGt(best.amountOut, 0, "quote should have output");
        assertGt(callData.length, 0, "callData should be non-empty");
        assertGt(amountLimit, 0, "amountLimit should be non-zero");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertTrue(target == v3Router || target == v4Router, "target should be a Uni router");

        uint256 wethBefore = IERC20(OP_WETH).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "router call should succeed");

        uint256 wethDelta = IERC20(OP_WETH).balanceOf(USER) - wethBefore;
        assertGt(wethDelta, 0, "should receive WETH");
        assertGe(wethDelta, amountLimit, "should receive at least amountLimit");
    }

    function testBuildBestSwap_ExactIn_ETHtoUSDC() public {
        (, address target, bytes memory callData,, uint256 msgValue) =
            quoter.buildBestSwap(USER, false, address(0), OP_USDC, ETH_IN, 50, DEADLINE, 0, int24(0), address(0));

        assertEq(msgValue, ETH_IN, "exactIn ETH: msgValue should be swapAmount");

        uint256 usdcBefore = IERC20(OP_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(callData);
        assertTrue(ok, "router call should succeed");
        assertGt(IERC20(OP_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaETH_ExactIn_LINKtoUSDC() public {
        uint256 linkIn = 50e18;

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER, false, OP_LINK, OP_USDC, linkIn, 50, DEADLINE, 0, 0, address(0)
        );

        assertGt(a.amountOut, 0, "hop-1 should produce WETH");
        assertGt(b.amountOut, 0, "hop-2 should produce USDC");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(uint8(a.source), uint8(b.source), "two-hop must be same venue");

        uint256 usdcBefore = IERC20(OP_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "path swap should succeed");

        assertGt(IERC20(OP_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaETH_ExactIn_ETHtoUSDC_SingleHop() public {
        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER, false, address(0), OP_USDC, ETH_IN, 50, DEADLINE, 0, 0, address(0)
        );

        assertGt(a.amountOut, 0, "single-hop should quote");
        assertEq(b.amountOut, 0, "second leg should be empty");
        assertGt(data.length, 0, "single-hop returns calldata");
        assertEq(msgValue, ETH_IN, "ETH input requires msg.value");

        uint256 usdcBefore = IERC20(OP_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(data);
        assertTrue(ok, "swap should succeed");
        assertGt(IERC20(OP_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwap_NoRoute() public {
        address fakeToken = address(0xDEAD);

        vm.expectRevert(ILensQuoter.NoRoute.selector);
        quoter.buildBestSwap(USER, false, fakeToken, OP_USDC, 1e18, 50, DEADLINE, 0, int24(0), address(0));
    }

    function testQuoteV3_ExactIn() public {
        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            quoter.getQuotes(false, address(0), OP_USDC, ETH_IN);

        bool foundV3Fee500;
        for (uint256 i; i != quotes.length; ++i) {
            if (
                quotes[i].source == ILensQuoter.AMM.UNI_V3 && quotes[i].feeBps == 5
                    && quotes[i].amountOut > 0
            ) {
                foundV3Fee500 = true;
                assertEq(quotes[i].amountIn, ETH_IN);
            }
        }
        assertTrue(foundV3Fee500, "V3 fee 500 quote should return output");
        assertGt(best.amountOut, 0, "best quote should return output");
    }
}
