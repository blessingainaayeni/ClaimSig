# ClaimSig

ClaimSig is a Stacks smart contract that brings accountability and transparency to insurance-claim assessment. It records every assessor's objectivity, turnaround speed, and payout-accuracy track record on-chain, giving policyholders verifiable insight into assessor performance and giving insurers an auditable trail of every claim decision.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Contract Functions](#contract-functions)
  - [Admin Management](#admin-management)
  - [Assessor Management](#assessor-management)
  - [Claim Lifecycle](#claim-lifecycle)
  - [Evaluation and Scoring](#evaluation-and-scoring)
  - [Read-Only Queries](#read-only-queries)
- [Error Codes](#error-codes)
- [Status Codes](#status-codes)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Features

- **Assessor registry** — Admins register, deactivate, and reactivate named assessors identified by on-chain principal addresses.
- **Claim lifecycle management** — Policyholders submit claims, assessors approve or reject them, and claimants can close or dispute the outcome.
- **Dispute resolution** — Contract admins or the contract owner can override a disputed decision with a final ruling.
- **Structured scoring** — After a claim is closed, the original claimant submits scores (1–100) for objectivity, turnaround speed, and payout accuracy.
- **Aggregate performance metrics** — Running score sums let the contract compute per-assessor average scores and a composite score at any time without iteration.
- **Turnaround measurement** — The contract records Stacks block heights at submission and assessment, producing a block-count turnaround figure for every claim.
- **Payout accuracy ratio** — A per-claim ratio of approved amount to claimed amount (expressed as a percentage) is available on demand.
- **Role-based access control** — The contract owner can delegate admin privileges to additional addresses; admins handle day-to-day assessor management.

---

## Architecture Overview

```
CONTRACT-OWNER
    |
    +-- add-admin / remove-admin
    |
    +-- Admins
          |
          +-- register-assessor / deactivate-assessor / reactivate-assessor
          +-- resolve-dispute

Claimant
    |
    +-- submit-claim  -->  Claim (STATUS-OPEN)
    +-- close-claim   -->  Claim (STATUS-CLOSED)
    +-- dispute-claim -->  Claim (STATUS-DISPUTED)
    +-- evaluate-assessor (only after STATUS-CLOSED)

Assessor
    |
    +-- assess-claim  -->  Claim (STATUS-APPROVED | STATUS-REJECTED)
```

Data is stored in four maps:

| Map | Key | Purpose |
|---|---|---|
| `assessors` | `assessor-id` | Full assessor profile and aggregate score accumulators |
| `assessor-by-address` | `address` | Reverse lookup from principal to assessor ID |
| `claims` | `claim-id` | Full claim record including status and block heights |
| `claim-evaluations` | `claim-id` | One evaluation per closed claim |

---

## Contract Functions

### Admin Management

#### `add-admin`

```clarity
(add-admin (addr principal)) -> (response bool uint)
```

Grants admin privileges to the given principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | The address to promote to admin |

---

#### `remove-admin`

```clarity
(remove-admin (addr principal)) -> (response bool uint)
```

Revokes admin privileges from the given principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | The address to demote |

---

### Assessor Management

#### `register-assessor`

```clarity
(register-assessor (address principal) (name (string-ascii 64))) -> (response uint uint)
```

Creates a new assessor record and returns the assigned assessor ID. The caller must be the contract owner or an admin. A principal can only be registered once.

| Parameter | Type | Description |
|---|---|---|
| `address` | `principal` | The assessor's on-chain address |
| `name` | `string-ascii 64` | A human-readable name for the assessor |

---

#### `deactivate-assessor`

```clarity
(deactivate-assessor (assessor-id uint)) -> (response bool uint)
```

Marks an assessor as inactive, preventing new claims from being assigned to them. Requires owner or admin privileges.

| Parameter | Type | Description |
|---|---|---|
| `assessor-id` | `uint` | The numeric ID of the assessor to deactivate |

---

#### `reactivate-assessor`

```clarity
(reactivate-assessor (assessor-id uint)) -> (response bool uint)
```

Restores an assessor to active status. Requires owner or admin privileges.

| Parameter | Type | Description |
|---|---|---|
| `assessor-id` | `uint` | The numeric ID of the assessor to reactivate |

---

### Claim Lifecycle

#### `submit-claim`

```clarity
(submit-claim (assessor-id uint) (description (string-ascii 256)) (claimed-amount uint)) -> (response uint uint)
```

Opens a new insurance claim assigned to the specified active assessor. Returns the new claim ID. The `claimed-amount` is denominated in micro-STX and must be greater than zero.

| Parameter | Type | Description |
|---|---|---|
| `assessor-id` | `uint` | ID of the assessor who will handle this claim |
| `description` | `string-ascii 256` | Plain-text summary of the claim |
| `claimed-amount` | `uint` | Amount being claimed, in micro-STX |

---

#### `assess-claim`

```clarity
(assess-claim (claim-id uint) (approved-amount uint) (approve bool)) -> (response bool uint)
```

Called by the assessor assigned to a claim. Sets the approved payout and moves the claim to `STATUS-APPROVED` or `STATUS-REJECTED`. Only the assigned assessor may call this function, and the claim must still be in `STATUS-OPEN`.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The claim to assess |
| `approved-amount` | `uint` | Payout amount in micro-STX (may be zero for rejections) |
| `approve` | `bool` | `true` to approve; `false` to reject |

---

#### `close-claim`

```clarity
(close-claim (claim-id uint)) -> (response bool uint)
```

Called by the original claimant to finalize a claim that has been approved or rejected. Moves status to `STATUS-CLOSED` and records the closing block height. A closed claim is eligible for evaluation.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The claim to close |

---

#### `dispute-claim`

```clarity
(dispute-claim (claim-id uint) (reason (string-ascii 256))) -> (response bool uint)
```

Called by the original claimant to escalate an approved or rejected claim for admin review. Moves status to `STATUS-DISPUTED` and increments the assessor's dispute counter.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The claim to dispute |
| `reason` | `string-ascii 256` | Explanation of why the decision is being challenged |

---

#### `resolve-dispute`

```clarity
(resolve-dispute (claim-id uint) (approve bool)) -> (response bool uint)
```

Allows a contract owner or admin to issue a final ruling on a disputed claim, returning it to `STATUS-APPROVED` or `STATUS-REJECTED`. Only claims in `STATUS-DISPUTED` may be resolved this way.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The disputed claim to resolve |
| `approve` | `bool` | `true` to approve the claim; `false` to reject it |

---

### Evaluation and Scoring

#### `evaluate-assessor`

```clarity
(evaluate-assessor
  (claim-id          uint)
  (objectivity-score uint)
  (speed-score       uint)
  (accuracy-score    uint)
  (comments          (string-ascii 256))) -> (response bool uint)
```

Submits a three-dimensional score for the assessor who handled a specific closed claim. Each score must be between 1 and 100 inclusive. Only the original claimant may evaluate, and each claim may only be evaluated once. Scores are accumulated in the assessor record so that averages can be computed without iterating over individual evaluations.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The closed claim being evaluated |
| `objectivity-score` | `uint` | How impartial the assessor was (1–100) |
| `speed-score` | `uint` | How quickly the claim was processed (1–100) |
| `accuracy-score` | `uint` | How accurate the payout decision was (1–100) |
| `comments` | `string-ascii 256` | Optional free-text feedback |

---

### Read-Only Queries

#### `get-assessor`

```clarity
(get-assessor (assessor-id uint)) -> (optional {...})
```

Returns the full assessor record, including all counters and score accumulators, for the given ID.

---

#### `get-assessor-id-by-address`

```clarity
(get-assessor-id-by-address (address principal)) -> (optional { assessor-id: uint })
```

Resolves a principal to its assessor ID. Returns `none` if the address is not registered.

---

#### `get-claim`

```clarity
(get-claim (claim-id uint)) -> (optional {...})
```

Returns the complete claim record for the given claim ID.

---

#### `get-evaluation`

```clarity
(get-evaluation (claim-id uint)) -> (optional {...})
```

Returns the evaluation record for a specific claim, or `none` if no evaluation has been submitted.

---

#### `get-assessor-averages`

```clarity
(get-assessor-averages (assessor-id uint)) -> (response { avg-objectivity: uint, avg-speed: uint, avg-accuracy: uint, total-evals: uint } uint)
```

Computes and returns the integer average for each scoring dimension based on accumulated sums. Returns zeros when no evaluations exist.

---

#### `get-assessor-composite-score`

```clarity
(get-assessor-composite-score (assessor-id uint)) -> (response uint uint)
```

Returns the simple mean of the three dimension averages as a single integer score between 0 and 100. Returns zero when no evaluations exist.

---

#### `get-turnaround-blocks`

```clarity
(get-turnaround-blocks (claim-id uint)) -> (response uint uint)
```

Returns the number of Stacks blocks elapsed between claim submission and assessment. Returns an error if the claim has not yet been assessed.

---

#### `get-payout-accuracy-ratio`

```clarity
(get-payout-accuracy-ratio (claim-id uint)) -> (response uint uint)
```

Returns `(approved-amount * 100) / claimed-amount` as an integer percentage. A value of 100 means the full claimed amount was approved. Returns 0 for fully rejected claims.

---

#### `get-next-claim-id`

```clarity
(get-next-claim-id) -> uint
```

Returns the ID that will be assigned to the next submitted claim. Useful for off-chain indexers.

---

#### `get-next-assessor-id`

```clarity
(get-next-assessor-id) -> uint
```

Returns the ID that will be assigned to the next registered assessor.

---

#### `check-admin`

```clarity
(check-admin (address principal)) -> bool
```

Returns `true` if the given address holds admin privileges.

---

#### `check-owner`

```clarity
(check-owner (address principal)) -> bool
```

Returns `true` if the given address is the contract owner.

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-AUTHORIZED` | `u101` | Caller lacks the required role for this action |
| `ERR-ASSESSOR-NOT-FOUND` | `u102` | No assessor exists with the given ID |
| `ERR-CLAIM-NOT-FOUND` | `u103` | No claim exists with the given ID |
| `ERR-ALREADY-REGISTERED` | `u104` | The principal is already registered as an assessor |
| `ERR-ALREADY-EVALUATED` | `u105` | A score has already been submitted for this claim |
| `ERR-INVALID-SCORE` | `u106` | A score value is outside the 1–100 range |
| `ERR-INVALID-STATUS` | `u107` | The claim is not in the required status for this action |
| `ERR-CLAIM-NOT-CLOSED` | `u108` | The claim must be closed before this action is allowed |
| `ERR-SELF-EVALUATION` | `u109` | An assessor may not evaluate their own performance |
| `ERR-NOT-CLAIM-OWNER` | `u110` | Caller is not the original claimant |
| `ERR-ZERO-AMOUNT` | `u111` | A monetary amount of zero is not permitted |
| `ERR-ALREADY-DISPUTED` | `u113` | The claim has already been disputed |

---

## Status Codes

| Constant | Value | Description |
|---|---|---|
| `STATUS-OPEN` | `u1` | Claim submitted, awaiting assessor action |
| `STATUS-ASSESSED` | `u2` | Reserved for future use |
| `STATUS-APPROVED` | `u3` | Assessor approved the payout |
| `STATUS-REJECTED` | `u4` | Assessor rejected the claim |
| `STATUS-DISPUTED` | `u5` | Claimant has challenged the decision |
| `STATUS-CLOSED` | `u6` | Claim finalized by the claimant |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for JavaScript tests)
- [Git](https://git-scm.com/)

### Steps

1. Clone the repository.

```bash
git clone https://github.com/your-org/claimsig.git
cd claimsig
```

2. Install Clarinet by following the [official installation guide](https://docs.hiro.so/clarinet/getting-started). On macOS with Homebrew:

```bash
brew install clarinet
```

3. Verify the installation.

```bash
clarinet --version
```

4. Install JavaScript test dependencies if the test suite uses Vitest or Deno.

```bash
npm install
```

---

## Running Tests

Start a local Clarinet console to interact with the contract manually:

```bash
clarinet console
```

Run the automated test suite:

```bash
clarinet test
```

To check the contract for syntax and type errors without deploying:

```bash
clarinet check
```

### Example Console Session

```clarity
;; Register an assessor
(contract-call? .claimsig register-assessor 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM "Alice")

;; Submit a claim for assessor ID 1, claiming 1 STX (1,000,000 micro-STX)
(contract-call? .claimsig submit-claim u1 "Water damage to roof" u1000000)

;; Assessor approves the claim with a 900,000 micro-STX payout
(contract-call? .claimsig assess-claim u1 u900000 true)

;; Claimant closes the claim
(contract-call? .claimsig close-claim u1)

;; Claimant evaluates the assessor
(contract-call? .claimsig evaluate-assessor u1 u85 u90 u88 "Quick and fair assessment.")

;; Query composite score
(contract-call? .claimsig get-assessor-composite-score u1)
```

---

## Deployment

### Devnet (Local)

Clarinet ships with a built-in devnet that simulates the Stacks blockchain locally.

```bash
clarinet integrate
```

This starts a local Stacks node, Bitcoin node, and the Hiro API server. The contract is deployed automatically according to `Clarinet.toml`.

### Testnet

1. Ensure your deployer wallet is funded with testnet STX from the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Configure your deployer account in `settings/Testnet.toml`.

3. Deploy using the Clarinet deployment plan:

```bash
clarinet deployments apply --testnet
```

4. Confirm deployment by searching for your contract address on the [Stacks Explorer (Testnet)](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Fund your deployer wallet with mainnet STX.

2. Review and update `settings/Mainnet.toml` with your deployer credentials.

3. Generate and review the deployment plan before applying:

```bash
clarinet deployments generate --mainnet
clarinet deployments apply --mainnet
```

4. Confirm deployment on the [Stacks Explorer (Mainnet)](https://explorer.hiro.so/).

> **Important:** The `CONTRACT-OWNER` constant is set to `tx-sender` at deploy time, which means the deployer address permanently owns the contract. Ensure the deployer key is stored securely before deploying to mainnet.

---

## Security Considerations

- **Immutable owner** — `CONTRACT-OWNER` is fixed at deployment. There is no ownership transfer function. Secure the deployer key before going to mainnet.
- **One evaluation per claim** — The `is-evaluated` flag on each claim prevents double-scoring, but evaluations cannot be amended once submitted.
- **Integer arithmetic** — All score averages and ratios use integer division. Minor rounding loss is expected and acceptable for the purposes of this contract.
- **No STX transfers** — ClaimSig is a record-keeping contract only. It does not hold, lock, or transfer any STX. Actual payout disbursement is handled off-chain or by a separate contract.
- **Score bounds** — The `is-valid-score` guard enforces that every submitted score is between 1 and 100 inclusive, preventing inflated or zeroed-out manipulation.
- **Self-evaluation prevention** — An assessor whose principal address matches the claimant is blocked from submitting an evaluation for their own handled claim.

---

## License

This project is released under the MIT License. See [LICENSE](LICENSE) for details.