# Index DTF Deprecation

Full deprecation of an Index DTF renders it permanently in **redemption-only mode** with no governance control and no upgrade path.

## Deprecation Actions

A single governance proposal should perform all of the following actions:

1. **`deprecateFolio()`** — sets `isDeprecated = true`, blocking minting, auctions, and rebalancing
2. **`revokeRole(REBALANCE_MANAGER, tradingTimelock)`** — removes basket management capability
3. **`revokeRole(AUCTION_LAUNCHER, ...)`** — removes all auction launcher addresses (one call per launcher)
4. **`revokeRole(DEFAULT_ADMIN_ROLE, ownerTimelock)`** — removes governance control from the Folio
5. **`renounceOwnership()`** on `FolioProxyAdmin` — permanently prevents contract upgrades

Folios below `6.0.0` need one more action at the front: **`setTVLFee(1e12)`**. Their `deprecateFolio()` only sets
the flag, so without it the Folio TVL fee keeps accruing to the fee recipients with nobody left to turn it off.
`1e12` is a 0.0001% annual fee, far below the DAO fee floor, so the fee recipients receive nothing and only the
floor accrues. From `6.0.0` on, `deprecateFolio()` zeroes the fee itself.

Do **not** use `setTVLFee(0)` below `6.0.0`. There, a zero TVL fee together with a zero DAO fee floor underflows in
fee accounting, and `redeem()` reverts from the next UTC day boundary on. The floor is set in the shared
`FolioDAOFeeRegistry`; if its owner ever zeroed the per-token floor of such a Folio, the registry could not undo it
(its setters call `distributeFees()` first) and a deprecated Folio has no admin or upgrade path left.

The admin role revocation must come after all Folio calls that require admin permissions. The ProxyAdmin renounce is separate from Folio role checks, but it should still be the final action because it permanently removes the upgrade path.

### Post-Deprecation State

- `isDeprecated = true` — minting, auctions, and rebalancing all blocked
- All roles revoked — no address holds `DEFAULT_ADMIN_ROLE`, `REBALANCE_MANAGER`, or `AUCTION_LAUNCHER`
- ProxyAdmin owner is `address(0)` — no further upgrades possible
- **Redeem still works** — holders can always redeem shares for underlying basket tokens
- **Unstake/withdraw still works** — stakers can still exit the StakingVault

## Generating Proposals

### Prerequisites

