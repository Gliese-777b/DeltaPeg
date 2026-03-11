;; DeltaPeg - Synthetic instrument for gaining exposure to inflation-protected
;; securities and real return benchmarks.
;;
;; Users deposit STX as collateral to mint synthetic TIPS-like tokens (dPEG).
;; An oracle provides the current inflation index (CPI) value.
;; The redemption value of dPEG tokens scales with the inflation index.
;; Positions can be liquidated if collateral ratio falls below the minimum.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-AUTHORIZED        (err u101))
(define-constant ERR-PAUSED                (err u102))
(define-constant ERR-ZERO-AMOUNT           (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u104))
(define-constant ERR-INSUFFICIENT-COLLAT   (err u105))
(define-constant ERR-POSITION-NOT-FOUND    (err u106))
(define-constant ERR-ALREADY-EXISTS        (err u107))
(define-constant ERR-PRICE-STALE           (err u108))
(define-constant ERR-BELOW-MIN-RATIO       (err u109))
(define-constant ERR-ABOVE-MIN-RATIO       (err u110))
(define-constant ERR-ORACLE-NOT-SET        (err u111))
(define-constant ERR-INVALID-PARAM         (err u112))
(define-constant ERR-LIQUIDATION-FAILED    (err u113))
(define-constant ERR-ZERO-SUPPLY           (err u114))

;; Precision: 6 decimal places (1_000_000 = 1.000000)
(define-constant PRECISION u1000000)

;; Default parameters
(define-constant DEFAULT-MIN-COLLAT-RATIO  u1500000)  ;; 150% in 6-decimal precision
(define-constant DEFAULT-LIQ-PENALTY       u100000)   ;; 10%  in 6-decimal precision
(define-constant DEFAULT-MINT-FEE          u3000)     ;; 0.3% in 6-decimal precision
(define-constant DEFAULT-REDEEM-FEE        u3000)     ;; 0.3% in 6-decimal precision
(define-constant DEFAULT-PRICE-VALIDITY    u144)      ;; ~1 day in blocks

;; Base CPI index (scaled by PRECISION) -- represents index = 1.000000 at launch
(define-constant BASE-CPI-INDEX            u1000000)

;; ---------------------------------------------------------------------------
;; Data variables
;; ---------------------------------------------------------------------------

(define-data-var contract-paused      bool  false)
(define-data-var oracle-address       (optional principal) none)
(define-data-var min-collat-ratio     uint  DEFAULT-MIN-COLLAT-RATIO)
(define-data-var liq-penalty          uint  DEFAULT-LIQ-PENALTY)
(define-data-var mint-fee             uint  DEFAULT-MINT-FEE)
(define-data-var redeem-fee           uint  DEFAULT-REDEEM-FEE)
(define-data-var price-validity-blocks uint DEFAULT-PRICE-VALIDITY)
(define-data-var protocol-fee-recipient (optional principal) none)

;; dPEG token state
(define-data-var dpeg-total-supply    uint  u0)

;; Treasury: accumulated protocol fees in uSTX
(define-data-var protocol-fees-collected uint u0)

;; Oracle state
(define-data-var last-cpi-index       uint  BASE-CPI-INDEX)
(define-data-var last-stx-price-usd   uint  u0)    ;; STX price in USD * PRECISION
(define-data-var last-oracle-block    uint  u0)

;; ---------------------------------------------------------------------------
;; Maps
;; ---------------------------------------------------------------------------

;; dPEG token balances
(define-map dpeg-balances
  { owner: principal }
  { balance: uint })

;; Collateral positions
(define-map positions
  { owner: principal }
  {
    collateral-ustx: uint,   ;; collateral in micro-STX
    dpeg-minted:     uint,   ;; dPEG tokens minted against this collateral
    open-block:      uint    ;; block when position was opened
  })

;; Allowances for dPEG token transfers
(define-map dpeg-allowances
  { owner: principal, spender: principal }
  { amount: uint })

;; ---------------------------------------------------------------------------
;; Read-only helpers
;; ---------------------------------------------------------------------------

(define-read-only (get-owner)
  CONTRACT-OWNER)

(define-read-only (is-paused)
  (var-get contract-paused))

(define-read-only (get-oracle)
  (var-get oracle-address))

