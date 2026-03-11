# DeltaPeg

DeltaPeg is a synthetic instrument built on Stacks that gives users exposure to inflation-protected securities and real return benchmarks. Users deposit STX as collateral to mint dPEG tokens — synthetic TIPS-like instruments whose redemption value scales with a CPI (Consumer Price Index) oracle feed.

---

## Features

- **Inflation-indexed synthetic tokens**: dPEG tokens are pegged to a real-return unit of account that adjusts with the CPI index supplied by an oracle.
- **STX collateral positions**: Users lock STX to mint dPEG at a configurable minimum collateralization ratio (default 150%).
- **Oracle-driven pricing**: A designated oracle address pushes CPI and STX/USD price updates on-chain. Data freshness is enforced via a configurable block-window (default ~1 day).
- **Liquidation engine**: Under-collateralized positions can be liquidated by any third party, who repays dPEG debt and receives seized collateral at a discount equal to the liquidation penalty (default 10%).
- **Protocol fees**: A mint fee (default 0.3%) and redeem fee (default 0.3%) are collected in uSTX and held for the designated fee recipient.
- **SIP-010-style token interface**: dPEG supports `transfer`, `approve`, and `revoke-approval` for standard token interoperability.
- **Emergency controls**: The contract owner can pause all operations or recover STX accidentally sent to the contract.

---

## Contract Functions

### Admin

| Function | Parameters | Description |
|---|---|---|
| `set-paused` | `paused bool` | Pause or unpause the protocol. Owner only. |
| `set-oracle` | `addr principal` | Set the oracle address authorized to push price updates. Owner only. |
| `set-fee-recipient` | `addr principal` | Set the address that receives collected protocol fees. Owner only. |
| `set-min-collat-ratio` | `ratio uint` | Set the minimum collateralization ratio (scaled by 1,000,000; must be >= 1,000,000 i.e. 100%). Owner only. |
| `set-liq-penalty` | `penalty uint` | Set the liquidation penalty (scaled by 1,000,000; must be < 1,000,000 i.e. < 100%). Owner only. |
| `set-mint-fee` | `fee uint` | Set the fee charged on minting dPEG (scaled by 1,000,000). Owner only. |
| `set-redeem-fee` | `fee uint` | Set the fee charged on redeeming dPEG (scaled by 1,000,000). Owner only. |
| `set-price-validity` | `blocks uint` | Set how many blocks an oracle update remains valid. Owner only. |
| `withdraw-protocol-fees` | — | Transfer all accumulated protocol fees to the fee recipient. Owner only. |
| `emergency-pause` | — | Immediately pause the protocol. Owner only. |
| `recover-stx` | `amount uint`, `recipient principal` | Recover accidentally sent STX to a recipient. Owner only. |

### Oracle

| Function | Parameters | Description |
|---|---|---|
| `update-oracle` | `new-cpi-index uint`, `new-stx-price-usd uint` | Push a fresh CPI index and STX/USD price. Only callable by the designated oracle address. Both values must be greater than zero. |

### Core Protocol

| Function | Parameters | Description |
|---|---|---|
| `open-position` | `collateral-ustx uint`, `dpeg-to-mint uint` | Lock STX collateral and mint dPEG tokens. Fails if a position already exists for the caller, if oracle data is stale, or if the resulting collateralization ratio is below the minimum. A mint fee is deducted from the minted amount. |
| `add-collateral` | `extra-ustx uint` | Deposit additional STX into an existing position to improve the collateralization ratio. |
| `mint-more` | `dpeg-amount uint` | Mint additional dPEG against an existing position. Fails if the new ratio would fall below the minimum. |
| `repay-and-withdraw` | `dpeg-to-repay uint`, `collat-to-withdraw uint` | Burn dPEG to reduce debt and optionally withdraw STX collateral. Fails if the remaining ratio would fall below the minimum. Pass `0` for either parameter to skip that action. |
| `close-position` | — | Fully repay all dPEG debt and withdraw all STX collateral, closing the position. |

### Liquidation

| Function | Parameters | Description |
|---|---|---|
| `liquidate` | `account principal`, `dpeg-repay uint` | Liquidate an under-collateralized position. The caller burns `dpeg-repay` dPEG and receives the equivalent USD value of STX plus the liquidation penalty bonus. The position must be below the minimum collateralization ratio. A caller cannot liquidate their own position. |
| `get-liquidation-amounts` | `account principal`, `dpeg-repay uint` | Read-only preview of collateral to be seized and repay value in USD for a hypothetical liquidation. |

### dPEG Token

| Function | Parameters | Description |
|---|---|---|
| `transfer` | `amount uint`, `sender principal`, `recipient principal` | Transfer dPEG tokens from sender to recipient. Requires caller to be the sender or to have sufficient allowance. |
| `approve` | `spender principal`, `amount uint` | Grant a spender an allowance to transfer dPEG on the caller's behalf. |
| `revoke-approval` | `spender principal` | Remove a previously granted allowance. |
| `redeem-dpeg` | `amount uint` | Burn dPEG tokens and receive their current CPI-adjusted USD value denominated in STX, minus the redeem fee. |

### Read-Only