- [Foundry](https://book.getfoundry.sh/) installed (`cast` CLI)

### Script

```bash
bash script/deprecation/generate-deprecation-proposals.sh
```

This generates one Safe Transaction Builder JSON per DTF in `script/deprecation/proposals/`. Each file is a
single `propose()` call carrying every action for that DTF — one proposal per DTF, no follow-up round.

Pass symbols to regenerate only those files and leave the JSONs of proposals already onchain untouched:

```bash
bash script/deprecation/generate-deprecation-proposals.sh DFX DGI BGCI CLX
```

### Folio Version Caveats

The action set above targets Folio `4.0.0`+ (verified against `4.0.0` and `5.0.0` deployments). Folio `1.0.0`
has no `deprecateFolio()`; it exposes `killFolio()` (`0x60913997`) / `isKilled()` instead, so a generated
proposal would revert on execution. Check `folio.version()` before generating.

For `4.0.0` and `5.0.0` Folios, prefix the `generate_proposal` call with `DROP_TVL_FEE=1` so the proposal opens
with `setTVLFee(1e12)`.

### Adding a New DTF

Add a call to `generate_proposal` in the script:

```bash
generate_proposal "<SYMBOL>" "<CHAIN_ID>" \
  "<folio_address>" \
  "<owner_governor_address>" \
  "<owner_timelock_address>" \
  "<trading_timelock_address|none>" \
  "<proxy_admin_address>" \
  "<auction_launcher_1>" \
  "<auction_launcher_2>" \
  ...
```

**Finding the addresses:**

- **Folio** — the DTF token contract
- **Owner Governor** — the governor that controls the Folio's admin role
- **Owner Timelock** — `governor.timelock()`
- **Trading Timelock** — the address holding `REBALANCE_MANAGER` (or `"none"` if not applicable)
- **ProxyAdmin** — read from the ERC1967 admin storage slot:
  ```bash
  cast storage <folio_address> 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103 --rpc-url <rpc>
  ```
- **Auction Launchers** — all addresses holding `AUCTION_LAUNCHER` role on the Folio

### Output Format

Each JSON follows the [Safe Transaction Builder](https://help.safe.global/en/articles/40841-transaction-builder) format:

```json
{
  "version": "1.0",
  "chainId": "<chain_id>",
  "createdAt": <timestamp>,
  "meta": { "name": "Deprecate <SYMBOL>", "description": "..." },
  "transactions": [
    {
      "to": "<owner_governor>",
      "value": "0",
      "data": "<abi_encoded_propose_call>"
    }
  ]
}
```

The `data` field is an ABI-encoded `propose(address[],uint256[],bytes[],string)` call containing the deprecation actions.

## Submitting Proposals

1. Open the [Safe Transaction Builder](https://app.safe.global) for the appropriate chain
2. Upload the JSON file for the DTF
3. Verify the parsed calls match expected actions (use `cast 4byte-decode <data>` to decode)
4. Submit and sign the transaction
5. Vote on the proposal through the Governor
6. After the voting period + timelock delay, execute the proposal

### Re-submitting Expired Proposals

If a proposal expires (missed the voting deadline), append a suffix to the description (e.g., `"(2)"`) to generate a different proposal ID hash. The Governor rejects duplicate proposal IDs.

## Verifying Onchain

After execution, verify the deprecation state:

```bash
# Check deprecated flag
cast call <folio> "isDeprecated()(bool)" --rpc-url <rpc>

# Check all roles revoked
cast call <folio> "getRoleMemberCount(bytes32)(uint256)" 0x00 --rpc-url <rpc>
cast call <folio> "getRoleMemberCount(bytes32)(uint256)" 0x4ff6ae4d6a29e79ca45c6441bdc89b93878ac6118485b33c8baa3749fc3cb130 --rpc-url <rpc>
cast call <folio> "getRoleMemberCount(bytes32)(uint256)" 0x13ff1b2625181b311f257c723b5e6d366eb318b212d9dd694c48fcf227659df5 --rpc-url <rpc>

# Check ProxyAdmin ownership renounced
cast call <proxy_admin> "owner()(address)" --rpc-url <rpc>

# Check proposal state (7 = Executed)
cast call <governor> "state(uint256)(uint8)" <proposal_id> --rpc-url <rpc>
```

## Fork Tests

Each DTF is covered twice, once on either side of submission. Both suites run the generated JSON, so the
file you upload to the Safe is the file under test. Shared setup and post-conditions live in
`test/base/BaseDeprecationForkTest.sol`; the suites differ only in where the actions come from and who
executes them.

### 1. Before Submission (`test/DeprecationJsonFork.t.sol`)

Decodes the `propose()` calldata out of the generated JSON, checks the action set against live onchain
state, then executes those exact actions as the owner timelock. Run this before uploading to the Safe.

```bash
FORK_RPC_MAINNET="<archive_rpc>" \
  forge test --match-contract DeprecationJsonFork --evm-version cancun -vv
```

Beyond the shared post-conditions it asserts, against the JSON itself: the transaction targets the owner
governor on the right chain, every `revokeRole` names a role the account currently holds, the
`DEFAULT_ADMIN_ROLE` revoke is the last Folio action, and the ProxyAdmin `renounceOwnership()` closes the
proposal. Set `mustDropTvlFee` for Folios below `6.0.0`: the test then requires the leading `setTVLFee(1e12)`,
and after execution checks that the fee recipients accrue nothing and that redemption survives a zeroed fee floor. Pin `createSelectFork` to a recent block, since the DTF is still live.

### 2. Once Submitted (`test/DeprecationProposalFork.t.sol`)

Both entrypoints derive the proposal id from the actions via `hashProposal`, so nothing is hardcoded — if
the id resolves to a real proposal, the onchain payload matches the JSON byte for byte.

```bash
FORK_RPC_MAINNET="<archive_rpc>" \
  forge test --match-contract "DeprecationProposalFork|DeprecationLifecycleFork" --evm-version cancun -vv
```

**While still `Pending`** — `DeprecationLifecycleForkTest` drives the whole lifecycle: acquires voting power,
votes, waits out the voting period, queues, waits out the timelock, and executes. Extend it with `cfg`,
`governor`, `jsonPath`, `votingToken`, `renouncesProxyAdmin = true`, and pin the fork to a block **before the
voting snapshot** — voting power is obtained by dealing vault shares and delegating, which only counts if it
happens before the snapshot. Covers `DeprecationLifecycleFork_BED` and `_SMEL`. The vote is simulated;
the proposal, its actions, quorum and the timelock delay are real.

**Once `Queued`** — `DeprecationQueuedForkTest` asserts the state, warps past the ETA and executes. Mix it
with `DeprecationProposalForkFromJson` to source the actions from the JSON, and pin the fork to a block where
the proposal is queued but not yet executed. `DeprecationProposalFork_mvRWA` instead declares its actions
inline: it predates the single-proposal flow, so its onchain payload has no ProxyAdmin renounce.

Per-DTF addresses for pending deprecations live in `test/base/PendingDeprecations.sol`, shared by this suite
and the JSON one.

### Regression (`test/DeprecationFork.t.sol`)

Assembles the steps inline and pranks the owner timelock. Retained for the DTFs already deprecated onchain,
pinned to blocks before their proposals executed. New DTFs belong in the two suites above.

```bash
FORK_RPC_MAINNET="<archive_rpc>" FORK_RPC_BASE="<archive_rpc>" \
  forge test --match-contract DeprecationForkTest --evm-version cancun -vv
```

### What the Tests Verify

- `isDeprecated` set to `true`
- All role counts drop to zero (`DEFAULT_ADMIN_ROLE`, `REBALANCE_MANAGER`, `AUCTION_LAUNCHER`)
- **Redeem works** — 1 share redeemed; every token `toAssets` quotes a nonzero amount for must pay out
  (tokens quoted at zero are dust weights that floor away for a single share)
- **Mint blocked** — reverts with `Folio__FolioDeprecated`
- **Unstake/withdraw works** — StakingVault shares redeemed, lock claimed after the delay, underlying
  received. The lock id is read off the `LockCreated` event, since a vault shared by several DTFs holds
  too many locks to scan by index
- ProxyAdmin ownership renounced to `address(0)`

### Requirements

- **`--evm-version cancun`** — required because some basket tokens (e.g., ENA) use the `PUSH0` opcode which is not available in the default `paris` EVM version
- **Archive RPC endpoints** — the tests pin to historical blocks (before deprecation was executed), so standard RPCs that don't serve historical state will fail. Set `FORK_RPC_MAINNET` and `FORK_RPC_BASE` environment variables to archive node URLs (e.g., Alchemy)

## Reference

### Function Selectors

| Function                                      | Selector     |
| --------------------------------------------- | ------------ |
| `setTVLFee(uint256)`                          | `0x9fa0bba4` |
| `deprecateFolio()`                            | `0x7aeaafb3` |
| `revokeRole(bytes32,address)`                 | `0xd547741f` |
| `renounceOwnership()`                         | `0x715018a6` |
| `propose(address[],uint256[],bytes[],string)` | `0x7d5e81e2` |

### Role Hashes

| Role                 | Hash                                                                 |
| -------------------- | -------------------------------------------------------------------- |
| `DEFAULT_ADMIN_ROLE` | `0x0000000000000000000000000000000000000000000000000000000000000000` |
| `REBALANCE_MANAGER`  | `0x4ff6ae4d6a29e79ca45c6441bdc89b93878ac6118485b33c8baa3749fc3cb130` |
| `AUCTION_LAUNCHER`   | `0x13ff1b2625181b311f257c723b5e6d366eb318b212d9dd694c48fcf227659df5` |

### ERC1967 Admin Slot

```
0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103
```