(define-read-only (get-params)
  {
    min-collat-ratio:      (var-get min-collat-ratio),
    liq-penalty:           (var-get liq-penalty),
    mint-fee:              (var-get mint-fee),
    redeem-fee:            (var-get redeem-fee),
    price-validity-blocks: (var-get price-validity-blocks)
  })

(define-read-only (get-oracle-data)
  {
    cpi-index:       (var-get last-cpi-index),
    stx-price-usd:   (var-get last-stx-price-usd),
    last-block:      (var-get last-oracle-block)
  })

(define-read-only (get-total-supply)
  (var-get dpeg-total-supply))

(define-read-only (get-balance (account principal))
  (default-to u0 (get balance (map-get? dpeg-balances { owner: account }))))

(define-read-only (get-allowance (owner principal) (spender principal))
  (default-to u0
    (get amount (map-get? dpeg-allowances { owner: owner, spender: spender }))))

(define-read-only (get-position (account principal))
  (map-get? positions { owner: account }))

(define-read-only (get-protocol-fees)
  (var-get protocol-fees-collected))

;; Compute the current dPEG value in USD (scaled by PRECISION).
;; dPEG value = BASE-CPI-INDEX adjusted by current CPI ratio.
;; 1 dPEG at launch = $1.00 USD real-return unit.
;; current-value = PRECISION * current-cpi / BASE-CPI-INDEX
(define-read-only (dpeg-value-usd)
  (let ((cpi (var-get last-cpi-index)))
    (/ (* PRECISION cpi) BASE-CPI-INDEX)))

;; Compute collateral value in USD given amount of uSTX.
;; collat-usd = ustx * stx-price / PRECISION   (both scaled by PRECISION)
(define-read-only (collat-value-usd (ustx uint))
  (let ((price (var-get last-stx-price-usd)))
    (/ (* ustx price) PRECISION)))

;; Compute the collateralization ratio for a position (scaled by PRECISION).
;; ratio = collat-value-usd / (dpeg-minted * dpeg-value-usd) * PRECISION
(define-read-only (get-collat-ratio (account principal))
  (match (map-get? positions { owner: account })
    pos
      (let (
        (collat-usd  (collat-value-usd (get collateral-ustx pos)))
        (debt-usd    (/ (* (get dpeg-minted pos) (dpeg-value-usd)) PRECISION))
      )
        (if (> debt-usd u0)
          (some (/ (* collat-usd PRECISION) debt-usd))
          none))
    none))

;; Check whether oracle data is fresh
(define-read-only (oracle-is-fresh)
  (let (
    (last-block (var-get last-oracle-block))
    (validity   (var-get price-validity-blocks))
  )
    (and
      (> last-block u0)
      (<= (- stacks-block-height last-block) validity))))

;; Compute how many dPEG tokens can be minted for a given collateral (uSTX)
;; at the minimum collateralization ratio.
;; max-dpeg = collat-value-usd * PRECISION^2 / (min-ratio * dpeg-val)
(define-read-only (max-mintable-dpeg (ustx uint))
  (let (
    (collat-usd   (collat-value-usd ustx))
    (dpeg-val     (dpeg-value-usd))
    (min-ratio    (var-get min-collat-ratio))
  )
    (if (or (is-eq dpeg-val u0) (is-eq min-ratio u0))
      u0
      (/ (* collat-usd (* PRECISION PRECISION)) (* min-ratio dpeg-val)))))

;; ---------------------------------------------------------------------------
;; Internal helpers (private)
;; ---------------------------------------------------------------------------

(define-private (check-not-paused)
  (if (var-get contract-paused)
    ERR-PAUSED
    (ok true)))

(define-private (check-owner)
  (if (is-eq tx-sender CONTRACT-OWNER)
    (ok true)
    ERR-NOT-OWNER))

(define-private (check-oracle-fresh)
  (if (oracle-is-fresh)
    (ok true)
    ERR-PRICE-STALE))

(define-private (credit-dpeg (to principal) (amount uint))
  (let ((current (get-balance to)))
    (map-set dpeg-balances { owner: to } { balance: (+ current amount) })))