| Function | Parameters | Description |
|---|---|---|
| `get-owner` | — | Returns the contract owner principal. |
| `is-paused` | — | Returns whether the contract is currently paused. |
| `get-oracle` | — | Returns the current oracle principal, if set. |
| `get-params` | — | Returns current protocol parameters (ratios, fees, validity window). |
| `get-oracle-data` | — | Returns the latest CPI index, STX/USD price, and the block of the last oracle update. |
| `get-total-supply` | — | Returns total dPEG supply. |
| `get-balance` | `account principal` | Returns the dPEG balance of an account. |
| `get-allowance` | `owner principal`, `spender principal` | Returns the dPEG allowance granted by owner to spender. |
| `get-position` | `account principal` | Returns the collateral position for an account, if one exists. |
| `get-protocol-fees` | — | Returns accumulated protocol fees in uSTX. |
| `get-collat-ratio` | `account principal` | Returns the current collateralization ratio for a position, scaled by 1,000,000. |
| `dpeg-value-usd` | — | Returns the current USD value of 1 dPEG, scaled by 1,000,000, based on CPI index growth since launch. |
| `collat-value-usd` | `ustx uint` | Returns the USD value of a given uSTX amount using the current oracle price. |
| `max-mintable-dpeg` | `ustx uint` | Returns the maximum dPEG tokens mintable for a given uSTX amount at the minimum collateralization ratio. |
| `oracle-is-fresh` | — | Returns true if the last oracle update is within the validity window. |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | ERR-NOT-OWNER | Caller is not the contract owner. |
| u101 | ERR-NOT-AUTHORIZED | Caller is not authorized for this action. |
| u102 | ERR-PAUSED | Contract is paused. |
| u103 | ERR-ZERO-AMOUNT | Amount must be greater than zero. |
| u104 | ERR-INSUFFICIENT-BALANCE | Insufficient dPEG balance. |
| u105 | ERR-INSUFFICIENT-COLLAT | Insufficient collateral for withdrawal. |
| u106 | ERR-POSITION-NOT-FOUND | No position exists for this account. |
| u107 | ERR-ALREADY-EXISTS | A position already exists for this account. |
| u108 | ERR-PRICE-STALE | Oracle data is outside the validity window. |
| u109 | ERR-BELOW-MIN-RATIO | Collateralization ratio is below the minimum. |
| u110 | ERR-ABOVE-MIN-RATIO | Position is not under-collateralized (liquidation not allowed). |
| u111 | ERR-ORACLE-NOT-SET | No oracle address has been configured. |
| u112 | ERR-INVALID-PARAM | A parameter value is out of the acceptable range. |
| u113 | ERR-LIQUIDATION-FAILED | Liquidation amount calculation failed. |
| u114 | ERR-ZERO-SUPPLY | Debt is zero; operation is not valid. |

---

## Precision Model

All ratios, fees, prices, and token amounts use 6 decimal places of fixed-point precision, represented as integers scaled by `1,000,000`.

- `1,000,000` = 1.000000 (100% for ratios, $1.00 for prices)
- `1,500,000` = 1.500000 = 150% collateralization ratio
- `3,000` = 0.003000 = 0.3% fee
- `BASE-CPI-INDEX = 1,000,000` represents a CPI index of 1.0 at launch

dPEG value at any point in time:

```
dpeg_value_usd = PRECISION * current_cpi / BASE_CPI_INDEX
```

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) >= 2.0
- [Node.js](https://nodejs.org/) >= 18 (optional, for deployment scripts)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (optional)

### Setup

1. Clone the repository:

```
git clone https://github.com/your-org/deltapeg
cd deltapeg
```

2. Install Clarinet if not already installed:

```
brew install clarinet
```

Or using the installer script:

```
curl -sL https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin
```

3. Verify the setup:

```
clarinet check
```

---

## Testing

Run the full test suite:

```
clarinet test
```

Run a specific test file:

```
clarinet test tests/deltapeg_test.ts
```

Open an interactive console with the contract loaded:

```
clarinet console
```

---

## Deployment

### Testnet

1. Configure your deployer wallet in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your mnemonic here"
```

2. Deploy to testnet:

```
clarinet deployments apply --testnet
```

3. After deployment, initialize the protocol by calling admin functions in order:

   a. Set the oracle address:
   ```
   set-oracle <oracle-principal>
   ```

   b. Set the fee recipient:
   ```
   set-fee-recipient <recipient-principal>
   ```

   c. Optionally adjust protocol parameters:
   ```
   set-min-collat-ratio u1500000
   set-liq-penalty u100000
   set-mint-fee u3000
   set-redeem-fee u3000
   set-price-validity u144
   ```

   d. Have the oracle push the initial CPI index and STX price:
   ```
   update-oracle <cpi-index> <stx-price-usd>
   ```

### Mainnet

1. Configure your deployer wallet in `settings/Mainnet.toml`.

2. Generate and review the deployment plan:

```
clarinet deployments generate --mainnet
```

3. Apply the deployment:

```
clarinet deployments apply --mainnet
```

---

## Architecture Notes

- The contract holds all deposited STX collateral under `as-contract tx-sender`.
- Protocol fees accumulated from minting and redeeming are held in `protocol-fees-collected` (uSTX) and are separate from user collateral.
- The oracle must be a trusted off-chain service or multisig that regularly pushes CPI and STX/USD data. If the oracle goes stale beyond `price-validity-blocks`, minting, redeeming, and liquidations are blocked until a fresh update is provided.
- There is one position per principal. To open a second position, the existing one must be fully closed first.
- Liquidators must hold sufficient dPEG balance to cover the `dpeg-repay` amount before calling `liquidate`.

---

## License

MIT