---
Title:    Extensive QA
Author:   ChainSecurity
Date:     22. Dec, 2026
Client:   Enzyme Foundation
---

# Extensive QA


This document reflects an extensive, time-limited QA focused on identifying potential high-impact security vulnerabilities in the code within scope. This QA is not a comprehensive security audit nor does it target finding all vulnerabilities. Instead, it provides a best-effort assessment of whether the code meets core security properties that protect the system's funds, and highlights areas that may require deeper analysis like a full audit or other security measures.


## CRE Workflow Consumer: Shared Workflow

### Scope

Repository: https://github.com/enzymefinance/protocol-onyx-dev (to be published at https://github.com/enzymefinance/protocol-onyx)

`git diff 0f98335..ad248a4`:

```
src/components/automations/chainlink-cre/CreWorkflowConsumer.sol  [MODIFY]
src/components/lists/SharesOwnedBytes32List.sol                   [NEW]
src/infra/lists/bytes32-list/Bytes32ListBase.sol                  [NEW]
src/infra/lists/bytes32-list/IBytes32List.sol                     [NEW]
src/infra/lists/bytes32-list/OwnableBytes32List.sol               [NEW]
src/infra/registries/AddressDataRegistry.sol                      [NEW]
```

`SharesDeployer.sol` is an internal deployment helper and is out of scope. The QA focuses solely on the changes in this diff, and unchanged code is considered only where the changes interact with it.

### Overview

`CreWorkflowConsumer` receives Chainlink CRE reports from the `KeystoneForwarder` and executes their calls through the vault's `LimitedAccessLimitedCallForwarder`. Instead of a single admin-set workflow ID, it now accepts any workflow ID on a fixed list. The list is either Enzyme's per-chain `OwnableBytes32List`, where one owner update releases or revokes an ID for every consumer on it, or the vault's own `SharesOwnedBytes32List`. The workflow name and owner are still checked. The Bytes32 lists match the address lists except for the item type and the ERC-7201 namespace, and expose `isAuth` on the interface.

Reports now carry a `chainId` and a `consumer` that must equal `block.chainid` and `address(this)`. The storage layout reuses the `enzyme.CreWorkflowConsumer` namespace, and consumers are deployed through a new factory.

`AddressDataRegistry` is a new `Ownable2Step` registry behind a beacon proxy on the home chain, mapping consumers to opaque workflow configurations read only by the off-chain workflow.

### Trust Model