(define-private (debit-dpeg (from principal) (amount uint))
  (let ((current (get-balance from)))
    (asserts! (>= current amount) ERR-INSUFFICIENT-BALANCE)
    (map-set dpeg-balances { owner: from } { balance: (- current amount) })
    (ok true)))

;; ---------------------------------------------------------------------------
;; Admin functions
;; ---------------------------------------------------------------------------

(define-public (set-paused (paused bool))
  (begin
    (try! (check-owner))
    (var-set contract-paused paused)
    (ok paused)))

(define-public (set-oracle (addr principal))
  (begin
    (try! (check-owner))
    (var-set oracle-address (some addr))
    (ok addr)))

(define-public (set-fee-recipient (addr principal))
  (begin
    (try! (check-owner))
    (var-set protocol-fee-recipient (some addr))
    (ok addr)))

(define-public (set-min-collat-ratio (ratio uint))
  (begin
    (try! (check-owner))
    (asserts! (>= ratio PRECISION) ERR-INVALID-PARAM) ;; must be >= 100%
    (var-set min-collat-ratio ratio)
    (ok ratio)))

(define-public (set-liq-penalty (penalty uint))
  (begin
    (try! (check-owner))
    (asserts! (< penalty PRECISION) ERR-INVALID-PARAM) ;; must be < 100%
    (var-set liq-penalty penalty)
    (ok penalty)))

(define-public (set-mint-fee (fee uint))
  (begin
    (try! (check-owner))
    (asserts! (< fee PRECISION) ERR-INVALID-PARAM)
    (var-set mint-fee fee)
    (ok fee)))

(define-public (set-redeem-fee (fee uint))
  (begin
    (try! (check-owner))
    (asserts! (< fee PRECISION) ERR-INVALID-PARAM)
    (var-set redeem-fee fee)
    (ok fee)))

(define-public (set-price-validity (blocks uint))
  (begin
    (try! (check-owner))
    (asserts! (> blocks u0) ERR-INVALID-PARAM)
    (var-set price-validity-blocks blocks)
    (ok blocks)))

;; Withdraw accumulated protocol fees to the fee recipient
(define-public (withdraw-protocol-fees)
  (begin
    (try! (check-owner))
    (let (
      (amount    (var-get protocol-fees-collected))
      (recipient (unwrap! (var-get protocol-fee-recipient) ERR-NOT-AUTHORIZED))
    )
      (asserts! (> amount u0) ERR-ZERO-AMOUNT)
      (var-set protocol-fees-collected u0)
      (try! (stx-transfer? amount (as-contract tx-sender) recipient))
      (ok amount))))

;; ---------------------------------------------------------------------------
;; Oracle update
;; Only the designated oracle address may push price / CPI updates.
;; ---------------------------------------------------------------------------

(define-public (update-oracle
    (new-cpi-index uint)
    (new-stx-price-usd uint))
  (begin
    (try! (check-not-paused))
    (let ((oracle (unwrap! (var-get oracle-address) ERR-ORACLE-NOT-SET)))
      (asserts! (is-eq tx-sender oracle) ERR-NOT-AUTHORIZED))
    (asserts! (> new-cpi-index u0)       ERR-INVALID-PARAM)
    (asserts! (> new-stx-price-usd u0)   ERR-INVALID-PARAM)
    (var-set last-cpi-index     new-cpi-index)
    (var-set last-stx-price-usd new-stx-price-usd)
    (var-set last-oracle-block  stacks-block-height)
    (ok { cpi: new-cpi-index, stx-price: new-stx-price-usd })))

;; ---------------------------------------------------------------------------
;; Core protocol: open / manage / close positions
;; ---------------------------------------------------------------------------

