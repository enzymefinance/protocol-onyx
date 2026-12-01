# Invariants

What must always hold in the protocol, one sentence per property.

- **Global invariants** must hold after every call.
- **Action properties** must hold for a single call.

Every property has an ID, and the same ID starts the message of each assertion that checks it, e.g. `"[SUP-1] totalSupply != ..."`. To find where a property is checked, search the code for its ID (`grep -rn '\[SUP-1\]' test/invariants`). When a run fails, the ID in the failure message tells you which property below was broken.

To check that this file and the code list the same IDs, run `test/invariants/check-invariant-ids.sh`.

## Global invariants

### Shares supply

| ID | Property | Checked in |
| --- | --- | --- |
| SUP-1 | Only tracked holders (the actors, the decoys, both queues and the withdrawal sink) hold shares, and their balances sum to the total supply. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_totalSupplyEqualsSumOfTrackedBalances` |
| SUP-2 | The total supply changes only through `mintFor` and `burnFor`. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_supplyOnlyMovesThroughMintsAndBurns` |

### Access control

Roles are compared over the tracked role accounts: the tracked holders, the owner, the admin, the fee recipient, the fee handler and the valuation handler. That is enough because every caller the handlers act as and every account a role or pointer setter targets is one of them, so no call can give a role to an account outside the list.

| ID | Property | Checked in |
| --- | --- | --- |
| ACL-1 | No call other than those in PRV-6 and PRV-8 changes who is an admin, deposit handler or redeem handler. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_rolesAndPointersMatchGhosts` |
| ACL-2 | No call other than those in PRV-7 and PRV-8 changes the owner, fee handler, valuation handler or shares transfer validator, or starts an ownership transfer. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_rolesAndPointersMatchGhosts` |

### Asset custody

| ID | Property | Checked in |
| --- | --- | --- |
| AST-1 | The asset balance of Shares equals the assets from executed deposits plus assets sent to it directly, minus redeem payouts, fee claims and withdrawals. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_sharesAssetBalanceIsInMinusOutPlusDonated` |

### Issuance queues

| ID | Property | Checked in |
| --- | --- | --- |
| QUE-1 | The deposit queue's asset balance equals the assets of its pending requests plus assets sent to it directly. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_depositQueueHoldsPendingPlusDonatedAssets` |
| QUE-2 | The redeem queue's share balance equals the shares of its pending requests plus shares sent to it directly. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_redeemQueueHoldsPendingPlusDonatedShares` |
| QUE-3 | Each queue's `lastId` equals the number of requests ever made, so no id is handed out twice. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_lastIdCountsSuccessfulRequests` |
| QUE-4 | Every request id is either deleted (executed or cancelled) or still holds exactly the controller, amount and `canCancelTime` it was created with. | [SharesAndIssuance.invariants.t.sol](SharesAndIssuance.invariants.t.sol) · `invariant_requestIsEmptyOrUnchangedSinceRequested` |

## Action properties

### Deposits

| ID | Property | Checked in |
| --- | --- | --- |
| DEP-1 | A new deposit request's controller is the account that made it. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol) · `requestDeposit` |
| DEP-2 | Cancelling a deposit request refunds the controller exactly the requested assets. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol) · `cancelDeposit` |
| DEP-3 | Executing deposit requests emits exactly one execution event per request, with its shares net of the entrance fee. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol) · `__checkReportedShares` |
| DEP-4 | Executing deposit requests mints each controller exactly its shares net of the entrance fee, and no one else any. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol) · `__checkSharesWentToControllers` |

### Redemptions

| ID | Property | Checked in |
| --- | --- | --- |
| RED-1 | A new redeem request's controller is the account that made it. | [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `requestRedeem` |
| RED-2 | Cancelling a redeem request refunds the controller exactly the requested shares. | [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `cancelRedeem` |
| RED-3 | Executing redeem requests emits exactly one execution event per request, with its payout net of the exit fee. | [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__checkReportedAssets` |
| RED-4 | Executing redeem requests pays each controller exactly its payout net of the exit fee, no one else anything, and takes exactly that total from Shares. | [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__checkAssetsWentToControllers` |

### Queue refusals (both queues)

| ID | Property | Checked in |
| --- | --- | --- |
| REQ-1 | A request whose owner is not the sender, or whose controller is not the owner, reverts. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol), [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__attemptMismatchedRequest` |
| REQ-2 | Only the controller can cancel a request. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol), [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__attemptCancelByNonController` |
| REQ-3 | A request cannot be cancelled before its `canCancelTime`. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol), [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__attemptEarlyCancel` |
| REQ-4 | A request that was already executed or cancelled cannot be cancelled or executed again. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol), [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__attemptCancelProcessed`, `__attemptExecuteWithProcessedId`, `__attemptExecuteWithDuplicateId` |
| REQ-5 | A batch with a request that would mint 0 shares or pay out 0 assets reverts as a whole. | [DepositQueueHandler.sol](handlers/DepositQueueHandler.sol) · `__attemptExecuteZeroShareBatch`; [RedeemQueueHandler.sol](handlers/RedeemQueueHandler.sol) · `__attemptExecuteZeroAssetBatch` |

### Privileged Shares functions

| ID | Property | Checked in |
| --- | --- | --- |
| PRV-1 | Only a deposit handler can call `mintFor`, and it adds exactly the amount to the recipient and changes no other balance. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `mintFor` |
| PRV-2 | Only a redeem handler can call `burnFor`, and it removes exactly the amount from the holder and changes no other balance. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `burnFor` |
| PRV-3 | Only a deposit or redeem handler can call `authTransfer`, and it moves exactly the amount of the caller's own shares to the recipient and changes no other balance. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `authTransfer` |
| PRV-4 | Only a redeem handler can call `authTransferFrom`, which moves another holder's shares without an allowance: exactly the amount from that holder to the recipient, with no other balance changed. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `authTransferFrom` |
| PRV-5 | Only the owner, an admin, a redeem handler or the fee handler can call `withdrawAssetTo`, and it moves exactly the amount from Shares to the recipient. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol), [AdminHandler.sol](handlers/AdminHandler.sol) · `withdrawAssetTo` |
| PRV-6 | Only an admin or the owner can grant or revoke the deposit or redeem handler role, and a grant or revoke changes only that role of that account, with granting a role already held or revoking one not held reverting. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `callSetter`; [AdminHandler.sol](handlers/AdminHandler.sol) · `__changeDecoyRole`, `__attemptNoOpRoleChange` |
| PRV-7 | Only an admin or the owner can set the fee handler, valuation handler or shares transfer validator, and setting one to its current value leaves all three unchanged. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `callSetter` |
| PRV-8 | Only the owner can add or remove an admin or transfer or renounce ownership (an admin cannot), no one can accept ownership unless the owner started a transfer to them, and adding or removing an admin changes only that account's admin role, with adding an existing admin or removing a non-admin reverting. | [PrivilegedCallHandler.sol](handlers/PrivilegedCallHandler.sol) · `__attemptOwnerOnlySetter`; [AdminHandler.sol](handlers/AdminHandler.sol) · `__attemptAdminSetChangeByAdmin`, `__changeDecoyRole`, `__attemptNoOpRoleChange` |

### Fees

| ID | Property | Checked in |
| --- | --- | --- |
| FEE-1 | `claimFees` pays the fee recipient exactly the claimed value converted to assets, and lowers what it is owed by exactly that value. | [AdminHandler.sol](handlers/AdminHandler.sol) · `claimFees` |
