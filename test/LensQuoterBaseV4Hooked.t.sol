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

interface IV4Quoter {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct QuoteExactSingleParams {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 exactAmount;
        bytes hookData;
    }

    function quoteExactInputSingle(QuoteExactSingleParams memory params)
        external
        returns (uint256 amountOut, uint256 gasEstimate);

    function quoteExactOutputSingle(QuoteExactSingleParams memory params)
        external
        returns (uint256 amountIn, uint256 gasEstimate);
}

/// @notice Base fork: LimitOrderHook V4 pool (OUTCOME/sUSDS) via LensQuoter.
contract LensQuoterBaseV4HookedTest is Test {
    LensQuoter quoter;
    address v3Router;
    address v4Router;
    address v4Quoter;

    uint256 DEADLINE;
    address constant USER = address(0xBEEF);

    // Seer market with OpenZeppelin LimitOrderHook on Base.
    address constant OUTCOME = 0x332C8046BC3f07f21ae19c1E958492c587606b1B;
    address constant SUSDS = 0x5875eEE11Cf8398102FdAd704C9E96607675467a;
    address constant HOOK = 0x8D34ff3de81395859E14267f2678a3044344D040;
    uint24 constant HOOK_FEE = 3000;
    int24 constant HOOK_TICK_SPACING = 60;

    uint256 constant AMOUNT_IN = 0.1 ether;
    uint256 constant AMOUNT_OUT = 0.05 ether;

    function setUp() public {
        // Prefer env BASE_RPC_URL; avoid publicnode (archive-token 403 on storage reads).
        string memory rpc = vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org"));
        vm.createSelectFork(rpc);

        ChainConfig.Dex memory d = ChainConfig.base();
        v3Router = d.v3SwapRouter;
        v4Router = d.v4Router;
        v4Quoter = d.v4Quoter;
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

        deal(OUTCOME, USER, 10_000e18);
        deal(SUSDS, USER, 10_000e18);

        vm.startPrank(USER);
        IERC20(OUTCOME).approve(v3Router, type(uint256).max);
        IERC20(SUSDS).approve(v3Router, type(uint256).max);
        IERC20(OUTCOME).approve(v4Router, type(uint256).max);
        IERC20(SUSDS).approve(v4Router, type(uint256).max);
        vm.stopPrank();
    }

    function _officialQuote(address tokenIn, address tokenOut, uint256 amountIn)
        internal
        returns (uint256 amountOut)
    {
        (address c0, address c1) =
            OUTCOME < SUSDS ? (OUTCOME, SUSDS) : (SUSDS, OUTCOME);
        bool zeroForOne = tokenIn == c0;
        (amountOut,) = IV4Quoter(v4Quoter).quoteExactInputSingle(
            IV4Quoter.QuoteExactSingleParams({
                poolKey: IV4Quoter.PoolKey({
                    currency0: c0,
                    currency1: c1,
                    fee: HOOK_FEE,
                    tickSpacing: HOOK_TICK_SPACING,
                    hooks: HOOK
                }),
                zeroForOne: zeroForOne,
                exactAmount: uint128(amountIn),
                hookData: ""
            })
        );
    }

    function _officialQuoteExactOut(address tokenIn, address tokenOut, uint256 amountOut)
        internal
        returns (uint256 amountIn)
    {
        (address c0, address c1) =
            OUTCOME < SUSDS ? (OUTCOME, SUSDS) : (SUSDS, OUTCOME);
        bool zeroForOne = tokenIn == c0;
        (amountIn,) = IV4Quoter(v4Quoter).quoteExactOutputSingle(
            IV4Quoter.QuoteExactSingleParams({
                poolKey: IV4Quoter.PoolKey({
                    currency0: c0,
                    currency1: c1,
                    fee: HOOK_FEE,
                    tickSpacing: HOOK_TICK_SPACING,
                    hooks: HOOK
                }),
                zeroForOne: zeroForOne,
                exactAmount: uint128(amountOut),
                hookData: ""
            })
        );
    }

    function testViaETH_ExactIn_OUTCOMEtoSUSDS_Hooked() public {
        uint256 officialOut = _officialQuote(OUTCOME, SUSDS, AMOUNT_IN);
        assertGt(officialOut, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER,
            false,
            OUTCOME,
            SUSDS,
            AMOUNT_IN,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(a.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(a.amountIn, AMOUNT_IN);
        assertEq(a.amountOut, officialOut, "LensQuoter hooked quote == V4Quoter");
        assertEq(b.amountOut, 0, "direct hop: empty second leg");
        assertEq(target, v4Router);
        assertEq(msgValue, 0, "ERC20 in: no msg.value");
        assertGt(data.length, 0);

        uint256 beforeBal = IERC20(SUSDS).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "hooked swap should succeed");
        uint256 received = IERC20(SUSDS).balanceOf(USER) - beforeBal;
        assertGt(received, 0, "should receive sUSDS");
        // 50 bps slippage floor from builder
        uint256 minOut = officialOut - (officialOut * 50) / 10_000;
        assertGe(received, minOut, "received >= slippage limit");
    }

    function testViaETH_ExactIn_SUSDStoOUTCOME_Hooked() public {
        uint256 officialOut = _officialQuote(SUSDS, OUTCOME, AMOUNT_IN);
        assertGt(officialOut, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER,
            false,
            SUSDS,
            OUTCOME,
            AMOUNT_IN,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(a.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(a.amountOut, officialOut, "LensQuoter hooked quote == V4Quoter");
        assertEq(b.amountOut, 0, "direct hop: empty second leg");
        assertEq(target, v4Router);
        assertEq(msgValue, 0);

        uint256 beforeBal = IERC20(OUTCOME).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "hooked swap should succeed");
        uint256 received = IERC20(OUTCOME).balanceOf(USER) - beforeBal;
        assertGt(received, 0, "should receive OUTCOME");
        uint256 minOut = officialOut - (officialOut * 50) / 10_000;
        assertGe(received, minOut, "received >= slippage limit");
    }

    function testBuildBestSwap_ExactIn_OUTCOMEtoSUSDS_Hooked() public {
        uint256 officialOut = _officialQuote(OUTCOME, SUSDS, AMOUNT_IN);
        assertGt(officialOut, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(
            USER,
            false,
            OUTCOME,
            SUSDS,
            AMOUNT_IN,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(best.amountIn, AMOUNT_IN);
        assertEq(best.amountOut, officialOut, "LensQuoter hooked quote == V4Quoter");
        assertEq(target, v4Router);
        assertEq(msgValue, 0, "ERC20 in: no msg.value");
        assertGt(callData.length, 0);
        uint256 minOut = (officialOut * 9950) / 10_000;
        assertEq(amountLimit, minOut, "amountLimit matches 50 bps floor");

        uint256 beforeBal = IERC20(SUSDS).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "hooked swap should succeed");
        uint256 received = IERC20(SUSDS).balanceOf(USER) - beforeBal;
        assertGt(received, 0, "should receive sUSDS");
        assertGe(received, minOut, "received >= slippage limit");
    }

    function testBuildBestSwap_ExactIn_SUSDStoOUTCOME_Hooked() public {
        uint256 officialOut = _officialQuote(SUSDS, OUTCOME, AMOUNT_IN);
        assertGt(officialOut, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            ,
            uint256 msgValue
        ) = quoter.buildBestSwap(
            USER,
            false,
            SUSDS,
            OUTCOME,
            AMOUNT_IN,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(best.amountOut, officialOut, "LensQuoter hooked quote == V4Quoter");
        assertEq(target, v4Router);
        assertEq(msgValue, 0);

        uint256 beforeBal = IERC20(OUTCOME).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "hooked swap should succeed");
        uint256 received = IERC20(OUTCOME).balanceOf(USER) - beforeBal;
        assertGt(received, 0, "should receive OUTCOME");
        uint256 minOut = (officialOut * 9950) / 10_000;
        assertGe(received, minOut, "received >= slippage limit");
    }

    function testViaETH_ExactOut_OUTCOMEtoSUSDS_Hooked() public {
        uint256 officialIn = _officialQuoteExactOut(OUTCOME, SUSDS, AMOUNT_OUT);
        assertGt(officialIn, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER,
            true,
            OUTCOME,
            SUSDS,
            AMOUNT_OUT,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(a.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(a.amountOut, AMOUNT_OUT);
        assertEq(a.amountIn, officialIn, "LensQuoter hooked quote == V4Quoter");
        assertEq(b.amountOut, 0, "direct hop: empty second leg");
        assertEq(target, v4Router);
        assertEq(msgValue, 0, "ERC20 in: no msg.value");
        assertGt(data.length, 0);

        uint256 maxIn = (officialIn * 10_050 + 9_999) / 10_000;
        uint256 beforeOut = IERC20(SUSDS).balanceOf(USER);
        uint256 beforeIn = IERC20(OUTCOME).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "hooked exactOut swap should succeed");
        uint256 received = IERC20(SUSDS).balanceOf(USER) - beforeOut;
        uint256 spent = beforeIn - IERC20(OUTCOME).balanceOf(USER);
        assertEq(received, AMOUNT_OUT, "exactOut receives desired amount");
        assertLe(spent, maxIn, "spent <= maxIn slippage");
    }

    function testViaETH_ExactOut_SUSDStoOUTCOME_Hooked() public {
        uint256 officialIn = _officialQuoteExactOut(SUSDS, OUTCOME, AMOUNT_OUT);
        assertGt(officialIn, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER,
            true,
            SUSDS,
            OUTCOME,
            AMOUNT_OUT,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(a.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(a.amountOut, AMOUNT_OUT);
        assertEq(a.amountIn, officialIn, "LensQuoter hooked quote == V4Quoter");
        assertEq(b.amountOut, 0, "direct hop: empty second leg");
        assertEq(target, v4Router);
        assertEq(msgValue, 0);

        uint256 maxIn = (officialIn * 10_050 + 9_999) / 10_000;
        uint256 beforeOut = IERC20(OUTCOME).balanceOf(USER);
        uint256 beforeIn = IERC20(SUSDS).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "hooked exactOut swap should succeed");
        uint256 received = IERC20(OUTCOME).balanceOf(USER) - beforeOut;
        uint256 spent = beforeIn - IERC20(SUSDS).balanceOf(USER);
        assertEq(received, AMOUNT_OUT, "exactOut receives desired amount");
        assertLe(spent, maxIn, "spent <= maxIn slippage");
    }

    function testBuildBestSwap_ExactOut_OUTCOMEtoSUSDS_Hooked() public {
        uint256 officialIn = _officialQuoteExactOut(OUTCOME, SUSDS, AMOUNT_OUT);
        assertGt(officialIn, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(
            USER,
            true,
            OUTCOME,
            SUSDS,
            AMOUNT_OUT,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(best.amountOut, AMOUNT_OUT);
        assertEq(best.amountIn, officialIn, "LensQuoter hooked quote == V4Quoter");
        assertEq(target, v4Router);
        assertEq(msgValue, 0, "ERC20 in: no msg.value");
        assertGt(callData.length, 0);
        uint256 maxIn = (officialIn * 10_050 + 9_999) / 10_000;
        assertEq(amountLimit, maxIn, "amountLimit matches 50 bps ceiling");

        uint256 beforeOut = IERC20(SUSDS).balanceOf(USER);
        uint256 beforeIn = IERC20(OUTCOME).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "hooked exactOut swap should succeed");
        uint256 received = IERC20(SUSDS).balanceOf(USER) - beforeOut;
        uint256 spent = beforeIn - IERC20(OUTCOME).balanceOf(USER);
        assertEq(received, AMOUNT_OUT, "exactOut receives desired amount");
        assertLe(spent, maxIn, "spent <= maxIn slippage");
    }

    function testBuildBestSwap_ExactOut_SUSDStoOUTCOME_Hooked() public {
        uint256 officialIn = _officialQuoteExactOut(SUSDS, OUTCOME, AMOUNT_OUT);
        assertGt(officialIn, 0, "official V4Quoter should quote");

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(
            USER,
            true,
            SUSDS,
            OUTCOME,
            AMOUNT_OUT,
            50,
            DEADLINE,
            HOOK_FEE,
            HOOK_TICK_SPACING,
            HOOK
        );

        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4_HOOKED), "should pick hooked V4");
        assertEq(best.amountOut, AMOUNT_OUT);
        assertEq(best.amountIn, officialIn, "LensQuoter hooked quote == V4Quoter");
        assertEq(target, v4Router);
        assertEq(msgValue, 0);
        uint256 maxIn = (officialIn * 10_050 + 9_999) / 10_000;
        assertEq(amountLimit, maxIn, "amountLimit matches 50 bps ceiling");

        uint256 beforeOut = IERC20(OUTCOME).balanceOf(USER);
        uint256 beforeIn = IERC20(SUSDS).balanceOf(USER);
        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "hooked exactOut swap should succeed");
        uint256 received = IERC20(OUTCOME).balanceOf(USER) - beforeOut;
        uint256 spent = beforeIn - IERC20(SUSDS).balanceOf(USER);
        assertEq(received, AMOUNT_OUT, "exactOut receives desired amount");
        assertLe(spent, maxIn, "spent <= maxIn slippage");
    }
}