;; Open a new collateral position and mint dPEG tokens.
;; collateral-ustx  - amount of uSTX to lock as collateral (sent with tx)
;; dpeg-to-mint     - number of dPEG tokens to mint (scaled by PRECISION)
(define-public (open-position (collateral-ustx uint) (dpeg-to-mint uint))
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (asserts! (> collateral-ustx u0) ERR-ZERO-AMOUNT)
    (asserts! (> dpeg-to-mint     u0) ERR-ZERO-AMOUNT)
    (asserts! (is-none (map-get? positions { owner: tx-sender })) ERR-ALREADY-EXISTS)

    ;; Transfer collateral from sender to contract
    (try! (stx-transfer? collateral-ustx tx-sender (as-contract tx-sender)))

    ;; Verify collateralization ratio
    (let (
      (collat-usd  (collat-value-usd collateral-ustx))
      (debt-usd    (/ (* dpeg-to-mint (dpeg-value-usd)) PRECISION))
      (min-ratio   (var-get min-collat-ratio))
      (fee-amount  (/ (* dpeg-to-mint (var-get mint-fee)) PRECISION))
      (net-minted  (- dpeg-to-mint fee-amount))
    )
      (asserts! (> debt-usd u0) ERR-ZERO-AMOUNT)
      ;; ratio = collat-usd * PRECISION / debt-usd >= min-ratio
      (asserts!
        (>= (/ (* collat-usd PRECISION) debt-usd) min-ratio)
        ERR-BELOW-MIN-RATIO)

      ;; Record position
      (map-set positions { owner: tx-sender }
        {
          collateral-ustx: collateral-ustx,
          dpeg-minted:     dpeg-to-mint,
          open-block:      stacks-block-height
        })

      ;; Mint dPEG to user (net of fee)
      (credit-dpeg tx-sender net-minted)
      ;; Mint fee portion to protocol (held as dPEG in contract's own balance)
      (credit-dpeg (as-contract tx-sender) fee-amount)

      ;; Update total supply
      (var-set dpeg-total-supply (+ (var-get dpeg-total-supply) dpeg-to-mint))

      (ok { collateral: collateral-ustx, minted: net-minted, fee: fee-amount }))))

;; Add more collateral to an existing position
(define-public (add-collateral (extra-ustx uint))
  (begin
    (try! (check-not-paused))
    (asserts! (> extra-ustx u0) ERR-ZERO-AMOUNT)
    (let ((pos (unwrap! (map-get? positions { owner: tx-sender }) ERR-POSITION-NOT-FOUND)))
      (try! (stx-transfer? extra-ustx tx-sender (as-contract tx-sender)))
      (map-set positions { owner: tx-sender }
        (merge pos { collateral-ustx: (+ (get collateral-ustx pos) extra-ustx) }))
      (ok (+ (get collateral-ustx pos) extra-ustx)))))

;; Mint additional dPEG against an existing position
(define-public (mint-more (dpeg-amount uint))
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (asserts! (> dpeg-amount u0) ERR-ZERO-AMOUNT)
    (let (
      (pos          (unwrap! (map-get? positions { owner: tx-sender }) ERR-POSITION-NOT-FOUND))
      (new-minted   (+ (get dpeg-minted pos) dpeg-amount))
      (collat-usd   (collat-value-usd (get collateral-ustx pos)))
      (new-debt-usd (/ (* new-minted (dpeg-value-usd)) PRECISION))
      (min-ratio    (var-get min-collat-ratio))
      (fee-amount   (/ (* dpeg-amount (var-get mint-fee)) PRECISION))
      (net-amount   (- dpeg-amount fee-amount))
    )
      (asserts! (> new-debt-usd u0) ERR-ZERO-AMOUNT)
      (asserts!
        (>= (/ (* collat-usd PRECISION) new-debt-usd) min-ratio)
        ERR-BELOW-MIN-RATIO)

      (map-set positions { owner: tx-sender }
        (merge pos { dpeg-minted: new-minted }))

      (credit-dpeg tx-sender net-amount)
      (credit-dpeg (as-contract tx-sender) fee-amount)
      (var-set dpeg-total-supply (+ (var-get dpeg-total-supply) dpeg-amount))
      (ok { minted: net-amount, fee: fee-amount }))))

