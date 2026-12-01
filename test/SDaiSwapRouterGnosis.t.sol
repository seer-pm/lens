// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import "forge-std/Test.sol";
import {IAlgebraSwapRouter} from "../src/LensQuoter.sol";
import {SDaiSwapRouter} from "../src/SDaiSwapRouter.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ChainConfig} from "../script/ChainConfig.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

/// Stands in for Swapr when a pool runs out of liquidity mid-swap: Algebra then stops at the
/// price limit and takes only part of the input. Takes half.
contract HalfFillSwaprRouter {
    function exactInputSingle(IAlgebraSwapRouter.ExactInputSingleParams calldata p)
        external
        payable
        returns (uint256)
    {
        IERC20(p.tokenIn).transferFrom(msg.sender, address(this), p.amountIn / 2);
        return 1;
    }
}

interface ISDai {
    function previewDeposit(uint256) external view returns (uint256);
    function previewRedeem(uint256) external view returns (uint256);
}

/// @notice SDaiSwapRouter against real Gnosis state: the sDAI vault and Swapr pools, no mocks.
///         Pinned to a block where the Swapr WXDAI/sDAI pool is drained, so the route the
///         deployed LensQuoter builds for xDAI needs more gas than a block holds.
contract SDaiSwapRouterGnosisTest is Test {
    uint256 constant FORK_BLOCK = 49_563_854;

    address constant WXDAI = 0xe91D153E0b41518A2Ce8Dd3D7944Fa863463a97d;
    address constant SDAI = 0xaf204776c7245bF4147c2612BF6e5972Ee483701;
    // Outcome 0 ("The Fifteenth Year") of market 0x721D26f77e9d0Cc25B540af979C5e8e0A8f2B96a.
    address constant OUTCOME = 0x0e31121c83c1c5875276534D3cCDE1361e6c4C9C;

    address constant USER = address(0xBEEF);
    address constant OTHER = address(0xCAFE);
    address constant ATTACKER = address(0xBAD);

    SDaiSwapRouter router;
    address swapr;
    uint256 deadline;

    function setUp() public {
        vm.createSelectFork(vm.rpcUrl("gnosis"), FORK_BLOCK);
        swapr = ChainConfig.gnosis().swaprSwapRouter;
        router = new SDaiSwapRouter(WXDAI, SDAI, swapr);
        deadline = block.timestamp + 20 minutes;

        vm.deal(USER, 100 ether);
        deal(WXDAI, USER, 100 ether);
        deal(OUTCOME, USER, 100 ether);
        vm.startPrank(USER);
        IERC20(WXDAI).approve(address(router), type(uint256).max);
        IERC20(OUTCOME).approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    // ── Reference amounts, computed through Swapr directly and then rolled back ──

    /// Outcome bought by swapping `shares` sDAI on Swapr.
    function _swaprBuy(uint256 shares) internal returns (uint256 out) {
        uint256 snap = vm.snapshotState();
        deal(SDAI, OTHER, shares);
        vm.startPrank(OTHER);
        IERC20(SDAI).approve(swapr, shares);
        out = IAlgebraSwapRouter(swapr)
            .exactInputSingle(
                IAlgebraSwapRouter.ExactInputSingleParams(
                    SDAI, OUTCOME, OTHER, deadline, shares, 0, 0
                )
            );
        vm.stopPrank();
        vm.revertToState(snap);
    }

    /// sDAI received by selling `amount` outcome on Swapr.
    function _swaprSell(uint256 amount) internal returns (uint256 shares) {
        uint256 snap = vm.snapshotState();
        deal(OUTCOME, OTHER, amount);
        vm.startPrank(OTHER);
        IERC20(OUTCOME).approve(swapr, amount);
        shares = IAlgebraSwapRouter(swapr)
            .exactInputSingle(
                IAlgebraSwapRouter.ExactInputSingleParams(
                    OUTCOME, SDAI, OTHER, deadline, amount, 0, 0
                )
            );
        vm.stopPrank();
        vm.revertToState(snap);
    }

    function _assertRouterEmpty() internal view {
        assertEq(address(router).balance, 0, "router xDAI");
        assertEq(IERC20(WXDAI).balanceOf(address(router)), 0, "router WXDAI");
        assertEq(IERC20(SDAI).balanceOf(address(router)), 0, "router sDAI");
        assertEq(IERC20(OUTCOME).balanceOf(address(router)), 0, "router outcome");
        assertEq(IERC20(OUTCOME).allowance(address(router), swapr), 0, "outcome allowance");
    }

    // ── The bug and the fix ──

    /// The deployed LensQuoter routes xDAI -> outcome as one Swapr `exactInput` along
    /// WXDAI -> sDAI -> outcome (see `_buildTwoHopPath`). At this block that swap reverts under
    /// Lens's 90%-of-block gas cap. The vault route fits easily.
    function test_vaultRouteFixesXdaiBuy() public {
        uint256 amountIn = 1 ether;
        uint256 gasCap = block.gaslimit * 9000 / 10_000;

        bytes memory legacy = abi.encodeWithSelector(
            IAlgebraSwapRouter.exactInput.selector,
            IAlgebraSwapRouter.ExactInputParams({
                path: abi.encodePacked(WXDAI, SDAI, OUTCOME),
                recipient: USER,
                deadline: deadline,
                amountIn: amountIn,
                amountOutMinimum: 0
            })
        );
        vm.prank(USER);
        (bool ok,) = swapr.call{value: amountIn, gas: gasCap}(legacy);
        assertFalse(ok, "legacy route should not fit under the gas cap");

        uint256 expected = _swaprBuy(ISDai(SDAI).previewDeposit(amountIn));

        vm.prank(USER);
        uint256 gasBefore = gasleft();
        uint256 out = router.buyExactIn{value: amountIn}(
            address(0), amountIn, OUTCOME, expected, USER, deadline
        );
        uint256 gasUsed = gasBefore - gasleft();

        assertEq(out, expected);
        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether + expected);
        assertEq(USER.balance, 100 ether - amountIn);
        assertLt(gasUsed, 1_000_000);
        _assertRouterEmpty();
    }

    // ── Buys ──

    function test_buyExactIn_wxdai() public {
        uint256 amountIn = 2 ether;
        uint256 expected = _swaprBuy(ISDai(SDAI).previewDeposit(amountIn));

        vm.prank(USER);
        uint256 out = router.buyExactIn(WXDAI, amountIn, OUTCOME, expected, OTHER, deadline);

        assertEq(out, expected);
        assertEq(IERC20(OUTCOME).balanceOf(OTHER), expected);
        assertEq(IERC20(WXDAI).balanceOf(USER), 100 ether - amountIn);
        _assertRouterEmpty();
    }

    function test_buyExactOut_native_refundsCaller() public {
        uint256 amountOut = 10 ether;
        uint256 amountInMax = 1 ether;

        vm.prank(USER);
        uint256 amountIn = router.buyExactOut{value: amountInMax}(
            address(0), amountInMax, OUTCOME, amountOut, OTHER, deadline
        );

        assertEq(IERC20(OUTCOME).balanceOf(OTHER), amountOut, "recipient gets exact out");
        assertLt(amountIn, amountInMax);
        assertGt(amountIn, 0);
        assertEq(USER.balance, 100 ether - amountIn, "caller refunded the rest in xDAI");
        _assertRouterEmpty();
    }

    function test_buyExactOut_wxdai() public {
        uint256 amountOut = 10 ether;

        vm.prank(USER);
        uint256 amountIn = router.buyExactOut(WXDAI, 1 ether, OUTCOME, amountOut, USER, deadline);

        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether + amountOut);
        assertEq(IERC20(WXDAI).balanceOf(USER), 100 ether - amountIn);
        _assertRouterEmpty();
    }

    function test_buyExactOut_matchesExactInCost() public {
        // Buying exactly what 0.1 xDAI buys should cost about 0.1 xDAI (vault rounding only).
        uint256 spend = 0.1 ether;
        uint256 outFromSpend = _swaprBuy(ISDai(SDAI).previewDeposit(spend));

        vm.prank(USER);
        uint256 amountIn = router.buyExactOut(WXDAI, 1 ether, OUTCOME, outFromSpend, USER, deadline);

        assertApproxEqAbs(amountIn, spend, 1e6);
    }

    // ── Sells ──

    function test_sellExactIn_native() public {
        uint256 amountIn = 10 ether;
        uint256 expected = ISDai(SDAI).previewRedeem(_swaprSell(amountIn));

        vm.prank(USER);
        uint256 out = router.sellExactIn(OUTCOME, amountIn, address(0), expected, OTHER, deadline);

        assertEq(out, expected);
        assertEq(OTHER.balance, expected);
        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether - amountIn);
        _assertRouterEmpty();
    }

    function test_sellExactIn_wxdai() public {
        uint256 amountIn = 10 ether;
        uint256 expected = ISDai(SDAI).previewRedeem(_swaprSell(amountIn));

        vm.prank(USER);
        uint256 out = router.sellExactIn(OUTCOME, amountIn, WXDAI, expected, USER, deadline);

        assertEq(out, expected);
        assertEq(IERC20(WXDAI).balanceOf(USER), 100 ether + expected);
        _assertRouterEmpty();
    }

    function test_sellExactOut_native_refundsCaller() public {
        uint256 amountOut = 0.01 ether;
        uint256 amountInMax = 50 ether;

        vm.prank(USER);
        uint256 amountIn =
            router.sellExactOut(OUTCOME, amountInMax, address(0), amountOut, OTHER, deadline);

        assertGe(OTHER.balance, amountOut);
        assertLe(OTHER.balance, amountOut + 2, "only vault rounding above the exact amount");
        assertLt(amountIn, amountInMax);
        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether - amountIn, "unused outcome refunded");
        _assertRouterEmpty();
    }

    function test_sellExactOut_wxdai() public {
        uint256 amountOut = 0.01 ether;

        vm.prank(USER);
        uint256 amountIn = router.sellExactOut(OUTCOME, 50 ether, WXDAI, amountOut, OTHER, deadline);

        assertGe(IERC20(WXDAI).balanceOf(OTHER), amountOut);
        assertLe(IERC20(WXDAI).balanceOf(OTHER), amountOut + 2);
        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether - amountIn);
        _assertRouterEmpty();
    }

    /// When the Swapr router holds xDAI it pays a WXDAI input from that instead of pulling
    /// ours, and its reported input no longer matches what left the router. The sell must
    /// revert rather than strand the caller's WXDAI here.
    function test_sellExactOut_revertsWhenSwaprPaysWxdaiFromItsOwnXdai() public {
        vm.deal(swapr, 1 ether);
        vm.prank(USER);
        vm.expectRevert(SDaiSwapRouter.PartialFill.selector);
        router.sellExactOut(WXDAI, 1 ether, WXDAI, 1e9, USER, deadline);
    }

    // ── Slippage ──

    function test_buyExactIn_revertsBelowMinOut() public {
        uint256 amountIn = 1 ether;
        uint256 expected = _swaprBuy(ISDai(SDAI).previewDeposit(amountIn));

        vm.prank(USER);
        vm.expectRevert(SDaiSwapRouter.InsufficientOutput.selector);
        router.buyExactIn{value: amountIn}(
            address(0), amountIn, OUTCOME, expected + 1, USER, deadline
        );
    }

    function test_sellExactIn_revertsBelowMinOut() public {
        uint256 amountIn = 10 ether;
        uint256 expected = ISDai(SDAI).previewRedeem(_swaprSell(amountIn));

        vm.prank(USER);
        vm.expectRevert(SDaiSwapRouter.InsufficientOutput.selector);
        router.sellExactIn(OUTCOME, amountIn, address(0), expected + 1, USER, deadline);
    }

    /// Max-in caps what Swapr may pull: it can't take more sDAI than the deposit produced.
    function test_buyExactOut_revertsAboveMaxIn() public {
        vm.prank(USER);
        vm.expectRevert(bytes("STF"));
        router.buyExactOut{value: 1}(address(0), 1, OUTCOME, 10 ether, USER, deadline);
    }

    // ── Safety ──

    /// A user's standing approval to the router can't be spent by anyone else: every call
    /// pulls from msg.sender.
    function test_cannotSpendAnotherUsersApproval() public {
        vm.startPrank(ATTACKER);
        vm.expectRevert(SafeTransferLib.TransferFromFailed.selector);
        router.buyExactIn(WXDAI, 1 ether, OUTCOME, 0, ATTACKER, deadline);
        vm.expectRevert(SafeTransferLib.TransferFromFailed.selector);
        router.sellExactIn(OUTCOME, 1 ether, WXDAI, 0, ATTACKER, deadline);
        vm.stopPrank();

        assertEq(IERC20(WXDAI).balanceOf(USER), 100 ether);
        assertEq(IERC20(OUTCOME).balanceOf(USER), 100 ether);
    }

    /// An exact-in swap that keeps only part of its input must revert instead of leaving the
    /// rest in the router. (Driving a real pool to its price limit needs more gas than a block.)
    function test_exactIn_revertsOnPartialFill() public {
        vm.etch(swapr, address(new HalfFillSwaprRouter()).code);
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.PartialFill.selector);
        router.buyExactIn{value: 1 ether}(address(0), 1 ether, OUTCOME, 0, USER, deadline);
        vm.expectRevert(SDaiSwapRouter.PartialFill.selector);
        router.sellExactIn(OUTCOME, 1 ether, address(0), 0, USER, deadline);
        vm.stopPrank();
    }

    /// Buy slippage is checked on what the recipient's balance gains, so a token that taxes
    /// its transfer out of the pool can't pass on its gross amount.
    function test_buy_checksRecipientBalanceGain() public {
        uint256 held = IERC20(OUTCOME).balanceOf(OTHER);
        vm.mockCall(
            OUTCOME, abi.encodeWithSelector(IERC20.balanceOf.selector, OTHER), abi.encode(held)
        );
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.InsufficientOutput.selector);
        router.buyExactIn{value: 1 ether}(address(0), 1 ether, OUTCOME, 1, OTHER, deadline);
        vm.expectRevert(SDaiSwapRouter.InsufficientOutput.selector);
        router.buyExactOut{value: 1 ether}(address(0), 1 ether, OUTCOME, 10 ether, OTHER, deadline);
        vm.stopPrank();
    }

    /// A taxed pull into the router can't be topped up from tokens already sitting there.
    function test_sell_rejectsShortInputTransfer() public {
        deal(OUTCOME, address(router), 5 ether);
        vm.mockCall(
            OUTCOME,
            abi.encodeWithSelector(IERC20.balanceOf.selector, address(router)),
            abi.encode(5 ether)
        );
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.TransferMismatch.selector);
        router.sellExactIn(OUTCOME, 10 ether, address(0), 0, USER, deadline);
        vm.expectRevert(SDaiSwapRouter.TransferMismatch.selector);
        router.sellExactOut(OUTCOME, 10 ether, address(0), 0.01 ether, USER, deadline);
        vm.stopPrank();
    }

    function test_rejectsUnsafeRecipient() public {
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.InvalidRecipient.selector);
        router.sellExactIn(OUTCOME, 1 ether, address(0), 0, address(0), deadline);
        vm.expectRevert(SDaiSwapRouter.InvalidRecipient.selector);
        router.buyExactIn{value: 1 ether}(
            address(0), 1 ether, OUTCOME, 0, address(router), deadline
        );
        vm.expectRevert(SDaiSwapRouter.InvalidRecipient.selector);
        router.buyExactOut(WXDAI, 1 ether, OUTCOME, 1 ether, address(0), deadline);
        vm.expectRevert(SDaiSwapRouter.InvalidRecipient.selector);
        router.sellExactOut(OUTCOME, 1 ether, WXDAI, 0.01 ether, address(router), deadline);
        vm.stopPrank();
    }

    function test_rejectsWrongMsgValue() public {
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.InvalidMsgValue.selector);
        router.buyExactIn{value: 1 ether - 1}(address(0), 1 ether, OUTCOME, 0, USER, deadline);
        vm.expectRevert(SDaiSwapRouter.InvalidMsgValue.selector);
        router.buyExactIn{value: 1}(WXDAI, 1 ether, OUTCOME, 0, USER, deadline);
        vm.stopPrank();
    }

    function test_rejectsOtherCollateral() public {
        vm.startPrank(USER);
        vm.expectRevert(SDaiSwapRouter.InvalidCollateral.selector);
        router.buyExactIn(SDAI, 1 ether, OUTCOME, 0, USER, deadline);
        vm.expectRevert(SDaiSwapRouter.InvalidCollateral.selector);
        router.sellExactIn(OUTCOME, 1 ether, SDAI, 0, USER, deadline);
        vm.stopPrank();
    }

    function test_rejectsStrayXdai() public {
        vm.prank(USER);
        (bool ok,) = address(router).call{value: 1 ether}("");
        assertFalse(ok);
    }

    function test_revertsAfterDeadline() public {
        vm.warp(deadline + 1);
        vm.prank(USER);
        vm.expectRevert(bytes("Transaction too old"));
        router.buyExactIn{value: 1 ether}(address(0), 1 ether, OUTCOME, 0, USER, deadline);
    }
}
