// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import "forge-std/Test.sol";
import {ILensQuoter} from "../src/ILensQuoter.sol";
import {IAlgebraSwapRouter, LensQuoter} from "../src/LensQuoter.sol";
import {MockAlgebraPool} from "./mocks/MockAlgebraPool.sol";
import {ChainConfig} from "../script/ChainConfig.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// @notice Gnosis LensQuoter tests with mocked Swapr quoter + etched Algebra pool.
contract LensQuoterGnosisTest is Test {
    LensQuoter quoter;
    address swaprRouter;

    uint256 DEADLINE;

    address constant USER = address(0xBEEF);
    address constant SWAPR_QUOTER = 0xcBaD9FDf0D2814659Eb26f600EFDeAF005Eda0F7;
    address constant POOL_DEPLOYER = 0xC1b576AC6Ec749d5Ace1787bF9Ec6340908ddB47;
    bytes32 constant POOL_INIT_CODE_HASH =
        0xbce37a54eab2fcd71913a0d40723e04238970e7fc1159bfd58ad5b79531697e7;

    address constant GNOSIS_USDC = 0xDDAfbb505ad214D7b80b1f830fcCc89B60fb7A83;
    address constant GNOSIS_WXDAI = 0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d;
    address constant GNOSIS_GNO = 0x9C58BAcC331c9aa871AFD802DB6379a98e80CEdb;
    address constant GNOSIS_SDAI = 0xaf204776c7245bF4147c2612BF6e5972Ee483701;

    uint256 constant USDC_IN = 100e6;
    uint256 constant XDAI_IN = 50 ether;

    function setUp() public {
        vm.createSelectFork(vm.rpcUrl("gnosis"));

        ChainConfig.Dex memory d = ChainConfig.gnosis();
        swaprRouter = d.swaprSwapRouter;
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

        _etchMockPool(GNOSIS_WXDAI, GNOSIS_USDC);
        _etchMockPool(GNOSIS_GNO, GNOSIS_WXDAI);
        _etchMockPool(GNOSIS_WXDAI, GNOSIS_SDAI);
        _etchMockPool(GNOSIS_GNO, GNOSIS_SDAI);
        _etchMockPool(GNOSIS_SDAI, GNOSIS_USDC);

        DEADLINE = block.timestamp + 20 minutes;

        vm.deal(USER, 100 ether);
        deal(GNOSIS_USDC, USER, 10_000e6);
        deal(GNOSIS_GNO, USER, 10_000e18);
        deal(GNOSIS_SDAI, USER, 10_000e18);

        vm.startPrank(USER);
        IERC20(GNOSIS_USDC).approve(swaprRouter, type(uint256).max);
        IERC20(GNOSIS_GNO).approve(swaprRouter, type(uint256).max);
        IERC20(GNOSIS_SDAI).approve(swaprRouter, type(uint256).max);
        vm.stopPrank();
    }

    function _poolAddress(address tokenA, address tokenB) internal pure returns (address) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            hex"ff", POOL_DEPLOYER, keccak256(abi.encode(token0, token1)), POOL_INIT_CODE_HASH
                        )
                    )
                )
            )
        );
    }

    function _etchMockPool(address tokenA, address tokenB) internal {
        address pool = _poolAddress(tokenA, tokenB);
        MockAlgebraPool impl = new MockAlgebraPool(tokenA, tokenB);
        vm.etch(pool, address(impl).code);
        deal(tokenA, pool, 1_000_000 ether);
        deal(tokenB, pool, 1_000_000 ether);
    }

    function _mockQuoteExactIn(address tokenIn, address tokenOut, uint256 amountIn, uint256 amountOut)
        internal
    {
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactInputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountIn,
                uint160(0)
            ),
            abi.encode(amountOut)
        );
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactInputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountIn,
                uint160(4295128740)
            ),
            abi.encode(amountOut)
        );
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactInputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountIn,
                uint160(1461446703485210103287273052203988822378723970341)
            ),
            abi.encode(amountOut)
        );
    }

    function _mockQuoteExactOut(address tokenIn, address tokenOut, uint256 amountOut, uint256 amountIn)
        internal
    {
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactOutputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountOut,
                uint160(0)
            ),
            abi.encode(amountIn)
        );
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactOutputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountOut,
                uint160(4295128740)
            ),
            abi.encode(amountIn)
        );
        vm.mockCall(
            SWAPR_QUOTER,
            abi.encodeWithSelector(
                bytes4(keccak256("quoteExactOutputSingle(address,address,uint256,uint160)")),
                tokenIn,
                tokenOut,
                amountOut,
                uint160(1461446703485210103287273052203988822378723970341)
            ),
            abi.encode(amountIn)
        );
    }

    function testGetQuotes_ExactIn_XDAItoUSDC() public {
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_USDC, XDAI_IN, 40e6);

        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            quoter.getQuotes(false, address(0), GNOSIS_USDC, XDAI_IN);

        assertGt(best.amountOut, 0, "best quote should have output");
        assertEq(best.amountIn, XDAI_IN, "best quote input should match");
        assertEq(quotes.length, 1, "should have 1 venue quote");
        assertTrue(best.source == ILensQuoter.AMM.SWAPR_V3, "source should be Swapr");
    }

    function testGetQuotes_ExactOut_USDCtoXDAI() public {
        _mockQuoteExactOut(GNOSIS_USDC, GNOSIS_WXDAI, 50e6, 55 ether);

        (ILensQuoter.Quote memory best,) = quoter.getQuotes(true, GNOSIS_USDC, address(0), 50e6);

        assertGt(best.amountIn, 0, "best quote should require input");
        assertEq(best.amountOut, 50e6, "best quote output should match target");
    }

    function testBuildBestSwap_ExactIn_USDCtoWXDAI() public {
        _mockQuoteExactIn(GNOSIS_USDC, GNOSIS_WXDAI, USDC_IN, 99e6);

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(USER, false, GNOSIS_USDC, GNOSIS_WXDAI, USDC_IN, 50, DEADLINE, 0, int24(0), address(0));

        assertGt(best.amountOut, 0, "quote should have output");
        assertGt(callData.length, 0, "callData should be non-empty");
        assertGt(amountLimit, 0, "amountLimit should be non-zero");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(target, swaprRouter, "target should be Swapr router");

        uint256 wxdaiBefore = IERC20(GNOSIS_WXDAI).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "router call should succeed");

        uint256 wxdaiDelta = IERC20(GNOSIS_WXDAI).balanceOf(USER) - wxdaiBefore;
        assertGt(wxdaiDelta, 0, "should receive WXDAI");
        assertGe(wxdaiDelta, amountLimit, "should receive at least amountLimit");
    }

    function testBuildBestSwap_ExactIn_XDAItoUSDC() public {
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_USDC, XDAI_IN, 40e6);

        (, address target, bytes memory callData,, uint256 msgValue) =
            quoter.buildBestSwap(USER, false, address(0), GNOSIS_USDC, XDAI_IN, 50, DEADLINE, 0, int24(0), address(0));

        assertEq(msgValue, XDAI_IN, "exactIn xDAI: msgValue should be swapAmount");
        assertEq(target, swaprRouter);

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(callData);
        assertTrue(ok, "router call should succeed");
        assertGt(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaETH_ExactIn_GNOtoUSDC() public {
        uint256 gnoIn = 50e18;
        _mockQuoteExactIn(GNOSIS_GNO, GNOSIS_WXDAI, gnoIn, 40 ether);
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_USDC, 40 ether, 35e6);

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER, false, GNOSIS_GNO, GNOSIS_USDC, gnoIn, 50, DEADLINE, 0, 0, address(0)
        );

        assertGt(a.amountOut, 0, "hop-1 should produce WXDAI");
        assertEq(a.amountOut, 40 ether, "hop-1 quote mid");
        assertGt(b.amountOut, 0, "hop-2 should produce USDC");
        assertEq(b.amountOut, 35e6, "hop-2 quoted with full mid");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(target, swaprRouter);

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "swap should succeed");

        assertGt(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaETH_ExactIn_XDAItoUSDC_SingleHop() public {
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_USDC, XDAI_IN, 40e6);

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaETH(
            USER, false, address(0), GNOSIS_USDC, XDAI_IN, 50, DEADLINE, 0, 0, address(0)
        );

        assertGt(a.amountOut, 0, "single-hop should quote");
        assertEq(b.amountOut, 0, "second leg should be empty");
        assertGt(data.length, 0, "single-hop returns calldata");
        assertEq(msgValue, XDAI_IN, "xDAI input requires msg.value");
        assertEq(target, swaprRouter);

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(data);
        assertTrue(ok, "swap should succeed");
        assertGt(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwap_NoRoute() public {
        address fakeToken = address(0xDEAD);

        vm.expectRevert(ILensQuoter.NoRoute.selector);
        quoter.buildBestSwap(USER, false, fakeToken, GNOSIS_USDC, 1e18, 50, DEADLINE, 0, int24(0), address(0));
    }

    function testBuildBestSwapViaToken_ExactIn_XDAItoUSDC_ViaSDAI() public {
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_SDAI, XDAI_IN, 48 ether);
        _mockQuoteExactIn(GNOSIS_SDAI, GNOSIS_USDC, 48 ether, 40e6);

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaToken(
            USER,
            false,
            address(0),
            GNOSIS_USDC,
            XDAI_IN,
            50,
            DEADLINE,
            0,
            0,
            address(0),
            GNOSIS_SDAI
        );

        assertEq(a.amountOut, 48 ether, "hop-1 should produce sDAI");
        assertEq(b.amountOut, 40e6, "hop-2 quoted with full mid");
        assertEq(msgValue, XDAI_IN, "native xDAI input requires msg.value");
        assertEq(target, swaprRouter);

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(data);
        assertTrue(ok, "path swap should succeed");
        assertGt(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaToken_ExactIn_GNOtoUSDC_ViaSDAI() public {
        uint256 gnoIn = 50e18;
        _mockQuoteExactIn(GNOSIS_GNO, GNOSIS_SDAI, gnoIn, 40 ether);
        _mockQuoteExactIn(GNOSIS_SDAI, GNOSIS_USDC, 40 ether, 35e6);

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            address target,
            bytes memory data,
            uint256 msgValue
        ) = quoter.buildBestSwapViaToken(
            USER,
            false,
            GNOSIS_GNO,
            GNOSIS_USDC,
            gnoIn,
            50,
            DEADLINE,
            0,
            0,
            address(0),
            GNOSIS_SDAI
        );

        assertEq(a.amountOut, 40 ether, "hop-1 should produce sDAI");
        assertEq(b.amountOut, 35e6, "hop-2 quoted with full mid");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(target, swaprRouter);

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(data);
        assertTrue(ok, "path swap should succeed");
        assertGt(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 0, "should receive USDC");
    }

    function testBuildBestSwapViaToken_SingleHop_WhenSideIsMid() public {
        _mockQuoteExactIn(GNOSIS_SDAI, GNOSIS_USDC, 10 ether, 9e6);

        (
            ILensQuoter.Quote memory a,
            ILensQuoter.Quote memory b,
            ,
            bytes memory data,
        ) = quoter.buildBestSwapViaToken(
            USER,
            false,
            GNOSIS_SDAI,
            GNOSIS_USDC,
            10 ether,
            50,
            DEADLINE,
            0,
            0,
            address(0),
            GNOSIS_SDAI
        );

        assertGt(a.amountOut, 0, "single-hop quote");
        assertEq(b.amountOut, 0, "no second leg");
        assertGt(data.length, 0, "single call when tokenIn == mid");
    }

    /// @dev Regresses sDAI→outcome ViaETH leak: hop1 sDAI→WXDAI exists, hop2 WXDAI→out
    ///      does not; must revert NoRoute instead of returning the mid (WXDAI) amount.
    function testBuildBestSwapViaETH_ExactIn_SDAItoToken_Hop2Missing_Reverts() public {
        address outcome = address(0xB0B);
        _mockQuoteExactIn(GNOSIS_SDAI, GNOSIS_WXDAI, 1 ether, 1.249 ether);

        vm.expectRevert(ILensQuoter.NoRoute.selector);
        quoter.buildBestSwapViaETH(
            USER, false, GNOSIS_SDAI, outcome, 1 ether, 50, DEADLINE, 0, 0, address(0)
        );
    }

    function testBuildBestSwap_ExactIn_SDAItoUSDC_DirectStillWorks() public {
        _mockQuoteExactIn(GNOSIS_SDAI, GNOSIS_USDC, 1 ether, 1.965e6);

        (ILensQuoter.Quote memory best, address target,,,) =
            quoter.buildBestSwap(USER, false, GNOSIS_SDAI, GNOSIS_USDC, 1 ether, 50, DEADLINE, 0, int24(0), address(0));

        assertEq(best.amountOut, 1.965e6, "direct sDAI hop amountOut");
        assertEq(target, swaprRouter);
    }

    function testQuoteSwapr_ExactIn() public {
        _mockQuoteExactIn(GNOSIS_WXDAI, GNOSIS_USDC, XDAI_IN, 40e6);

        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            quoter.getQuotes(false, address(0), GNOSIS_USDC, XDAI_IN);

        assertEq(quotes.length, 1, "Swapr-only deployment");
        assertTrue(best.source == ILensQuoter.AMM.SWAPR_V3, "source should be Swapr");
        assertEq(best.amountIn, XDAI_IN);
        assertGt(best.amountOut, 0, "Swapr quote should return output");
    }

    /// @dev Swapr's router keeps a `uint24 fee` field in ExactOutputSingleParams (a leftover
    /// from the Uniswap V3 fork) even though ExactInputSingleParams has none. Encoding the
    /// fee-less Algebra shape yields selector 0x61d4d5b3, which the router does not implement,
    /// so the call falls through to a bare revert with no data.
    function testBuildBestSwap_ExactOut_SelectorMatchesRouter() public {
        _mockQuoteExactOut(GNOSIS_SDAI, GNOSIS_USDC, 50e6, 50_505_051);

        (,, bytes memory callData,,) = quoter.buildBestSwap(
            USER, true, GNOSIS_SDAI, GNOSIS_USDC, 50e6, 50, DEADLINE, 0, int24(0), address(0)
        );

        assertEq(
            bytes4(callData),
            IAlgebraSwapRouter.exactOutputSingle.selector,
            "callData should target exactOutputSingle"
        );
        assertEq(bytes4(callData), bytes4(0xdb3e2198), "Swapr exactOutputSingle takes a uint24 fee");
    }

    function testBuildBestSwap_ExactOut_SDAItoUSDC() public {
        _mockQuoteExactOut(GNOSIS_SDAI, GNOSIS_USDC, 50e6, 50_505_051);

        (
            ILensQuoter.Quote memory best,
            address target,
            bytes memory callData,
            uint256 amountLimit,
            uint256 msgValue
        ) = quoter.buildBestSwap(
            USER, true, GNOSIS_SDAI, GNOSIS_USDC, 50e6, 50, DEADLINE, 0, int24(0), address(0)
        );

        assertEq(best.amountOut, 50e6, "quote output should match target");
        assertGt(best.amountIn, 0, "quote should require input");
        assertGt(callData.length, 0, "callData should be non-empty");
        assertGt(amountLimit, 0, "amountLimit should be non-zero");
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(target, swaprRouter, "target should be Swapr router");

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);
        uint256 sdaiBefore = IERC20(GNOSIS_SDAI).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "router call should succeed");

        assertEq(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 50e6, "should receive exact output");
        assertLe(sdaiBefore - IERC20(GNOSIS_SDAI).balanceOf(USER), amountLimit, "should spend at most amountLimit");
    }

    /// @dev exactOut with native input wraps the swap in multicall + refundNativeToken.
    function testBuildBestSwap_ExactOut_XDAItoUSDC_RefundsNative() public {
        _mockQuoteExactOut(GNOSIS_WXDAI, GNOSIS_USDC, 40e6, 40_404_041);

        (, address target, bytes memory callData, uint256 amountLimit, uint256 msgValue) = quoter
            .buildBestSwap(USER, true, address(0), GNOSIS_USDC, 40e6, 50, DEADLINE, 0, int24(0), address(0));

        assertEq(target, swaprRouter);
        assertEq(msgValue, amountLimit, "exactOut xDAI: msgValue should be amountLimit");
        assertEq(bytes4(callData), IAlgebraSwapRouter.multicall.selector, "should batch swap + refund");

        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);
        uint256 xdaiBefore = USER.balance;

        vm.prank(USER);
        (bool ok,) = target.call{value: msgValue}(callData);
        assertTrue(ok, "router call should succeed");

        assertEq(IERC20(GNOSIS_USDC).balanceOf(USER) - usdcBefore, 40e6, "should receive exact output");
        assertLe(xdaiBefore - USER.balance, amountLimit, "unused xDAI should be refunded");
    }

    /// @dev exactOut with native output wraps the swap in multicall + unwrapWNativeToken.
    function testBuildBestSwap_ExactOut_USDCtoXDAI_UnwrapsNative() public {
        _mockQuoteExactOut(GNOSIS_USDC, GNOSIS_WXDAI, 1e6, 1_010_102);

        (, address target, bytes memory callData, uint256 amountLimit, uint256 msgValue) = quoter
            .buildBestSwap(USER, true, GNOSIS_USDC, address(0), 1e6, 50, DEADLINE, 0, int24(0), address(0));

        assertEq(target, swaprRouter);
        assertEq(msgValue, 0, "ERC20 input: no msg.value");
        assertEq(bytes4(callData), IAlgebraSwapRouter.multicall.selector, "should batch swap + unwrap");

        uint256 xdaiBefore = USER.balance;
        uint256 usdcBefore = IERC20(GNOSIS_USDC).balanceOf(USER);

        vm.prank(USER);
        (bool ok,) = target.call(callData);
        assertTrue(ok, "router call should succeed");

        assertEq(USER.balance - xdaiBefore, 1e6, "should receive exact native output");
        assertLe(usdcBefore - IERC20(GNOSIS_USDC).balanceOf(USER), amountLimit, "should spend at most amountLimit");
    }
}