* **Workflow ID list auth (Enzyme's list)**: Trusted to list only correct releases (single-step `Ownable`).
* **Workflow ID list auth (Shares-owned list)**: The Shares owner and every Shares admin, which includes every automation forwarder. Admins are trusted not to whitelist list calls, or `addCall`, on a forwarder.
* **Global owner**: Trusted for all beacon upgrades, including the registry and both list types, which decide the IDs every consumer accepts.
* **Registry owner**: Trusted for the registry contents, which the consumer cannot verify. They are not part of the workflow ID, so approving a release does not cover them.
* **Chainlink `KeystoneForwarder` / DON**: Fully trusted. The forwarder owner can add a router that delivers arbitrary metadata, and any DON on the forwarder, including uncleared older configurations, can sign reports with Enzyme's workflow ID, name and owner.
* **Off-chain workflow**: Trusted to assign per-consumer nonces correctly, keep `expiresAt` short (no on-chain bound) and read the pinned registry address at one block. Anyone can deliver or retry a signed report until it expires. Reports carry no observation timestamp and `ValuationHandler` timestamps the share value at delivery, so the NAV age seen by staleness checks can exceed their configured maximum by up to the report's validity window.
* **Forwarder whitelist**: The whitelisted `(target, selector)` pairs are assumed appropriate. Arguments are not restricted.

### Risk

* **Report replay to another consumer or chain.** One signed report could execute on a consumer or chain it was not meant for.
  * *QA Confidence*: High. A report delivered to another consumer (even one on the same list, forwarder and target) or on another chain fails the `chainId` or `consumer` check and reverts without consuming the nonce.
  * *System Risk*: Medium. The binding is checked before the forwarder whitelist and is the only barrier when the receiver can execute the same calls, e.g., two automations of one vault or an ungated target on several forwarders.

* **Logic error in report validation.** A flaw in any check could let an unauthorized report execute whitelisted calls.
  * *QA Confidence*: High. `onReport` checks the sender, the workflow ID against the list, the name and the owner, then the chain, the consumer, the expiry and the nonce, and reverts on any mismatch before executing calls. The 40-bit workflow name hash is always checked together with the owner.
  * *System Risk*: High. A bypass allows arbitrary arguments to whitelisted calls (e.g., share value updates).

* **Unauthorized workflow approval.** Broken list logic or access control could approve unauthorized workflow IDs.
  * *QA Confidence*: High. The Bytes32 lists match the audited address lists except for the item type and the namespace. Only the list owner (Enzyme's list), or the Shares owner and admins (Shares-owned list), can add or remove IDs.
  * *System Risk*: High. List auth decides which IDs every attached consumer accepts.

* **Conflicting reports after list changes.** With two IDs listed at once, or a revoked ID re-listed, several valid reports can exist for one nonce, and removing an ID does not invalidate signed reports.
  * *QA Confidence*: High. The first delivery executes, so a stale report can win until its `expiresAt`. Removing an ID only pauses delivery and can be front-run.
  * *System Risk*: Low. The reports come from a listed, correctly named and owned workflow and stay within the whitelist.

* **Initialization and accidental V1 upgrade.** A consumer could be re-initialized, or a V1 beacon upgraded to V2 could misread its storage.
  * *QA Confidence*: High. `init` is atomic in the factory path and runs once. An accidental V1-to-V2 upgrade reverts every report and blocks `init`, and reverting the beacon restores all state, because under the reused namespace the list and the forwarder are read as addresses without code.
  * *System Risk*: Medium. A wrong upgrade halts every automation on the beacon until it is reverted, without loss of state.

* **Report delivery DoS through the list.** A misbehaving list, or the gas of the list lookup, could prevent delivery.
  * *QA Confidence*: High. EOA, reverting and non-bool lists fail closed, and the lookup is a single mapping read. A delivery that runs out of gas consumes nothing and can be retried.
  * *System Risk*: Low. Only availability is affected.

* **Registry storage or paging error.** A bug in `AddressDataRegistry` could make the workflow skip a vault (missed NAV update) or serve it twice.
  * *QA Confidence*: High. Each write updates the account set and the data mapping together, and page bounds are clamped to the entry count without overflow.
  * *System Risk*: Low, provided the workflow reads all pages at one block. Nothing on-chain reads the registry.

### Findings

* **Note** : `SharesOwnedBytes32List` accepts changes from any Shares admin, and every automation forwarder is a Shares admin. If an admin whitelists `addToList` (or `addCall`) on any forwarder, workflows delivering through it can add workflow IDs to the vault's list, including a workflow approved only on Enzyme's list. Such IDs remain after the original ID is revoked and must be removed one by one.

* **Note** : Several valid reports for one nonce can coexist (e.g., from two listed releases), and the first delivered executes.

* **Note** : A vault can stop its automation by unregistering the consumer from its forwarder (`removeUser(consumer)`) or removing a whitelisted call (`removeCall`), but this only pauses delivery. Signed reports stay valid, so if the vault re-enables the consumer or the call before a report's `expiresAt`, anyone can still deliver that report. The same applies to removing a workflow ID from a list, where re-listing it revives its unexpired reports on every consumer on the list.

* **Note** : Some behaviour is inherited from the audited address lists, the previous consumer and the factories. The `ItemAdded` and `ItemRemoved` events are not indexed, and the `OwnableBytes32List` and `CreWorkflowConsumer` implementations do not call `_disableInitializers()`, with no impact. `renounceOwnership()` freezes an `OwnableBytes32List`, so each vault on a frozen Enzyme list must switch to a new consumer. `deployProxy` on the factories is permissionless, so the workflow and tooling must use pinned addresses.

---

# Limitations and Use of This Report
This report was created at the client's request and is provided "as-is." The ChainSecurity Terms of Business apply. All rights reserved. (c) by ChainSecurity.

This QA was performed within a limited scope and timeframe, and cannot guarantee finding all vulnerabilities. We draw attention to the fact that, due to inherent limitations in any software development process, an inherent risk remains that even major failures can remain undetected. The report reflects our assessment of the code at a specific point in time and does not account for subsequent changes to the code, environment, or third-party dependencies. Use of the report and implementation of any recommendations is at the client's discretion and risk.
