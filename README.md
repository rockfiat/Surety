# Surety

Performance bond escrow on the Stacks blockchain. An obligee (project owner) creates a bond that locks a contractor's STX against a set of completion milestones. As the obligee approves each milestone, the proportional STX is released to the contractor. If the overall project deadline passes with incomplete milestones, anyone may declare default, triggering automatic penalty withholding for the obligee with the remaining residual returned to the contractor.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Bond Lifecycle](#bond-lifecycle)
- [Contract Reference](#contract-reference)
  - [Public Functions](#public-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Error Codes](#error-codes)
  - [Status Codes](#status-codes)
- [Milestone Configuration](#milestone-configuration)
- [Penalty Calculation](#penalty-calculation)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## Overview

Surety implements a milestone-gated performance bond with the following parties:

| Role | Description |
|---|---|
| Obligee | The project owner who creates the bond and approves milestones. |
| Contractor | The party performing the work who deposits the bond amount in STX. |

The bond amount is held in escrow by the contract itself. Each approved milestone triggers an immediate, proportional STX transfer to the contractor. Should the contractor fail to complete all milestones before the overall deadline, a default penalty is computed and withheld for the obligee, with any residual balance returned to the contractor.

---

## Features

- Milestone-gated STX release — up to 10 milestones per bond, each carrying a configurable basis-point share of the total bond amount.
- Automatic penalty withholding — on default, a configurable penalty rate is applied only to the incomplete portion of the bond; already-released amounts are never clawed back.
- Permissionless default declaration — after the deadline, any caller may trigger the default logic to ensure it cannot be indefinitely delayed.
- Early close option — the obligee may voluntarily settle an active bond at any time, releasing the remaining balance to the contractor with no penalty.
- Re-entrancy protection — withheld amounts are zeroed in storage before the outbound STX transfer in `claim-penalty`.
- Pure on-chain logic — no oracles, no off-chain components; milestone approval is entirely at the obligee's discretion.

---

## Bond Lifecycle

```
Obligee calls create-bond
        |
        v
  STATUS-PENDING  <-- awaiting contractor deposit
        |
  Contractor calls fund-bond
        |
        v
  STATUS-ACTIVE   <-- work in progress
        |
   (two paths)
        |
        +---> Obligee approves all milestones --> STATUS-SETTLED
        |
        +---> Deadline passes with incomplete milestones
                  |
            Anyone calls declare-default
                  |
                  v
           STATUS-DEFAULTED  <-- penalty withheld, residual sent to contractor
                  |
            Obligee calls claim-penalty
                  |
                  v
            STATUS-SETTLED
```

The obligee may also call `close-bond-early` at any point while the bond is `STATUS-ACTIVE`, bypassing the milestone and penalty logic entirely and releasing the full remaining balance to the contractor.

---

## Contract Reference

### Public Functions

---

#### `create-bond`

Called by the obligee to initialize a new bond.

| Parameter | Type | Description |
|---|---|---|
| `contractor` | `principal` | The Stacks address of the contractor. Must differ from `tx-sender`. |
| `bond-amount` | `uint` | Total bond value in micro-STX (must be greater than 0). |
| `penalty-rate-bps` | `uint` | Penalty rate in basis points (0–9999). Applied to the incomplete portion of the bond on default. |
| `overall-deadline` | `uint` | Stacks block height by which all milestones must be approved. Must be in the future. |
| `milestone-count` | `uint` | Number of active milestones (1–10). |
| `m0-pct` … `m9-pct` | `uint` | Basis-point share of the bond for each milestone slot. |
| `m0-deadline` … `m9-deadline` | `uint` | Per-milestone block-height deadline (informational, not enforced on-chain). |
| `m0-desc` … `m9-desc` | `(string-ascii 200)` | Human-readable milestone description. |

All ten milestone parameter triplets must be supplied. For slots beyond `milestone-count`, pass `0`, `0`, and `""` respectively.

The sum of all ten `mN-pct` values must equal exactly `10000` (representing 100.00 %).

Returns `(ok bond-id)` on success, where `bond-id` is the newly assigned bond identifier.

---

#### `fund-bond`

Called by the contractor to deposit the bond amount and activate the bond.

| Parameter | Type | Description |
|---|---|---|
| `bond-id` | `uint` | The identifier of the bond to fund. |

The caller must be the contractor named in the bond record. Exactly `bond-amount` micro-STX is transferred from the contractor to the contract. The bond status transitions from `STATUS-PENDING` to `STATUS-ACTIVE`.

Returns `(ok true)` on success.

---

#### `approve-milestone`

Called by the obligee to approve a specific milestone and release the proportional STX to the contractor.

| Parameter | Type | Description |
|---|---|---|
| `bond-id` | `uint` | The bond identifier. |
| `milestone-index` | `uint` | Zero-based index of the milestone to approve (must be less than `milestone-count`). |

The bond must be `STATUS-ACTIVE` and the milestone must not already be marked complete. The release amount is calculated as:

```
release-amount = (bond-amount * pct-of-bond) / 10000
```

If this is the final milestone, the bond status transitions to `STATUS-SETTLED` automatically.

Returns `(ok release-amount)` on success.

---

#### `declare-default`

Permissionless. Can be called by any principal once the block height is at or beyond `overall-deadline` and the bond is still `STATUS-ACTIVE`.

| Parameter | Type | Description |
|---|---|---|
| `bond-id` | `uint` | The bond identifier. |

Calculates the penalty against the incomplete portion of the bond and the penalty rate (see [Penalty Calculation](#penalty-calculation)). The penalty is withheld in the bond record for later claim by the obligee. Any residual (remaining balance minus penalty) is transferred immediately to the contractor. The bond transitions to `STATUS-DEFAULTED`.

Returns `(ok { penalty: uint, contractor-residual: uint })` on success.

---

#### `claim-penalty`

Called by the obligee after a default to withdraw the withheld penalty STX.

| Parameter | Type | Description |
|---|---|---|
| `bond-id` | `uint` | The bond identifier. |

The bond must be in `STATUS-DEFAULTED` and `withheld-amount` must be greater than zero. The withheld amount is zeroed in storage before the outbound transfer as a re-entrancy guard. The bond transitions to `STATUS-SETTLED`.

Returns `(ok withheld-amount)` on success.

---

#### `close-bond-early`

Called by the obligee to voluntarily settle an active bond, releasing the entire remaining balance to the contractor with no penalty applied.

| Parameter | Type | Description |
|---|---|---|
| `bond-id` | `uint` | The bond identifier. |

The bond must be `STATUS-ACTIVE`. Any remaining escrow balance (`bond-amount - released-amount`) is transferred to the contractor and the bond transitions to `STATUS-SETTLED`.

Returns `(ok remaining-amount)` on success.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-bond` | `bond-id: uint` | `(optional bond-record)` | Full raw bond map entry. |
| `get-milestone` | `bond-id: uint`, `index: uint` | `(optional milestone-record)` | Full raw milestone map entry. |
| `get-next-bond-id` | — | `uint` | The bond ID that will be assigned to the next `create-bond` call. |
| `get-bond-summary` | `bond-id: uint` | `(response {...} err)` | Abbreviated bond view: status, amounts, parties, deadline, and milestone counts. |
| `get-milestone-summary` | `bond-id: uint`, `index: uint` | `(response {...} err)` | Abbreviated milestone view: description, percentage, deadline, and completion state. |
| `get-escrow-balance` | `bond-id: uint` | `(response uint err)` | STX currently held in escrow for the bond (`bond-amount - released-amount`). |
| `preview-default-penalty` | `bond-id: uint` | `(response {...} err)` | Estimates the penalty and contractor residual if default were declared now, without modifying state. Returns `incomplete-bps`, `estimated-penalty`, and `contractor-residual`. |

---

### Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | `u100` | Caller is not permitted to perform this action. |
| `ERR-BOND-NOT-FOUND` | `u101` | No bond exists for the given ID. |
| `ERR-BOND-ALREADY-EXISTS` | `u102` | Bond ID collision (internal guard). |
| `ERR-INVALID-AMOUNT` | `u103` | Amount is zero or otherwise out of range. |
| `ERR-INVALID-MILESTONE` | `u104` | Milestone index out of range, percentages do not sum to 10000, or deadline is not in the future. |
| `ERR-MILESTONE-ALREADY-DONE` | `u105` | The specified milestone has already been approved. |
| `ERR-BOND-NOT-ACTIVE` | `u106` | Operation requires `STATUS-ACTIVE` but bond is in a different state. |
| `ERR-BOND-NOT-DEFAULTED` | `u107` | Operation requires `STATUS-DEFAULTED` but bond is in a different state. |
| `ERR-DEADLINE-NOT-PASSED` | `u108` | Default cannot be declared before the overall deadline. |
| `ERR-WRONG-DEPOSIT` | `u110` | Reserved for deposit amount mismatch scenarios. |
| `ERR-INVALID-PENALTY-RATE` | `u111` | Penalty rate must be less than `10000` basis points. |
| `ERR-TRANSFER-FAILED` | `u112` | STX transfer returned an error. |
| `ERR-NO-MILESTONES` | `u114` | `milestone-count` was zero or exceeded the maximum of 10. |

---

### Status Codes

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-PENDING` | `u0` | Bond created; awaiting contractor deposit. |
| `STATUS-ACTIVE` | `u1` | Bond funded; work is in progress. |
| `STATUS-DEFAULTED` | `u2` | Deadline passed; penalties applied and withheld. |
| `STATUS-SETTLED` | `u3` | Bond fully resolved by any path. |

---

## Milestone Configuration

Each bond supports between 1 and 10 milestones. All ten parameter slots must be provided to `create-bond`; unused slots should be padded with `pct=u0`, `deadline=u0`, and `desc=""`.

The sum of all `mN-pct` values (across all ten slots, including padding) must equal exactly `10000`, representing 100.00% in basis points. This invariant ensures that approving every milestone releases exactly the full bond amount.

Example — three milestones:

| Index | Description | Basis Points | Percentage |
|---|---|---|---|
| 0 | Foundation and groundwork complete | 2000 | 20.00 % |
| 1 | Structural frame complete | 3000 | 30.00 % |
| 2 | Final inspection passed | 5000 | 50.00 % |
| 3–9 | (unused) | 0 | 0.00 % |

---

## Penalty Calculation

When `declare-default` is called, the penalty is calculated as follows:

```
incomplete-bps      = sum of pct-of-bond for all milestones NOT yet approved
incomplete-amount   = (bond-amount * incomplete-bps) / 10000
penalty-raw         = (incomplete-amount * penalty-rate-bps) / 10000
capped-penalty      = min(penalty-raw, remaining-escrow-balance)
contractor-residual = remaining-escrow-balance - capped-penalty
```

Where `remaining-escrow-balance = bond-amount - released-amount`.

The penalty is applied only to the incomplete portion of the bond. Work already approved and paid out is never reversed. The `preview-default-penalty` read-only function allows any caller to estimate these values at any time without triggering a state change.

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) 2.x or later
- [Node.js](https://nodejs.org/) 18 or later (for the Clarinet test runner)
- [Git](https://git-scm.com/)

### Install Clarinet

Using the Homebrew tap (macOS / Linux):

```bash
brew install clarinet
```

Using the installer script:

```bash
curl -sL https://get.hiro.so/clarinet | sh
```

Verify the installation:

```bash
clarinet --version
```

### Clone and Initialize

```bash
git clone <repository-url>
cd surety
clarinet check
```

`clarinet check` performs static analysis on all contracts in the project. A clean run with no errors confirms the contract is syntactically and semantically valid.

---

## Testing

The test suite uses Clarinet's Vitest integration.

Run all tests:

```bash
clarinet test
```

Run a specific test file:

```bash
clarinet test tests/surety_test.ts
```

Run with verbose output:

```bash
clarinet test --reporter verbose
```

Open the interactive Clarinet console to call contract functions manually:

```bash
clarinet console
```

Within the console you can simulate the full lifecycle:

```clarinet
;; Create a bond (two milestones: 60% / 40%)
(contract-call? .surety create-bond
  'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG  ;; contractor
  u1000000                                        ;; bond-amount (1 STX)
  u2000                                           ;; penalty-rate-bps (20%)
  u1000                                           ;; overall-deadline
  u2                                              ;; milestone-count
  u6000 u500 "Phase 1 complete"
  u4000 u900 "Phase 2 complete"
  u0 u0 "" u0 u0 "" u0 u0 "" u0 u0 ""
  u0 u0 "" u0 u0 "" u0 u0 "" u0 u0 "")
```

---

## Deployment

### Testnet

1. Configure your deployer wallet in `settings/Devnet.toml` or `settings/Testnet.toml`.

2. Ensure the deployer account is funded with testnet STX from the [Stacks Testnet Faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Deploy to testnet:

   ```bash
   clarinet deployments apply --testnet
   ```

4. Verify deployment by looking up the contract in the [Hiro Explorer](https://explorer.hiro.so/?chain=testnet) using your deployer address.

### Mainnet

1. Review and audit the contract thoroughly before deploying to mainnet.

2. Update `settings/Mainnet.toml` with your deployer principal and mnemonic (use a dedicated deployment wallet, never a hot wallet holding significant funds).

3. Deploy to mainnet:

   ```bash
   clarinet deployments apply --mainnet
   ```

4. Confirm the transaction in the [Hiro Explorer](https://explorer.hiro.so/).

### Post-Deployment Checklist

- Confirm `get-next-bond-id` returns `u1`, indicating a clean initial state.
- Call `create-bond` with a test bond and verify the returned bond ID.
- Fund the test bond from the contractor account and confirm status transitions to `STATUS-ACTIVE`.
- Approve a milestone and verify the proportional STX transfer appears in the contractor's balance.
- Call `preview-default-penalty` and confirm the calculation matches expected values.

---

## Security Considerations

**Milestone percentages are immutable after creation.** All milestone parameters are written at `create-bond` time and cannot be modified. Parties should review all terms before the contractor calls `fund-bond`.

**The obligee controls milestone approval unilaterally.** There is no on-chain dispute mechanism. Parties are expected to resolve disagreements off-chain before the deadline.

**Per-milestone deadlines are stored but not enforced on-chain.** Only the `overall-deadline` triggers the default logic. Individual milestone deadlines are informational metadata for off-chain tooling.

**Re-entrancy in `claim-penalty` is mitigated** by zeroing `withheld-amount` in storage before the outbound `stx-transfer?` call. All other state-changing functions follow a checks-effects-interactions pattern.

**Default is permissionless.** Once the overall deadline has passed, any address may call `declare-default`. This prevents the obligee from indefinitely deferring the penalty calculation but also means the obligee cannot block it once the deadline has elapsed.

**Integer division truncates.** Release amounts and penalties are computed with integer division. Rounding remainders of one or two micro-STX may accumulate in the contract over the lifetime of a bond. These are negligible in practice for bonds denominated in whole STX.

**Basis-point arithmetic.** All percentages are expressed in basis points (1 bp = 0.01 %). The maximum penalty rate is `9999` bp (99.99 %). A rate of `10000` or greater is rejected at bond creation.