;; Repay dPEG debt and optionally withdraw collateral
;; dpeg-to-repay      - amount of dPEG to burn
;; collat-to-withdraw - amount of uSTX to withdraw (0 = none)
(define-public (repay-and-withdraw (dpeg-to-repay uint) (collat-to-withdraw uint))
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (let (
      (pos          (unwrap! (map-get? positions { owner: tx-sender }) ERR-POSITION-NOT-FOUND))
      (cur-minted   (get dpeg-minted pos))
      (cur-collat   (get collateral-ustx pos))
    )
      (asserts! (<= dpeg-to-repay cur-minted)      ERR-INSUFFICIENT-BALANCE)
      (asserts! (<= collat-to-withdraw cur-collat)  ERR-INSUFFICIENT-COLLAT)

      (let (
        (new-minted  (- cur-minted dpeg-to-repay))
        (new-collat  (- cur-collat collat-to-withdraw))
        (min-ratio   (var-get min-collat-ratio))
      )
        ;; If there is remaining debt, check ratio after withdrawal
        (if (> new-minted u0)
          (let (
            (collat-usd  (collat-value-usd new-collat))
            (debt-usd    (/ (* new-minted (dpeg-value-usd)) PRECISION))
          )
            (asserts!
              (>= (/ (* collat-usd PRECISION) debt-usd) min-ratio)
              ERR-BELOW-MIN-RATIO))
          true)

        ;; Burn dPEG from sender
        (if (> dpeg-to-repay u0)
          (begin
            (try! (debit-dpeg tx-sender dpeg-to-repay))
            (var-set dpeg-total-supply (- (var-get dpeg-total-supply) dpeg-to-repay)))
          true)

        ;; Update position or close it
        (if (is-eq new-minted u0)
          (map-delete positions { owner: tx-sender })
          (map-set positions { owner: tx-sender }
            (merge pos { dpeg-minted: new-minted, collateral-ustx: new-collat })))

        ;; Return collateral to user
        (if (> collat-to-withdraw u0)
          (try! (as-contract (stx-transfer? collat-to-withdraw tx-sender tx-sender)))
          true)

        (ok { repaid: dpeg-to-repay, withdrawn: collat-to-withdraw })))))

;; Close position entirely: repay all debt and withdraw all collateral
(define-public (close-position)
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (let ((pos (unwrap! (map-get? positions { owner: tx-sender }) ERR-POSITION-NOT-FOUND)))
      (try! (repay-and-withdraw (get dpeg-minted pos) (get collateral-ustx pos)))
      (ok true))))

;; ---------------------------------------------------------------------------
;; Liquidation
;; Anyone may liquidate an under-collateralized position.
;; The liquidator repays some/all of the debt and receives collateral
;; at a discount (liq-penalty bonus).
;; ---------------------------------------------------------------------------

;; Compute liquidation amounts for a given position and repay amount.
(define-read-only (get-liquidation-amounts
    (account principal)
    (dpeg-repay uint))
  (match (map-get? positions { owner: account })
    pos
      (let (
        (dpeg-val    (dpeg-value-usd))
        (stx-price   (var-get last-stx-price-usd))
        (penalty     (var-get liq-penalty))
      )
        (if (or (is-eq dpeg-val u0) (is-eq stx-price u0))
          none
          (let (
            (repay-usd   (/ (* dpeg-repay dpeg-val) PRECISION))
            (seize-usd   (/ (* repay-usd (+ PRECISION penalty)) PRECISION))
            (seize-ustx  (/ (* seize-usd PRECISION) stx-price))
            (max-seize   (get collateral-ustx pos))
          )
            (some {
              collateral-to-seize: (if (> seize-ustx max-seize) max-seize seize-ustx),
              repay-value-usd:     repay-usd
            }))))
    none))

(define-public (liquidate (account principal) (dpeg-repay uint))
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (asserts! (> dpeg-repay u0) ERR-ZERO-AMOUNT)
    (asserts! (not (is-eq account tx-sender)) ERR-INVALID-PARAM)

    (let ((pos (unwrap! (map-get? positions { owner: account }) ERR-POSITION-NOT-FOUND)))
      (let (
        (collat-usd  (collat-value-usd (get collateral-ustx pos)))
        (debt-usd    (/ (* (get dpeg-minted pos) (dpeg-value-usd)) PRECISION))
        (min-ratio   (var-get min-collat-ratio))
      )
        (asserts! (> debt-usd u0) ERR-ZERO-SUPPLY)
        ;; Position must be under-collateralized
        (asserts!
          (< (/ (* collat-usd PRECISION) debt-usd) min-ratio)
          ERR-ABOVE-MIN-RATIO)

        (asserts! (<= dpeg-repay (get dpeg-minted pos)) ERR-INSUFFICIENT-BALANCE)

        (let (
          (liq-data   (unwrap! (get-liquidation-amounts account dpeg-repay) ERR-LIQUIDATION-FAILED))
          (seize-ustx (get collateral-to-seize liq-data))
          (new-minted (- (get dpeg-minted pos) dpeg-repay))
          (new-collat (- (get collateral-ustx pos) seize-ustx))
        )
          ;; Burn dPEG from liquidator
          (try! (debit-dpeg tx-sender dpeg-repay))
          (var-set dpeg-total-supply (- (var-get dpeg-total-supply) dpeg-repay))

          ;; Update or close position
          (if (is-eq new-minted u0)
            (map-delete positions { owner: account })
            (map-set positions { owner: account }
              (merge pos {
                dpeg-minted:     new-minted,
                collateral-ustx: new-collat
              })))

          ;; Transfer seized collateral to liquidator
          (try! (as-contract (stx-transfer? seize-ustx tx-sender tx-sender)))

          (ok {
            dpeg-burned:       dpeg-repay,
            collateral-seized: seize-ustx,
            remaining-minted:  new-minted,
            remaining-collat:  new-collat
          }))))))

