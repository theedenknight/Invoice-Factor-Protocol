# Invoice Factoring Protocol

A decentralized invoice factoring protocol deployed on the Stacks blockchain. This contract enables sellers to submit invoices, factors (lenders) to fund them at a discount, and debtors to settle them upon payment.

---

## Table of Contents

1. [Overview](#overview)
2. [Roles](#roles)
3. [Invoice Lifecycle](#invoice-lifecycle)
4. [Constants and Configuration](#constants-and-configuration)
5. [Data Structures](#data-structures)
6. [Public Functions](#public-functions)
7. [Admin Functions](#admin-functions)
8. [Read-Only Functions](#read-only-functions)
9. [Error Codes](#error-codes)
10. [Fee Structure](#fee-structure)
11. [Security Considerations](#security-considerations)

---

## Overview

The Invoice Factoring Protocol allows businesses (sellers) to unlock liquidity from outstanding invoices by selling them at a discount to capital providers (factors). The debtor — the party who owes the invoice — repays the full face value to the factor at settlement. The protocol collects a small protocol fee on every funded invoice.

---

## Roles

**Seller** — The party who creates an invoice and receives an advance payment from the factor.

**Debtor** — The party obligated to pay the invoice. The debtor settles the full face value to the factor.

**Factor** — The capital provider who funds the invoice by paying the advance amount plus a protocol fee. The factor profits from the difference between the advance amount and the face value received at settlement.

**Contract Owner** — The deployer of the contract. Responsible for administrative actions including pausing the protocol, managing the blacklist, approving factors, and resolving disputes.

---

## Invoice Lifecycle

```
PENDING --> FUNDED --> SETTLED
                   --> DEFAULTED
                   --> DISPUTED --> SETTLED (dispute resolved in debtor's favor)
                               --> CANCELLED (dispute resolved in factor's favor)
PENDING --> CANCELLED (seller cancels before funding)
```

1. **Seller** calls `create-invoice` with debtor, face value, discount rate, duration, and description.
2. **Factor** calls `fund-invoice` to advance funds to the seller and pay the protocol fee.
3. **Debtor** calls `settle-invoice` to pay the full face value to the factor before the due block.
4. If the due block passes without settlement, the **factor** or **contract owner** may call `mark-defaulted`.
5. Either party may call `raise-dispute` if there is a disagreement. The **contract owner** resolves disputes via `resolve-dispute`.

---

## Constants and Configuration

| Constant | Value | Description |
|---|---|---|
| MIN-DISCOUNT-RATE | 10 | Minimum discount rate in basis points (0.1%) |
| MAX-DISCOUNT-RATE | 5000 | Maximum discount rate in basis points (50%) |
| BASIS-POINTS | 10000 | Denominator for rate calculations |
| MIN-DURATION | 144 | Minimum invoice duration in blocks (~1 day) |
| MAX-DURATION | 52560 | Maximum invoice duration in blocks (~1 year) |
| PROTOCOL-FEE-RATE | 50 | Protocol fee in basis points (0.5%) |

---

## Data Structures

### Invoice Record

Each invoice stores the following fields:

- `seller` — Principal that created the invoice
- `debtor` — Principal obligated to pay
- `factor` — Optional principal that funded the invoice
- `face-value` — Total amount the debtor must pay (in microSTX)
- `advance-amount` — Amount paid to the seller by the factor (face value minus discount)
- `discount-rate` — Rate used to calculate the discount, in basis points
- `fee-amount` — Protocol fee charged to the factor at funding time
- `status` — Current lifecycle status (0=PENDING, 1=FUNDED, 2=SETTLED, 3=DEFAULTED, 4=DISPUTED, 5=CANCELLED)
- `created-at` — Block height at creation
- `due-block` — Block height by which the invoice must be settled
- `funded-at` — Optional block height at funding
- `settled-at` — Optional block height at settlement
- `description` — UTF-8 string describing the invoice (max 256 characters)
- `dispute-reason` — Optional UTF-8 string with the dispute rationale

### Supporting Maps

- `seller-invoices` — Maps each seller to a list of their invoice IDs (max 200)
- `debtor-invoices` — Maps each debtor to a list of their invoice IDs (max 200)
- `factor-invoices` — Maps each factor to a list of their invoice IDs (max 200)
- `blacklist` — Tracks blacklisted addresses
- `factor-registry` — Tracks factor approval status, total funded, and total recovered
- `seller-stats` — Tracks per-seller invoice counts, total funded, and total defaults

---

## Public Functions

### `create-invoice`

```
(create-invoice debtor face-value discount-rate duration-blocks description)
```

Creates a new invoice in PENDING status. The caller becomes the seller.

**Parameters:**
- `debtor` — The principal who owes the invoice
- `face-value` — The full invoice amount in microSTX (must be greater than 0)
- `discount-rate` — Discount in basis points (between 10 and 5000)
- `duration-blocks` — Duration until due in blocks (between 144 and 52560)
- `description` — Non-empty UTF-8 description (max 256 characters)

**Validations:** Protocol must not be paused. Neither seller nor debtor may be blacklisted. Seller and debtor must be different principals.

**Returns:** `(ok invoice-id)` on success.

---

### `fund-invoice`

```
(fund-invoice invoice-id)
```

Funds a PENDING invoice. The caller becomes the factor. Transfers the advance amount to the seller and the protocol fee to the fee recipient.

**Validations:** Protocol must not be paused. Factor must not be blacklisted. Invoice must be in PENDING status and not yet expired. Factor and seller must be different principals.

**Returns:** `(ok true)` on success.

---

### `settle-invoice`

```
(settle-invoice invoice-id)
```

Settles a FUNDED invoice. Must be called by the debtor. Transfers the full face value from the debtor to the factor.

**Validations:** Protocol must not be paused. Caller must be the invoice debtor. Invoice must be in FUNDED status and not yet expired.

**Returns:** `(ok true)` on success.

---

### `mark-defaulted`

```
(mark-defaulted invoice-id)
```

Marks a FUNDED invoice as DEFAULTED after its due block has passed. Can be called by the factor or the contract owner.

**Validations:** Invoice must be in FUNDED status. Current block height must be at or past the due block. Caller must be the factor or contract owner.

**Returns:** `(ok true)` on success.

---

### `raise-dispute`

```
(raise-dispute invoice-id reason)
```

Raises a dispute on a FUNDED invoice. Can be called by the seller or the debtor. Transitions the invoice to DISPUTED status.

**Validations:** Protocol must not be paused. Invoice must be in FUNDED status. Caller must be the seller or debtor. Invoice must not already be disputed.

**Returns:** `(ok true)` on success.

---

### `resolve-dispute`

```
(resolve-dispute invoice-id refund-factor)
```

Resolves a DISPUTED invoice. Only the contract owner may call this function.

If `refund-factor` is `true`: the advance amount is transferred from the seller back to the factor and the invoice is marked CANCELLED.

If `refund-factor` is `false`: the invoice is marked SETTLED without an additional transfer (the debtor's obligation is considered discharged).

**Returns:** `(ok true)` on success.

---

### `cancel-invoice`

```
(cancel-invoice invoice-id)
```

Cancels a PENDING invoice. Only the seller may cancel their own invoice before it is funded.

**Returns:** `(ok true)` on success.

---

## Admin Functions

These functions are restricted to the contract owner.

### `set-paused`

```
(set-paused paused)
```

Pauses or unpauses the protocol. When paused, `create-invoice`, `fund-invoice`, `settle-invoice`, and `raise-dispute` are all blocked.

---

### `set-fee-recipient`

```
(set-fee-recipient recipient)
```

Updates the address that receives protocol fees. The recipient cannot be the contract itself.

---

### `blacklist-address`

```
(blacklist-address address blacklisted)
```

Adds or removes an address from the blacklist. The contract owner cannot be blacklisted.

---

### `approve-factor`

```
(approve-factor factor approved)
```

Registers or updates a factor's approved status in the factor registry. Note that approval status is tracked but not currently enforced as a gate on `fund-invoice`. The contract owner cannot be registered as a factor through this function.

---

## Read-Only Functions

| Function | Description |
|---|---|
| `get-invoice invoice-id` | Returns the full invoice record for a given ID |
| `get-invoice-count` | Returns the total number of invoices created |
| `get-seller-invoices seller` | Returns the list of invoice IDs for a seller |
| `get-debtor-invoices debtor` | Returns the list of invoice IDs for a debtor |
| `get-factor-invoices factor` | Returns the list of invoice IDs for a factor |
| `get-protocol-stats` | Returns total invoices, volume, fees collected, pause state, and fee recipient |
| `get-factor-stats factor` | Returns a factor's registry entry (approval, total funded, total recovered) |
| `get-seller-stats seller` | Returns a seller's stats (total invoices, total funded, total defaulted) |
| `is-invoice-expired invoice-id` | Returns true if the invoice's due block has passed |
| `calculate-funding-cost face-value discount-rate` | Returns a breakdown of advance amount, protocol fee, total cost, and discount amount for given inputs |
| `is-address-blacklisted address` | Returns true if the address is on the blacklist |

---

## Error Codes

| Code | Constant | Meaning |
|---|---|---|
| u100 | ERR-NOT-AUTHORIZED | Caller is not permitted to perform this action |
| u101 | ERR-INVOICE-NOT-FOUND | No invoice exists with the given ID |
| u102 | ERR-INVALID-AMOUNT | Face value must be greater than zero |
| u103 | ERR-INVOICE-ALREADY-EXISTS | Invoice ID collision (internal) |
| u104 | ERR-INVOICE-NOT-PENDING | Invoice is not in PENDING status |
| u105 | ERR-INVOICE-NOT-FUNDED | Invoice is not in FUNDED status or has no factor |
| u106 | ERR-INVOICE-ALREADY-SETTLED | Invoice has already been settled |
| u107 | ERR-INSUFFICIENT-FUNDS | Caller lacks sufficient STX balance |
| u108 | ERR-INVOICE-EXPIRED | Invoice has passed its due block |
| u109 | ERR-INVALID-DISCOUNT-RATE | Discount rate is outside the permitted range |
| u110 | ERR-INVALID-DURATION | Duration is outside the permitted range |
| u111 | ERR-PAUSED | Protocol is currently paused |
| u112 | ERR-INVALID-DEBTOR | Debtor and seller (or factor and seller) are the same principal |
| u113 | ERR-BLACKLISTED | Address is on the blacklist |
| u114 | ERR-ALREADY-DISPUTED | Invoice already has an open dispute |
| u115 | ERR-NOT-DISPUTED | Invoice is not in DISPUTED status |
| u116 | ERR-ZERO-ADDRESS | Reserved |
| u117 | ERR-INVALID-INVOICE-ID | Invoice ID must be greater than zero |
| u118 | ERR-INVALID-DESCRIPTION | Description or reason must be non-empty |
| u119 | ERR-INVALID-RECIPIENT | Fee recipient cannot be the contract itself |
| u120 | ERR-INVALID-ADDRESS | Address cannot be the contract owner (blacklist) |
| u121 | ERR-INVALID-FACTOR | Factor cannot be the contract owner (registry) |

---

## Fee Structure

When a factor funds an invoice, two transfers occur:

1. `advance-amount` is sent to the seller.
2. `fee-amount` (the protocol fee) is sent to the fee recipient.

**Advance Amount Calculation:**

```
discount = face_value * discount_rate / 10000
advance_amount = face_value - discount
```

**Protocol Fee Calculation:**

```
fee_amount = advance_amount * 50 / 10000   (0.5% of advance amount)
```

**Total cost to factor at funding time:**

```
total_cost = advance_amount + fee_amount
```

**Factor profit at settlement:**

```
profit = face_value - total_cost
       = face_value - advance_amount - fee_amount
```

---