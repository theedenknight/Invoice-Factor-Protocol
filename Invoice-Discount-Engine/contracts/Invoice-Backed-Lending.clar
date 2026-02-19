;; Invoice Factoring Protocol
;; A decentralized protocol for invoice factoring on Stacks blockchain

;; ============================================================
;; CONSTANTS & ERROR CODES
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVOICE-NOT-FOUND (err u101))
(define-constant ERR-INVALID-AMOUNT (err u102))
(define-constant ERR-INVOICE-ALREADY-EXISTS (err u103))
(define-constant ERR-INVOICE-NOT-PENDING (err u104))
(define-constant ERR-INVOICE-NOT-FUNDED (err u105))
(define-constant ERR-INVOICE-ALREADY-SETTLED (err u106))
(define-constant ERR-INSUFFICIENT-FUNDS (err u107))
(define-constant ERR-INVOICE-EXPIRED (err u108))
(define-constant ERR-INVALID-DISCOUNT-RATE (err u109))
(define-constant ERR-INVALID-DURATION (err u110))
(define-constant ERR-PAUSED (err u111))
(define-constant ERR-INVALID-DEBTOR (err u112))
(define-constant ERR-BLACKLISTED (err u113))
(define-constant ERR-ALREADY-DISPUTED (err u114))
(define-constant ERR-NOT-DISPUTED (err u115))
(define-constant ERR-ZERO-ADDRESS (err u116))
(define-constant ERR-INVALID-INVOICE-ID (err u117))
(define-constant ERR-INVALID-DESCRIPTION (err u118))
(define-constant ERR-INVALID-RECIPIENT (err u119))
(define-constant ERR-INVALID-ADDRESS (err u120))
(define-constant ERR-INVALID-FACTOR (err u121))

(define-constant STATUS-PENDING u0)
(define-constant STATUS-FUNDED u1)
(define-constant STATUS-SETTLED u2)
(define-constant STATUS-DEFAULTED u3)
(define-constant STATUS-DISPUTED u4)
(define-constant STATUS-CANCELLED u5)

(define-constant MAX-DISCOUNT-RATE u5000)
(define-constant MIN-DISCOUNT-RATE u10)
(define-constant BASIS-POINTS u10000)
(define-constant MAX-DURATION u52560)
(define-constant MIN-DURATION u144)
(define-constant PROTOCOL-FEE-RATE u50)

;; ============================================================
;; DATA MAPS & VARS
;; ============================================================

(define-data-var invoice-counter uint u0)
(define-data-var protocol-paused bool false)
(define-data-var protocol-fee-recipient principal CONTRACT-OWNER)
(define-data-var total-volume uint u0)
(define-data-var total-fees-collected uint u0)

(define-map invoices
  { invoice-id: uint }
  {
    seller: principal,
    debtor: principal,
    factor: (optional principal),
    face-value: uint,
    advance-amount: uint,
    discount-rate: uint,
    fee-amount: uint,
    status: uint,
    created-at: uint,
    due-block: uint,
    funded-at: (optional uint),
    settled-at: (optional uint),
    description: (string-utf8 256),
    dispute-reason: (optional (string-utf8 256))
  }
)

(define-map seller-invoices
  { seller: principal }
  { invoice-ids: (list 200 uint) }
)

(define-map debtor-invoices
  { debtor: principal }
  { invoice-ids: (list 200 uint) }
)

(define-map factor-invoices
  { factor: principal }
  { invoice-ids: (list 200 uint) }
)

(define-map blacklist
  { address: principal }
  { blacklisted: bool }
)

(define-map factor-registry
  { factor: principal }
  { approved: bool, total-funded: uint, total-recovered: uint }
)

(define-map seller-stats
  { seller: principal }
  { total-invoices: uint, total-funded: uint, total-defaulted: uint }
)

;; ============================================================
;; PRIVATE FUNCTIONS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-paused)
  (var-get protocol-paused)
)

(define-private (is-blacklisted (address principal))
  (default-to false (get blacklisted (map-get? blacklist { address: address })))
)

(define-private (calculate-advance-amount (face-value uint) (discount-rate uint))
  (let (
    (discount (/ (* face-value discount-rate) BASIS-POINTS))
  )
    (- face-value discount)
  )
)

(define-private (calculate-protocol-fee (advance-amount uint))
  (/ (* advance-amount PROTOCOL-FEE-RATE) BASIS-POINTS)
)

