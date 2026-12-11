// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SharesMintHandler} from "src/components/issuance/deposit-handlers/SharesMintHandler.sol";
import {SharesBurnHandler} from "src/components/issuance/redeem-handlers/SharesBurnHandler.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title MintBurnAdminHandler
/// @notice The admin mints and burns shares in batches through the mint handler and the burn handler, so supply moves
/// outside the queues through the real components
/// @dev Recipients and holders are actors and decoys only: burns never take shares from the redeem queue's escrow (the
/// redeem queue's share balance stays in step with its pending requests, QUE-2), and no hook is set on either
/// component.
contract MintBurnAdminHandler is HandlerBase {
    string internal constant ACTION_MINT = "mintHandler mint";
    string internal constant ACTION_BURN = "burnHandler burn";

    /// @dev Largest number of inputs in one batch. 3 is enough for a batch to hold several inputs, and now and then
    /// the same actor or decoy twice, while each call stays cheap.
    uint256 internal constant MAX_BATCH_INPUTS = 3;

    SharesMintHandler internal immutable mintHandler;
    SharesBurnHandler internal immutable burnHandler;
    address internal immutable admin;

    constructor(
        InvariantGhosts _ghosts,
        Shares _shares,
        IERC20 _asset,
        SharesMintHandler _mintHandler,
        SharesBurnHandler _burnHandler,
        address _admin
    ) HandlerBase(_ghosts, _shares, _asset) {
        mintHandler = _mintHandler;
        burnHandler = _burnHandler;
        admin = _admin;

        _registerAction(ACTION_MINT);
        _registerAction(ACTION_BURN);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice The admin mints shares through the mint handler in one batch of 1 to 3 inputs, each to an actor or
    /// decoy and for 1 wei of a share to 1M shares
    function mint(uint256 _seed, uint256 _count, uint256 _amountSeed) external {
        _startAction(ACTION_MINT);

        SharesMintHandler.MintInput[] memory inputs = new SharesMintHandler.MintInput[](__boundCount(_count));
        uint256 totalMinted;
        for (uint256 i; i < inputs.length; i++) {
            uint256 sharesAmount = _bound(__inputSeed(_amountSeed, i), 1, MAX_MINT_SHARES);
            inputs[i] =
                SharesMintHandler.MintInput({to: _actorOrDecoy(__inputSeed(_seed, i)), sharesAmount: sharesAmount});
            totalMinted += sharesAmount;
        }

        _prank(admin);
        mintHandler.mint(inputs);

        ghosts.recordMint(totalMinted);
    }

    /// @notice The admin burns shares through the burn handler in one batch of 1 to 3 inputs, each from an actor or
    /// decoy holding shares, never more of a holder's shares across the batch than it holds
    /// @dev The batch is cut short when no actor or decoy has shares left that earlier inputs do not already burn
    function burn(uint256 _seed, uint256 _count, uint256 _amountSeed) external {
        _startAction(ACTION_BURN);

        uint256 holdersCount = _actorsAndDecoysCount();
        // Shares each actor or decoy (by `_actorOrDecoy()` index) has left to burn in this batch
        uint256[] memory remaining = new uint256[](holdersCount);
        for (uint256 i; i < holdersCount; i++) {
            remaining[i] = shares.balanceOf(_actorOrDecoy(i));
        }

        SharesBurnHandler.BurnInput[] memory inputs = new SharesBurnHandler.BurnInput[](__boundCount(_count));
        uint256 inputsCount;
        uint256 totalBurned;
        for (; inputsCount < inputs.length; inputsCount++) {
            (bool found, uint256 index) = __findWithRemaining(remaining, __inputSeed(_seed, inputsCount));
            if (!found) break;

            uint256 sharesAmount = _bound(__inputSeed(_amountSeed, inputsCount), 1, remaining[index]);
            remaining[index] -= sharesAmount;
            inputs[inputsCount] = SharesBurnHandler.BurnInput({from: _actorOrDecoy(index), sharesAmount: sharesAmount});
            totalBurned += sharesAmount;
        }
        if (inputsCount == 0) {
            _skip("no actor or decoy holds shares");
            return;
        }
        // Trims `inputs` to the ones filled
        assembly {
            mstore(inputs, inputsCount)
        }

        _prank(admin);
        burnHandler.burn(inputs);

        ghosts.recordBurn(totalBurned);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev A batch size in [1, `MAX_BATCH_INPUTS`]
    function __boundCount(uint256 _count) private pure returns (uint256) {
        return _bound(_count, 1, MAX_BATCH_INPUTS);
    }

    /// @dev The fuzzed seed itself for the first input, so the fuzzer's edge inputs (e.g. 1 share or a whole balance)
    /// still reach it, and a hash of it and the input's index for the others, so inputs of one batch differ
    function __inputSeed(uint256 _seed, uint256 _index) private pure returns (uint256) {
        return _index == 0 ? _seed : uint256(keccak256(abi.encode(_seed, _index)));
    }

    /// @dev First actor or decoy (by `_actorOrDecoy()` index), starting at the seeded one and wrapping around, with
    /// shares left to burn in this batch
    function __findWithRemaining(uint256[] memory _remaining, uint256 _seed)
        private
        pure
        returns (bool found_, uint256 index_)
    {
        for (uint256 i; i < _remaining.length; i++) {
            index_ = (_seed % _remaining.length + i) % _remaining.length;
            if (_remaining[index_] > 0) return (true, index_);
        }
    }
}
