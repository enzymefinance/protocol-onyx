# Invariants

What must always hold in the protocol after every call, one sentence per property. A property belongs here only if it is accounting that builds up across calls; a check one call decides, or that `src` guarantees by construction, does not (the first belongs in a unit test).

Every property has an ID, and the same ID starts the message of each assertion that checks it, e.g. `"[SUP-1] totalSupply != ..."`. To find where a property is checked, search the code for its ID (`grep -rn '\[SUP-1\]' test/invariants`). When a run fails, the ID in the failure message tells you which property below was broken.

To check that this file and the code list the same IDs, run `test/invariants/check-invariant-ids.sh`.

## Shares supply

| ID | Property | Checked in |
| --- | --- | --- |
| SUP-1 | Only tracked holders (the actors, the decoys, both queues and the withdrawal sink) hold shares, and their balances sum to the total supply. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_totalSupplyEqualsSumOfTrackedBalances` |
| SUP-2 | The total supply equals the initial supply plus the shares minted minus the shares burned (deposit executions mint the net shares their requests should get, redeem executions burn the requested shares, sync deposits mint the net shares they should get, sync redemptions burn the redeemed gross shares, mint handler and burn handler batches mint and burn their inputs). | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_supplyIsInitialPlusMintedMinusBurned` |

## Asset custody

| ID | Property | Checked in |
| --- | --- | --- |
| AST-1 | The asset balance of Shares equals the assets from executed deposits and sync deposits plus assets sent to it directly, minus the redeem payouts executed requests and sync redemptions should get, fee claims and withdrawals. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_sharesAssetBalanceIsInMinusOutPlusDonated` |

## Issuance queues

| ID | Property | Checked in |
| --- | --- | --- |
| QUE-1 | The deposit queue's asset balance equals the assets of its pending requests plus assets sent to it directly. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_depositQueueHoldsPendingPlusDonatedAssets` |
| QUE-2 | The redeem queue's share balance equals the shares of its pending requests plus shares sent to it directly. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_redeemQueueHoldsPendingPlusDonatedShares` |

## Fee ledger

| ID | Property | Checked in |
| --- | --- | --- |
| FEE-1 | The total value owed equals the sum of the value owed to each fee recipient. | [FeeLedger.invariants.t.sol](FeeLedger.invariants.t.sol) · `invariant_totalValueOwedIsSumOfValueOwedToRecipients` |
| FEE-2 | The value owed to each fee recipient equals the fees settled to them minus the fees claimed on their behalf. | [FeeLedger.invariants.t.sol](FeeLedger.invariants.t.sol) · `invariant_valueOwedIsSettledMinusClaimed` |
