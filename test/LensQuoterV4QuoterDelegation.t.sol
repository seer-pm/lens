// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import "forge-std/Test.sol";
import {LensQuoter} from "../src/LensQuoter.sol";
import {ILensQuoter} from "../src/ILensQuoter.sol";

/// @dev Minimal V4Quoter stand-in etched over the injected V4_QUOTER address.
contract MockV4Quoter {
    uint256 public amountOutExactIn;
    uint256 public amountInExactOut;
    bool public fail;

    function set(uint256 amountOutExactIn_, uint256 amountInExactOut_, bool fail_) external {
        amountOutExactIn = amountOutExactIn_;
        amountInExactOut = amountInExactOut_;
        fail = fail_;
    }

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

    function quoteExactInputSingle(QuoteExactSingleParams memory)
        external
        view
        returns (uint256 amountOut, uint256 gasEstimate)
    {
        if (fail) revert("quote failed");
        return (amountOutExactIn, 0);
    }

    function quoteExactOutputSingle(QuoteExactSingleParams memory)
        external
        view
        returns (uint256 amountIn, uint256 gasEstimate)
    {
        if (fail) revert("quote failed");
        return (amountInExactOut, 0);
    }
}

/// @notice LensQuoter's internal quoteV4 delegates to the official V4Quoter; verify
///         forwarding and graceful (0,0) on failure / unset quoter via getQuotes.
contract LensQuoterV4QuoterDelegationTest is Test {
    address constant V4_QUOTER = 0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203;
    address constant WNATIVE = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    address constant TOKEN0 = address(0x1000);
    address constant TOKEN1 = address(0x2000);

    LensQuoter quoter;

    function setUp() public {
        MockV4Quoter mock = new MockV4Quoter();
        vm.etch(V4_QUOTER, address(mock).code);
        MockV4Quoter(V4_QUOTER).set(123e15, 456e15, false);

        quoter = new LensQuoter(
            WNATIVE,
            address(0), // v3Factory
            address(0), // v3Quoter
            address(0), // v3SwapRouter
            address(0), // v4PoolManager
            V4_QUOTER,
            address(0), // v4Router
            address(0), // swaprPoolDeployer
            address(0), // swaprQuoter
            address(0) // swaprSwapRouter
        );
    }

    function testQuoteV4_ExactIn_ForwardsQuoterResult() public {
        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            quoter.getQuotes(false, TOKEN0, TOKEN1, 1e15);

        assertEq(quotes.length, 4, "four V4 fee tiers");
        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4));
        assertEq(best.amountIn, 1e15);
        assertEq(best.amountOut, 123e15);
    }

    function testQuoteV4_ExactOut_ForwardsQuoterResult() public {
        (ILensQuoter.Quote memory best,) = quoter.getQuotes(true, TOKEN0, TOKEN1, 1e15);

        assertEq(uint8(best.source), uint8(ILensQuoter.AMM.UNI_V4));
        assertEq(best.amountIn, 456e15);
        assertEq(best.amountOut, 1e15);
    }

    function testQuoteV4_QuoterRevert_ReturnsZero() public {
        MockV4Quoter(V4_QUOTER).set(0, 0, true);

        (ILensQuoter.Quote memory best,) = quoter.getQuotes(false, TOKEN0, TOKEN1, 1e15);

        assertEq(best.amountIn, 0);
        assertEq(best.amountOut, 0);
    }

    function testQuoteV4_UnsetQuoter_ReturnsZero() public {
        LensQuoter noV4 = new LensQuoter(
            WNATIVE,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );

        (ILensQuoter.Quote memory best, ILensQuoter.Quote[] memory quotes) =
            noV4.getQuotes(false, TOKEN0, TOKEN1, 1e15);

        assertEq(quotes.length, 0);
        assertEq(best.amountIn, 0);
        assertEq(best.amountOut, 0);
    }
}
