// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @dev Minimal Algebra pool mock for fork tests (avoids heavy Swapr simulation on Gnosis RPC).
contract MockAlgebraPool {
    address public immutable token0;
    address public immutable token1;

    uint160 public price = 79224405063635334485017108837393750;
    uint128 public liquidity = 1e24;

    constructor(address tA, address tB) {
        (token0, token1) = tA < tB ? (tA, tB) : (tB, tA);
    }

    function globalState()
        external
        view
        returns (
            uint160,
            int24,
            uint16,
            uint16,
            uint8,
            uint8,
            bool
        )
    {
        return (price, 0, 1000, 0, 0, 0, true);
    }

    function swap(
        address recipient,
        bool zeroToOne,
        int256 amountRequired,
        uint160,
        bytes calldata data
    ) external returns (int256 amount0, int256 amount1) {
        uint256 absAmt = amountRequired >= 0 ? uint256(amountRequired) : uint256(-amountRequired);
        uint256 outAmt = (absAmt * 99) / 100;

        if (amountRequired > 0) {
            if (zeroToOne) {
                amount0 = amountRequired;
                amount1 = -int256(outAmt);
            } else {
                amount1 = amountRequired;
                amount0 = -int256(outAmt);
            }
        } else {
            if (zeroToOne) {
                amount1 = amountRequired;
                amount0 = int256((absAmt * 100) / 99 + 1);
            } else {
                amount0 = amountRequired;
                amount1 = int256((absAmt * 100) / 99 + 1);
            }
        }

        address outToken = zeroToOne ? token1 : token0;
        uint256 sendOut = uint256(-(zeroToOne ? amount1 : amount0));
        if (sendOut > 0) {
            require(IERC20Minimal(outToken).transfer(recipient, sendOut), "OUT");
        }

        IAlgebraSwapCallback(msg.sender).algebraSwapCallback(amount0, amount1, data);
    }
}

interface IAlgebraSwapCallback {
    function algebraSwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external;
}

interface IERC20Minimal {
    function transfer(address to, uint256 amount) external returns (bool);
}
