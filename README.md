# HypothesisDAO

A decentralized autonomous organization deployed on the Stacks blockchain that empowers research communities to rank investigation priorities and distribute scientific funding transparently. Members stake STX to gain voting rights, submit research hypotheses linked to full proposal documents, vote on funding priorities, and receive proportional STX payouts based on community support.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Contract Reference](#contract-reference)
  - [Constants](#constants)
  - [Public Functions](#public-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Error Codes](#error-codes)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Walkthrough](#usage-walkthrough)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

HypothesisDAO replaces opaque grant committees with an on-chain governance loop. Any researcher who stakes a minimum of 1 STX becomes a voting member. They can submit research hypotheses with metadata and a funding request, and other members vote to signal priority. The contract owner periodically opens a funding round that draws from a community treasury and allocates budget proportionally to vote tallies. Researchers whose hypotheses meet the quorum threshold withdraw their allocated STX directly from the contract.

**Core lifecycle:**

1. Users join by staking STX (minimum 1 STX).
2. Members submit research hypotheses with a title, description, reference URI, and funding request.
3. The contract owner opens a voting round, selecting hypotheses and committing a budget from the treasury.
4. Members cast one upvote per hypothesis during the open window (self-voting blocked).
5. After the voting window closes, anyone can call `finalize-round` to trigger proportional allocation.
6. Submitters withdraw their allocated STX; reputation score increments on each successful withdrawal.

---

## Features

- **Permissionless membership** - Any principal meeting the minimum stake requirement may join without owner approval.
- **On-chain hypothesis registry** - Titles, descriptions, and IPFS / HTTPS reference URIs are stored directly in contract maps.
- **Sybil resistance via stake** - Voting rights are gated by locked STX, raising the cost of vote manipulation.
- **Anti-self-vote enforcement** - A submitter cannot upvote their own hypothesis.
- **One vote per member per hypothesis** - Duplicate votes are rejected at the map level.
- **Quorum enforcement** - Hypotheses that do not attract votes from at least 10% of current members receive zero allocation regardless of ranking.
- **Proportional funding distribution** - Allocation is computed as `(hypothesis votes / total round votes) * round budget`.
- **Leave-during-round protection** - Members cannot exit while a voting round is active, preventing stake-then-exit attacks.
- **Emergency circuit breaker** - The contract owner can close an active round instantly, returning the budget to the treasury.
- **Reputation scoring** - Each successful funding withdrawal increments the submitter's on-chain reputation score.
- **Open finalization** - Anyone may call `finalize-round` once the end block has passed; no single party controls distribution.
- **Public treasury** - Any principal can donate STX to the treasury to increase funding capacity.

---

## Architecture

```
Principals
  ├── Contract Owner  ── open-round, emergency-close-round, owner-withdraw-treasury
  ├── Members         ── join-dao, leave-dao, increase-stake,
  │                      submit-hypothesis, retract-hypothesis,
  │                      vote, withdraw-funding
  └── Public          ── fund-treasury, finalize-round, all read-only queries

Data Maps
  ├── members         { principal }  → stake, joined-at, rep-score, active
  ├── hypotheses      { id }         → submitter, title, description,
  │                                    reference-uri, funding-request,
  │                                    vote-count, allocated, withdrawn,
  │                                    submitted-at, round-id, active
  ├── votes           { voter, hypothesis-id } → voted-at
  └── rounds          { id }         → start-block, end-block, budget,
                                       distributed, finalized, hypothesis-ids

Data Vars
  ├── next-hypothesis-id  (auto-incrementing counter)
  ├── next-round-id       (auto-incrementing counter)
  ├── active-round-id     (0 = no active round)
  ├── total-members
  └── treasury-balance
```

---

## Contract Reference

### Constants

| Constant | Value | Description |
|---|---|---|
| `MIN-STAKE` | `u1000000` | Minimum micro-STX required to join (1 STX) |
| `MAX-TITLE-LEN` | `u80` | Maximum UTF-8 characters for a hypothesis title |
| `MAX-DESC-LEN` | `u500` | Maximum UTF-8 characters for a hypothesis description |
| `MAX-URI-LEN` | `u200` | Maximum ASCII characters for a reference URI |
| `MIN-ROUND-DURATION` | `u144` | Minimum voting window in blocks (approx. 1 day) |
| `QUORUM-PPT` | `u100` | Quorum in parts-per-thousand (10% of members must vote) |

---

### Public Functions

#### Membership

---

##### `join-dao`

```clarity
(join-dao (stake-amount uint))
```

Transfers `stake-amount` micro-STX from the caller to the contract and registers them as an active member. The stake is locked until `leave-dao` is called.

| Parameter | Type | Description |
|---|---|---|
| `stake-amount` | `uint` | Amount of micro-STX to stake. Must be >= `MIN-STAKE` (1,000,000). |

Returns `(ok true)` on success.

Errors: `ERR-INSUFFICIENT-STAKE`, `ERR-ALREADY-MEMBER`.

---

##### `leave-dao`

```clarity
(leave-dao)
```

Deactivates the caller's membership and returns their full staked balance. Cannot be called while a voting round is active.

Returns `(ok <stake-amount>)` — the micro-STX refunded.

Errors: `ERR-NOT-MEMBER`, `ERR-VOTING-OPEN`.

---

##### `increase-stake`

```clarity
(increase-stake (additional uint))
```

Adds `additional` micro-STX to the caller's existing stake. The caller must already be an active member.

| Parameter | Type | Description |
|---|---|---|
| `additional` | `uint` | Additional micro-STX to lock. Must be > 0. |

Returns `(ok true)` on success.

Errors: `ERR-NOT-MEMBER`, `ERR-INVALID-AMOUNT`.

---

#### Treasury

---

##### `fund-treasury`

```clarity
(fund-treasury (amount uint))
```

Transfers `amount` micro-STX from any caller into the contract treasury. Open to everyone — no membership required.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Micro-STX donation. Must be > 0. |

Returns `(ok true)` on success.

Errors: `ERR-INVALID-AMOUNT`.

---

#### Hypothesis Management

---

##### `submit-hypothesis`

```clarity
(submit-hypothesis
  (title         (string-utf8 80))
  (description   (string-utf8 500))
  (reference-uri (string-ascii 200))
  (funding-request uint))
```

Registers a new research hypothesis on-chain. The `reference-uri` should be a permanent link to the full proposal (e.g., an IPFS CID or HTTPS URL). Only active DAO members may submit.

| Parameter | Type | Description |
|---|---|---|
| `title` | `(string-utf8 80)` | Short name for the hypothesis. Max 80 characters. |
| `description` | `(string-utf8 500)` | Summary of the research question. Max 500 characters. |
| `reference-uri` | `(string-ascii 200)` | Link to the full proposal document. Max 200 characters. |
| `funding-request` | `uint` | Requested micro-STX payout if funded. Must be > 0. |

Returns `(ok <hypothesis-id>)` — the newly assigned ID.

Errors: `ERR-NOT-MEMBER`, `ERR-INVALID-AMOUNT`, `ERR-INVALID-PARAM`.

---

##### `retract-hypothesis`

```clarity
(retract-hypothesis (id uint))
```

Marks a hypothesis as inactive. Only the original submitter may retract, and only before the hypothesis has been assigned to a round.

| Parameter | Type | Description |
|---|---|---|
| `id` | `uint` | ID of the hypothesis to retract. |

Returns `(ok true)` on success.

Errors: `ERR-HYPOTHESIS-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-VOTING-OPEN`.

---

#### Voting Rounds

---

##### `open-round`

```clarity
(open-round
  (hypothesis-ids  (list 50 uint))
  (duration-blocks uint)
  (budget          uint))
```

Opens a new voting round. Only the contract owner may call this. At most one round may be active at a time. The specified `budget` is immediately deducted from the treasury and earmarked for distribution.

| Parameter | Type | Description |
|---|---|---|
| `hypothesis-ids` | `(list 50 uint)` | IDs of hypotheses to include. Max 50. Must be non-empty. |
| `duration-blocks` | `uint` | Voting window in blocks. Must be >= `MIN-ROUND-DURATION` (144). |
| `budget` | `uint` | Micro-STX to allocate for this round. Must be <= treasury balance. |

Returns `(ok <round-id>)` — the newly assigned round ID.

Errors: `ERR-NOT-OWNER`, `ERR-ROUND-ALREADY-ACTIVE`, `ERR-INVALID-PARAM`, `ERR-INVALID-AMOUNT`, `ERR-INSUFFICIENT-STAKE`.

---

##### `vote`

```clarity
(vote (hypothesis-id uint))
```

Casts an upvote for a hypothesis in the currently active round. Each member may vote at most once per hypothesis. Submitters cannot vote on their own hypotheses.

| Parameter | Type | Description |
|---|---|---|
| `hypothesis-id` | `uint` | ID of the hypothesis to upvote. |

Returns `(ok true)` on success.

Errors: `ERR-NOT-MEMBER`, `ERR-NO-ACTIVE-ROUND`, `ERR-VOTING-CLOSED`, `ERR-HYPOTHESIS-INACTIVE`, `ERR-SELF-VOTE`, `ERR-ALREADY-VOTED`, `ERR-HYPOTHESIS-NOT-FOUND`.

---

##### `finalize-round`

```clarity
(finalize-round)
```

Closes the active round after its `end-block` has passed and distributes the budget proportionally based on vote tallies. Can be called by any principal. Hypotheses that do not meet the quorum threshold receive zero allocation. Unallocated budget remains with the contract (accessible to the owner via `owner-withdraw-treasury`).

Returns `(ok <total-distributed>)` — total micro-STX allocated across all hypotheses.

Errors: `ERR-NO-ACTIVE-ROUND`, `ERR-ROUND-NOT-ENDED`, `ERR-ALREADY-FINALIZED`.

---

#### Funding Withdrawal

---

##### `withdraw-funding`

```clarity
(withdraw-funding (hypothesis-id uint))
```

Transfers the caller's allocated STX from a finalized round to their principal. Only the original submitter of the hypothesis may withdraw. Increments the submitter's on-chain reputation score by 1.

| Parameter | Type | Description |
|---|---|---|
| `hypothesis-id` | `uint` | ID of the hypothesis to withdraw funding for. |

Returns `(ok <amount-withdrawn>)` — micro-STX transferred.

Errors: `ERR-HYPOTHESIS-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-NOTHING-TO-WITHDRAW`, `ERR-ROUND-NOT-FOUND`, `ERR-VOTING-OPEN`.

---

#### Owner Utilities

---

##### `owner-withdraw-treasury`

```clarity
(owner-withdraw-treasury (amount uint))
```

Withdraws `amount` micro-STX from the treasury balance to the contract owner's address. Only the contract owner may call this.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Micro-STX to withdraw. Must be > 0 and <= current treasury balance. |

Returns `(ok <amount>)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-INVALID-AMOUNT`.

---

##### `emergency-close-round`

```clarity
(emergency-close-round)
```

Immediately terminates the active round without computing any allocations. The full round budget is returned to the treasury. Only the contract owner may call this. Use when a round must be halted due to an error in the hypothesis list or an unforeseen event.

Returns `(ok true)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-NO-ACTIVE-ROUND`, `ERR-ALREADY-FINALIZED`.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-member-info` | `(who principal)` | `(optional member-tuple)` | Full member record for a principal. |
| `get-hypothesis` | `(id uint)` | `(optional hypothesis-tuple)` | Full hypothesis record. |
| `get-round` | `(id uint)` | `(optional round-tuple)` | Full round record by ID. |
| `get-active-round` | none | `(optional round-tuple)` | Record for the currently active round, or `none`. |
| `get-active-round-id` | none | `uint` | ID of the active round; `0` if none. |
| `get-treasury-balance` | none | `uint` | Current unallocated treasury balance in micro-STX. |
| `get-total-members` | none | `uint` | Number of currently active members. |
| `get-next-hypothesis-id` | none | `uint` | Next hypothesis ID to be assigned. |
| `has-voted` | `(voter principal) (hypothesis-id uint)` | `bool` | Whether `voter` has cast a vote on `hypothesis-id`. |
| `get-vote-record` | `(voter principal) (hypothesis-id uint)` | `(optional vote-tuple)` | Vote record including `voted-at` block height. |
| `get-withdrawable` | `(hypothesis-id uint)` | `uint` | Micro-STX available for withdrawal on a hypothesis. |
| `get-contract-info` | none | `tuple` | Snapshot of all key contract parameters and state vars. |

---

### Error Codes

| Code | Constant | Trigger Condition |
|---|---|---|
| `u100` | `ERR-NOT-OWNER` | Caller is not the contract owner. |
| `u101` | `ERR-ALREADY-MEMBER` | Principal is already an active member. |
| `u102` | `ERR-NOT-MEMBER` | Principal is not an active member. |
| `u103` | `ERR-INSUFFICIENT-STAKE` | Stake below minimum or treasury below round budget. |
| `u104` | `ERR-HYPOTHESIS-NOT-FOUND` | No hypothesis exists for the given ID. |
| `u105` | `ERR-ALREADY-VOTED` | Member has already voted on this hypothesis. |
| `u106` | `ERR-VOTING-CLOSED` | Voting window has passed or hypothesis is not in active round. |
| `u107` | `ERR-VOTING-OPEN` | Operation requires no active round. |
| `u108` | `ERR-ROUND-NOT-FOUND` | No round exists for the given ID. |
| `u109` | `ERR-ROUND-ALREADY-ACTIVE` | A round is already active; only one allowed at a time. |
| `u110` | `ERR-NO-ACTIVE-ROUND` | No round is currently active. |
| `u111` | `ERR-INVALID-AMOUNT` | Amount is zero or exceeds available balance. |
| `u112` | `ERR-NOTHING-TO-WITHDRAW` | Allocated amount has already been fully withdrawn. |
| `u114` | `ERR-SELF-VOTE` | Submitter attempted to vote on their own hypothesis. |
| `u115` | `ERR-HYPOTHESIS-INACTIVE` | Hypothesis has been retracted or deactivated. |
| `u116` | `ERR-ALREADY-FINALIZED` | Round has already been finalized. |
| `u118` | `ERR-INVALID-PARAM` | String too long, list empty, or duration below minimum. |
| `u119` | `ERR-ROUND-NOT-ENDED` | `finalize-round` called before end block has passed. |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) v18+ (for Clarinet companion tooling, optional)
- [Git](https://git-scm.com/)

### Install Clarinet

**macOS (Homebrew)**

```bash
brew install clarinet
```

**Linux / WSL (pre-built binary)**

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64-glibc.tar.gz \
  | tar xz -C /usr/local/bin
```

**Windows (winget)**

```powershell
winget install HiroSystems.Clarinet
```

Verify the installation:

```bash
clarinet --version
```

### Clone and Initialize the Project

```bash
git clone <repository-url>
cd hypothesis-dao
```

If starting from scratch, initialize a new Clarinet project and place the contract source file under `contracts/`:

```bash
clarinet new hypothesis-dao
cd hypothesis-dao
cp /path/to/hypothesis-dao.clar contracts/hypothesis-dao.clar
```

### Project Structure

```
hypothesis-dao/
├── Clarinet.toml
├── contracts/
│   └── hypothesis-dao.clar
└── tests/
    └── hypothesis-dao_test.ts
```

### Clarinet.toml Configuration

Ensure `Clarinet.toml` includes the contract entry:

```toml
[project]
name = "hypothesis-dao"
authors = []

[contracts.hypothesis-dao]
path = "contracts/hypothesis-dao.clar"
clarity_version = 3
epoch = "3.0"
```

### Check the Contract

```bash
clarinet check
```

A successful check outputs no errors and confirms the contract passes static analysis.

---

## Deployment

### Local Development (REPL)

Launch an interactive Clarinet console with the contract deployed to a local simulated chain:

```bash
clarinet console
```

Within the console you can call any function directly:

```clarity
;; Fund the treasury
(contract-call? .hypothesis-dao fund-treasury u5000000)

;; Join the DAO
(contract-call? .hypothesis-dao join-dao u1000000)

;; Submit a hypothesis
(contract-call? .hypothesis-dao submit-hypothesis
  u"Dark matter density in dwarf galaxies"
  u"Investigate whether the mass-to-light ratios of isolated dwarf galaxies are consistent with cold dark matter predictions."
  "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"
  u2000000)
```

### Run Tests

```bash
clarinet test
```

### Testnet Deployment

1. Generate or import a Stacks testnet wallet using the [Hiro Wallet](https://wallet.hiro.so/) or the Stacks CLI.

2. Fund your testnet address using the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Configure your deployment plan. Create `deployments/testnet.yaml` (Clarinet generates a template via `clarinet deployments generate --testnet`):

```yaml
id: 0
name: testnet-deployment
network: testnet
stacks-node: "https://api.testnet.hiro.so"
bitcoin-node: "http://blockstack:blockstacksystem@bitcoind.testnet.stacks.co:18332"
plan:
  batches:
    - id: 0
      transactions:
        - contract-publish:
            contract-name: hypothesis-dao
            expected-sender: <YOUR-TESTNET-ADDRESS>
            cost: 10000
            path: contracts/hypothesis-dao.clar
            clarity-version: 3
```

4. Deploy:

```bash
clarinet deployments apply --testnet
```

5. Confirm deployment by searching the contract address in the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet Deployment

> Fund the deployer address with sufficient STX to cover transaction fees before proceeding.

1. Generate the mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review and edit `deployments/mainnet.yaml`, replacing the sender address with your mainnet principal.

3. Deploy:

```bash
clarinet deployments apply --mainnet
```

4. Verify the contract on the [Stacks Mainnet Explorer](https://explorer.hiro.so/).

---

## Usage Walkthrough

The following sequence illustrates a complete funding cycle from membership to withdrawal.

**Step 1 - Fund the treasury (any principal)**

```clarity
(contract-call? .hypothesis-dao fund-treasury u10000000)
```

**Step 2 - Members join**

```clarity
;; Alice joins with 2 STX
(contract-call? .hypothesis-dao join-dao u2000000)

;; Bob joins with 1 STX
(contract-call? .hypothesis-dao join-dao u1000000)
```

**Step 3 - Submit a hypothesis (Alice)**

```clarity
(contract-call? .hypothesis-dao submit-hypothesis
  u"CRISPR off-target effects in neuronal tissue"
  u"A systematic screen for off-target edits when deploying SpCas9 in post-mitotic neurons using long-read sequencing."
  "ipfs://QmXoypizjW3WknFiJnKLwHCnL72vedxjQkDDP1mXWo6uco"
  u3000000)
;; Returns (ok u1)
```

**Step 4 - Owner opens a round**

```clarity
(contract-call? .hypothesis-dao open-round (list u1) u144 u5000000)
;; Returns (ok u1)
```

**Step 5 - Bob votes**

```clarity
(contract-call? .hypothesis-dao vote u1)
;; Returns (ok true)
```

**Step 6 - After end-block passes, anyone finalizes**

```clarity
(contract-call? .hypothesis-dao finalize-round)
;; Returns (ok <distributed-amount>)
```

**Step 7 - Alice withdraws her allocation**

```clarity
(contract-call? .hypothesis-dao withdraw-funding u1)
;; Returns (ok <micro-stx-received>)
```

---

## Security Considerations

**Minimum stake requirement** - Setting `MIN-STAKE` to 1 STX raises the economic cost of registering large numbers of fake members to manipulate quorum thresholds.

**Leave-during-round lock** - Members cannot reclaim their stake while a voting round is open. This prevents an attacker from joining, voting, and immediately exiting to bypass stake-based accountability.

**Self-vote prohibition** - Submitters cannot vote on their own hypotheses, preventing a researcher from inflating their own vote count by joining with multiple wallets and distributing across themselves (though Sybil resistance via stake still applies).

**Single active round constraint** - Only one round may run at a time, keeping the allocation logic deterministic and preventing budget confusion across concurrent rounds.

**Quorum threshold** - A minimum of 10% of current members must vote on a hypothesis for it to receive any funding. This prevents a well-funded minority from quietly routing funds to low-visibility proposals.

**Integer division rounding** - Allocation arithmetic uses integer division, which can leave small amounts of STX unallocated in a round. These residual funds remain accessible to the owner via `owner-withdraw-treasury`.

**Owner privileges** - The contract owner can open rounds, perform emergency closes, and withdraw unallocated treasury funds. For production deployments, consider replacing the owner principal with a multisig or governance contract to eliminate single-point-of-control risk.

**No upgrade mechanism** - The contract has no proxy or upgrade path. Deployed logic is immutable. Audit thoroughly before mainnet deployment.

---

## License

This project is released under the [MIT License](LICENSE).