;; ---------------------------------------------------------------------------
;; dPEG SIP-010-style token functions
;; ---------------------------------------------------------------------------

(define-public (transfer (amount uint) (sender principal) (recipient principal))
  (begin
    (try! (check-not-paused))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (or (is-eq tx-sender sender)
                  (>= (get-allowance sender tx-sender) amount))
              ERR-NOT-AUTHORIZED)
    (try! (debit-dpeg sender amount))
    (credit-dpeg recipient amount)
    ;; Reduce allowance if transfer was via approval (skip for max uint allowance)
    (if (and (not (is-eq tx-sender sender))
             (< (get-allowance sender tx-sender) u340282366920938463463374607431768211455))
      (map-set dpeg-allowances
        { owner: sender, spender: tx-sender }
        { amount: (- (get-allowance sender tx-sender) amount) })
      true)
    (ok true)))

(define-public (approve (spender principal) (amount uint))
  (begin
    (map-set dpeg-allowances
      { owner: tx-sender, spender: spender }
      { amount: amount })
    (ok true)))

(define-public (revoke-approval (spender principal))
  (begin
    (map-delete dpeg-allowances { owner: tx-sender, spender: spender })
    (ok true)))

;; ---------------------------------------------------------------------------
;; dPEG redemption for STX
;; Burn dPEG tokens in exchange for their current USD value in STX,
;; minus the redeem fee.
;; ---------------------------------------------------------------------------

(define-public (redeem-dpeg (amount uint))
  (begin
    (try! (check-not-paused))
    (try! (check-oracle-fresh))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)

    (let (
      (stx-price   (var-get last-stx-price-usd))
      (dpeg-val    (dpeg-value-usd))
      (fee-rate    (var-get redeem-fee))
    )
      (asserts! (> stx-price u0) ERR-PRICE-STALE)

      (let (
        (value-usd  (/ (* amount dpeg-val) PRECISION))
        (fee-usd    (/ (* value-usd fee-rate) PRECISION))
        (net-usd    (- value-usd fee-usd))
        (ustx-out   (/ (* net-usd PRECISION) stx-price))
        (fee-ustx   (/ (* fee-usd PRECISION) stx-price))
      )
        ;; Burn dPEG from sender
        (try! (debit-dpeg tx-sender amount))
        (var-set dpeg-total-supply (- (var-get dpeg-total-supply) amount))

        ;; Accumulate protocol fee
        (var-set protocol-fees-collected
          (+ (var-get protocol-fees-collected) fee-ustx))

        ;; Send STX to redeemer
        (try! (as-contract (stx-transfer? ustx-out tx-sender tx-sender)))

        (ok { dpeg-burned: amount, ustx-received: ustx-out, fee-ustx: fee-ustx })))))

;; ---------------------------------------------------------------------------
;; Emergency functions
;; ---------------------------------------------------------------------------

(define-public (emergency-pause)
  (begin
    (try! (check-owner))
    (var-set contract-paused true)
    (ok true)))

;; Allow owner to recover STX accidentally sent to the contract.
(define-public (recover-stx (amount uint) (recipient principal))
  (begin
    (try! (check-owner))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (ok amount)))