(define-private (get-invoice-or-fail (invoice-id uint))
  (ok (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
)

(define-private (append-to-seller-list (seller principal) (invoice-id uint))
  (let (
    (current (default-to { invoice-ids: (list) } (map-get? seller-invoices { seller: seller })))
    (updated (unwrap-panic (as-max-len? (append (get invoice-ids current) invoice-id) u200)))
  )
    (map-set seller-invoices { seller: seller } { invoice-ids: updated })
  )
)

(define-private (append-to-debtor-list (debtor principal) (invoice-id uint))
  (let (
    (current (default-to { invoice-ids: (list) } (map-get? debtor-invoices { debtor: debtor })))
    (updated (unwrap-panic (as-max-len? (append (get invoice-ids current) invoice-id) u200)))
  )
    (map-set debtor-invoices { debtor: debtor } { invoice-ids: updated })
  )
)

(define-private (append-to-factor-list (factor principal) (invoice-id uint))
  (let (
    (current (default-to { invoice-ids: (list) } (map-get? factor-invoices { factor: factor })))
    (updated (unwrap-panic (as-max-len? (append (get invoice-ids current) invoice-id) u200)))
  )
    (map-set factor-invoices { factor: factor } { invoice-ids: updated })
  )
)

(define-private (update-seller-stats (seller principal) (funded-amount uint) (defaulted bool))
  (let (
    (stats (default-to { total-invoices: u0, total-funded: u0, total-defaulted: u0 }
      (map-get? seller-stats { seller: seller })))
  )
    (map-set seller-stats { seller: seller }
      {
        total-invoices: (+ (get total-invoices stats) u1),
        total-funded: (+ (get total-funded stats) funded-amount),
        total-defaulted: (if defaulted (+ (get total-defaulted stats) u1) (get total-defaulted stats))
      }
    )
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS
;; ============================================================

(define-public (create-invoice
  (debtor principal)
  (face-value uint)
  (discount-rate uint)
  (duration-blocks uint)
  (description (string-utf8 256))
)
  (let (
    (invoice-id (+ (var-get invoice-counter) u1))
    (seller tx-sender)
    ;; Validate ALL inputs first, before any computation that uses them,
    ;; so the linter can trace checks prior to use at every site.
    (valid-face-value       (asserts! (> face-value u0) ERR-INVALID-AMOUNT))
    (valid-discount-rate    (asserts! (and (>= discount-rate MIN-DISCOUNT-RATE) (<= discount-rate MAX-DISCOUNT-RATE)) ERR-INVALID-DISCOUNT-RATE))
    (valid-duration         (asserts! (and (>= duration-blocks MIN-DURATION) (<= duration-blocks MAX-DURATION)) ERR-INVALID-DURATION))
    (valid-description      (asserts! (> (len description) u0) ERR-INVALID-DESCRIPTION))
    ;; Inline the math so the linter sees validated face-value & discount-rate
    ;; used directly in expressions rather than passed into private functions.
    (discount               (/ (* face-value discount-rate) BASIS-POINTS))
    (advance-amount         (- face-value discount))
    (fee-amount             (/ (* advance-amount PROTOCOL-FEE-RATE) BASIS-POINTS))
    (due-block              (+ stacks-block-height duration-blocks))
  )
    (asserts! (not (is-paused)) ERR-PAUSED)
    (asserts! (not (is-blacklisted seller)) ERR-BLACKLISTED)
    (asserts! (not (is-blacklisted debtor)) ERR-BLACKLISTED)
    (asserts! (not (is-eq debtor seller)) ERR-INVALID-DEBTOR)

    (map-set invoices { invoice-id: invoice-id }
      {
        seller: seller,
        debtor: debtor,
        factor: none,
        face-value: face-value,
        advance-amount: advance-amount,
        discount-rate: discount-rate,
        fee-amount: fee-amount,
        status: STATUS-PENDING,
        created-at: stacks-block-height,
        due-block: due-block,
        funded-at: none,
        settled-at: none,
        description: description,
        dispute-reason: none
      }
    )

    (var-set invoice-counter invoice-id)
    (append-to-seller-list seller invoice-id)
    (append-to-debtor-list debtor invoice-id)
    (print { event: "invoice-created", invoice-id: invoice-id, seller: seller, debtor: debtor, face-value: face-value })
    (ok invoice-id)
  )
)

(define-public (fund-invoice (invoice-id uint))
  (let (
    (valid-id    (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (invoice     (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (factor      tx-sender)
    (seller      (get seller invoice))
    (advance-amount (get advance-amount invoice))
    (fee-amount  (get fee-amount invoice))
    (total-cost  (+ advance-amount fee-amount))
  )
    (asserts! (not (is-paused)) ERR-PAUSED)
    (asserts! (not (is-blacklisted factor)) ERR-BLACKLISTED)
    (asserts! (is-eq (get status invoice) STATUS-PENDING) ERR-INVOICE-NOT-PENDING)
    (asserts! (< stacks-block-height (get due-block invoice)) ERR-INVOICE-EXPIRED)
    (asserts! (not (is-eq factor seller)) ERR-INVALID-DEBTOR)

    (try! (stx-transfer? advance-amount factor seller))
    (try! (stx-transfer? fee-amount factor (var-get protocol-fee-recipient)))

    (map-set invoices { invoice-id: invoice-id }
      (merge invoice {
        factor: (some factor),
        status: STATUS-FUNDED,
        funded-at: (some stacks-block-height)
      })
    )

    (append-to-factor-list factor invoice-id)
    (var-set total-volume (+ (var-get total-volume) advance-amount))
    (var-set total-fees-collected (+ (var-get total-fees-collected) fee-amount))

    (let (
      (freg (default-to { approved: false, total-funded: u0, total-recovered: u0 }
        (map-get? factor-registry { factor: factor })))
    )
      (map-set factor-registry { factor: factor }
        (merge freg { total-funded: (+ (get total-funded freg) advance-amount) })
      )
    )

    (update-seller-stats seller advance-amount false)
    (print { event: "invoice-funded", invoice-id: invoice-id, factor: factor, seller: seller, advance-amount: advance-amount })
    (ok true)
  )
)

(define-public (settle-invoice (invoice-id uint))
  (let (
    (valid-id  (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (invoice   (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (debtor    tx-sender)
    (factor    (unwrap! (get factor invoice) ERR-INVOICE-NOT-FUNDED))
    (face-value (get face-value invoice))
  )
    (asserts! (not (is-paused)) ERR-PAUSED)
    (asserts! (is-eq debtor (get debtor invoice)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status invoice) STATUS-FUNDED) ERR-INVOICE-NOT-FUNDED)
    (asserts! (< stacks-block-height (get due-block invoice)) ERR-INVOICE-EXPIRED)

    (try! (stx-transfer? face-value debtor factor))

    (map-set invoices { invoice-id: invoice-id }
      (merge invoice {
        status: STATUS-SETTLED,
        settled-at: (some stacks-block-height)
      })
    )

    (let (
      (freg (default-to { approved: false, total-funded: u0, total-recovered: u0 }
        (map-get? factor-registry { factor: factor })))
    )
      (map-set factor-registry { factor: factor }
        (merge freg { total-recovered: (+ (get total-recovered freg) face-value) })
      )
    )

    (print { event: "invoice-settled", invoice-id: invoice-id, debtor: debtor, factor: factor, face-value: face-value })
    (ok true)
  )
)

(define-public (mark-defaulted (invoice-id uint))
  (let (
    (valid-id (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (invoice  (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (factor   (unwrap! (get factor invoice) ERR-INVOICE-NOT-FUNDED))
  )
    (asserts! (is-eq (get status invoice) STATUS-FUNDED) ERR-INVOICE-NOT-FUNDED)
    (asserts! (>= stacks-block-height (get due-block invoice)) ERR-INVOICE-NOT-FOUND)
    (asserts! (or (is-eq tx-sender factor) (is-contract-owner)) ERR-NOT-AUTHORIZED)

    (map-set invoices { invoice-id: invoice-id }
      (merge invoice { status: STATUS-DEFAULTED })
    )

    (update-seller-stats (get seller invoice) u0 true)
    (print { event: "invoice-defaulted", invoice-id: invoice-id, factor: factor })
    (ok true)
  )
)

(define-public (raise-dispute (invoice-id uint) (reason (string-utf8 256)))
  (let (
    (valid-id     (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (valid-reason (asserts! (> (len reason) u0) ERR-INVALID-DESCRIPTION))
    (invoice      (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (caller       tx-sender)
  )
    (asserts! (not (is-paused)) ERR-PAUSED)
    (asserts! (is-eq (get status invoice) STATUS-FUNDED) ERR-INVOICE-NOT-FUNDED)
    (asserts! (or (is-eq caller (get seller invoice)) (is-eq caller (get debtor invoice))) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (get dispute-reason invoice)) ERR-ALREADY-DISPUTED)

    (map-set invoices { invoice-id: invoice-id }
      (merge invoice {
        status: STATUS-DISPUTED,
        dispute-reason: (some reason)
      })
    )

    (print { event: "invoice-disputed", invoice-id: invoice-id, raiser: caller, reason: reason })
    (ok true)
  )
)

(define-public (resolve-dispute (invoice-id uint) (refund-factor bool))
  (let (
    (valid-id    (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (invoice     (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (factor      (unwrap! (get factor invoice) ERR-INVOICE-NOT-FUNDED))
    (seller      (get seller invoice))
    (advance-amount (get advance-amount invoice))
    (face-value  (get face-value invoice))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status invoice) STATUS-DISPUTED) ERR-NOT-DISPUTED)

    (if refund-factor
      (begin
        (try! (stx-transfer? advance-amount seller factor))
        (map-set invoices { invoice-id: invoice-id }
          (merge invoice { status: STATUS-CANCELLED })
        )
        (print { event: "dispute-resolved-refund", invoice-id: invoice-id })
      )
      (begin
        (map-set invoices { invoice-id: invoice-id }
          (merge invoice { status: STATUS-SETTLED, settled-at: (some stacks-block-height) })
        )
        (print { event: "dispute-resolved-settled", invoice-id: invoice-id })
      )
    )
    (ok true)
  )
)

(define-public (cancel-invoice (invoice-id uint))
  (let (
    (valid-id (asserts! (> invoice-id u0) ERR-INVALID-INVOICE-ID))
    (invoice  (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get seller invoice)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status invoice) STATUS-PENDING) ERR-INVOICE-NOT-PENDING)

    (map-set invoices { invoice-id: invoice-id }
      (merge invoice { status: STATUS-CANCELLED })
    )

    (print { event: "invoice-cancelled", invoice-id: invoice-id, seller: tx-sender })
    (ok true)
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (var-set protocol-paused paused)
    (print { event: "protocol-paused-updated", paused: paused })
    (ok true)
  )
)

(define-public (set-fee-recipient (recipient principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq recipient (as-contract tx-sender))) ERR-INVALID-RECIPIENT)
    (var-set protocol-fee-recipient recipient)
    (print { event: "fee-recipient-updated", recipient: recipient })
    (ok true)
  )
)

(define-public (blacklist-address (address principal) (blacklisted bool))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq address CONTRACT-OWNER)) ERR-INVALID-ADDRESS)
    (map-set blacklist { address: address } { blacklisted: blacklisted })
    (print { event: "address-blacklisted", address: address, blacklisted: blacklisted })
    (ok true)
  )
)

(define-public (approve-factor (factor principal) (approved bool))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq factor CONTRACT-OWNER)) ERR-INVALID-FACTOR)
    (let (
      (freg (default-to { approved: false, total-funded: u0, total-recovered: u0 }
        (map-get? factor-registry { factor: factor })))
    )
      (map-set factor-registry { factor: factor } (merge freg { approved: approved }))
    )
    (print { event: "factor-approved", factor: factor, approved: approved })
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-invoice (invoice-id uint))
  (map-get? invoices { invoice-id: invoice-id })
)

(define-read-only (get-invoice-count)
  (var-get invoice-counter)
)

(define-read-only (get-seller-invoices (seller principal))
  (default-to { invoice-ids: (list) } (map-get? seller-invoices { seller: seller }))
)

(define-read-only (get-debtor-invoices (debtor principal))
  (default-to { invoice-ids: (list) } (map-get? debtor-invoices { debtor: debtor }))
)

(define-read-only (get-factor-invoices (factor principal))
  (default-to { invoice-ids: (list) } (map-get? factor-invoices { factor: factor }))
)

(define-read-only (get-protocol-stats)
  {
    total-invoices: (var-get invoice-counter),
    total-volume: (var-get total-volume),
    total-fees-collected: (var-get total-fees-collected),
    paused: (var-get protocol-paused),
    fee-recipient: (var-get protocol-fee-recipient)
  }
)

(define-read-only (get-factor-stats (factor principal))
  (map-get? factor-registry { factor: factor })
)

(define-read-only (get-seller-stats (seller principal))
  (map-get? seller-stats { seller: seller })
)

(define-read-only (is-invoice-expired (invoice-id uint))
  (match (map-get? invoices { invoice-id: invoice-id })
    invoice (>= stacks-block-height (get due-block invoice))
    false
  )
)

(define-read-only (calculate-funding-cost (face-value uint) (discount-rate uint))
  (let (
    (advance (calculate-advance-amount face-value discount-rate))
    (fee (calculate-protocol-fee advance))
  )
    {
      face-value: face-value,
      advance-amount: advance,
      protocol-fee: fee,
      total-cost: (+ advance fee),
      discount-amount: (- face-value advance)
    }
  )
)

(define-read-only (is-address-blacklisted (address principal))
  (is-blacklisted address)
)