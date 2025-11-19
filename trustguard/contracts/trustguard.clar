;; TrustGuard - Advanced Decentralized Escrow Smart Contract
;; A production-ready escrow platform for secure P2P transactions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-amount (err u203))
(define-constant err-invalid-state (err u204))
(define-constant err-already-exists (err u205))
(define-constant err-expired (err u206))
(define-constant err-not-expired (err u207))
(define-constant err-insufficient-funds (err u208))
(define-constant err-invalid-arbiter (err u209))
(define-constant err-transfer-failed (err u210))
(define-constant err-contract-paused (err u211))
(define-constant err-invalid-fee (err u212))

;; Escrow States
(define-constant state-created u1)
(define-constant state-funded u2)
(define-constant state-completed u3)
(define-constant state-disputed u4)
(define-constant state-cancelled u5)
(define-constant state-refunded u6)

;; Fee Configuration (in basis points: 250 = 2.5%)
(define-constant platform-fee-bps u250)
(define-constant min-escrow-amount u1000000) ;; 1 STX minimum

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var escrow-counter uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var fee-recipient principal contract-owner)

;; Data Maps
(define-map escrows
    { escrow-id: uint }
    {
        buyer: principal,
        seller: principal,
        arbiter: (optional principal),
        amount: uint,
        fee-amount: uint,
        state: uint,
        created-at: uint,
        expiry-block: uint,
        description: (string-ascii 256),
        funded-at: (optional uint),
        completed-at: (optional uint)
    }
)

(define-map user-escrow-count
    { user: principal }
    { count: uint }
)

(define-map arbiter-reputation
    { arbiter: principal }
    { 
        total-cases: uint,
        resolved-cases: uint,
        rating-sum: uint
    }
)

(define-map authorized-arbiters principal bool)

;; Private Functions

(define-private (calculate-fee (amount uint))
    (/ (* amount platform-fee-bps) u10000)
)

(define-private (increment-user-count (user principal))
    (let (
        (current-count (default-to { count: u0 } (map-get? user-escrow-count { user: user })))
    )
        (map-set user-escrow-count 
            { user: user }
            { count: (+ (get count current-count) u1) }
        )
    )
)

;; Read-only Functions

(define-read-only (get-escrow (escrow-id uint))
    (map-get? escrows { escrow-id: escrow-id })
)

(define-read-only (get-user-escrow-count (user principal))
    (default-to { count: u0 } (map-get? user-escrow-count { user: user }))
)

(define-read-only (get-arbiter-reputation (arbiter principal))
    (map-get? arbiter-reputation { arbiter: arbiter })
)

(define-read-only (is-authorized-arbiter (arbiter principal))
    (default-to false (map-get? authorized-arbiters arbiter))
)

(define-read-only (get-total-escrows)
    (var-get escrow-counter)
)

(define-read-only (get-platform-stats)
    {
        total-escrows: (var-get escrow-counter),
        total-fees: (var-get total-fees-collected),
        contract-paused: (var-get contract-paused)
    }
)

(define-read-only (calculate-escrow-fee (amount uint))
    (ok (calculate-fee amount))
)

(define-read-only (is-escrow-expired (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
    )
        (ok (>= stacks-block-height (get expiry-block escrow)))
    )
)

(define-read-only (can-cancel-escrow (escrow-id uint) (caller principal))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
        (escrow-state (get state escrow))
    )
        (ok (and
            (is-eq caller (get buyer escrow))
            (is-eq escrow-state state-created)
            (>= stacks-block-height (get expiry-block escrow))
        ))
    )
)

;; Public Functions

(define-public (create-escrow
    (seller principal)
    (amount uint)
    (expiry-blocks uint)
    (description (string-ascii 256))
    (arbiter (optional principal))
)
    (let (
        (escrow-id (+ (var-get escrow-counter) u1))
        (fee (calculate-fee amount))
        (expiry-block (+ stacks-block-height expiry-blocks))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (> amount min-escrow-amount) err-invalid-amount)
        (asserts! (not (is-eq tx-sender seller)) err-unauthorized)
        (asserts! (> expiry-blocks u0) err-invalid-state)
        
        ;; Validate arbiter if provided
        (match arbiter
            arbiter-principal
                (asserts! (and 
                    (not (is-eq arbiter-principal tx-sender))
                    (not (is-eq arbiter-principal seller))
                    (is-authorized-arbiter arbiter-principal)
                ) err-invalid-arbiter)
            true
        )
        
        (map-set escrows
            { escrow-id: escrow-id }
            {
                buyer: tx-sender,
                seller: seller,
                arbiter: arbiter,
                amount: amount,
                fee-amount: fee,
                state: state-created,
                created-at: stacks-block-height,
                expiry-block: expiry-block,
                description: description,
                funded-at: none,
                completed-at: none
            }
        )
        
        (var-set escrow-counter escrow-id)
        (increment-user-count tx-sender)
        (increment-user-count seller)
        
        (ok escrow-id)
    )
)

(define-public (fund-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
        (total-amount (+ (get amount escrow) (get fee-amount escrow)))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-created) err-invalid-state)
        (asserts! (< stacks-block-height (get expiry-block escrow)) err-expired)
        
        ;; Transfer funds to contract
        (unwrap! (stx-transfer? total-amount tx-sender (as-contract tx-sender)) err-transfer-failed)
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { 
                state: state-funded,
                funded-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

(define-public (complete-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-funded) err-invalid-state)
        
        ;; Transfer amount to seller
        (unwrap! (as-contract (stx-transfer? (get amount escrow) tx-sender (get seller escrow))) err-transfer-failed)
        
        ;; Transfer fee to platform
        (unwrap! (as-contract (stx-transfer? (get fee-amount escrow) tx-sender (var-get fee-recipient))) err-transfer-failed)
        
        (var-set total-fees-collected (+ (var-get total-fees-collected) (get fee-amount escrow)))
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { 
                state: state-completed,
                completed-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

(define-public (dispute-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (or 
            (is-eq tx-sender (get buyer escrow))
            (is-eq tx-sender (get seller escrow))
        ) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-funded) err-invalid-state)
        (asserts! (is-some (get arbiter escrow)) err-invalid-arbiter)
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { state: state-disputed })
        )
        
        (ok true)
    )
)

(define-public (resolve-dispute
    (escrow-id uint)
    (buyer-percentage uint)
)
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
        (arbiter-opt (get arbiter escrow))
        (arbiter-principal (unwrap! arbiter-opt err-invalid-arbiter))
        (buyer-amount (/ (* (get amount escrow) buyer-percentage) u100))
        (seller-amount (- (get amount escrow) buyer-amount))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq tx-sender arbiter-principal) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-disputed) err-invalid-state)
        (asserts! (<= buyer-percentage u100) err-invalid-amount)
        
        ;; Transfer buyer's share
        (if (> buyer-amount u0)
            (unwrap! (as-contract (stx-transfer? buyer-amount tx-sender (get buyer escrow))) err-transfer-failed)
            true
        )
        
        ;; Transfer seller's share
        (if (> seller-amount u0)
            (unwrap! (as-contract (stx-transfer? seller-amount tx-sender (get seller escrow))) err-transfer-failed)
            true
        )
        
        ;; Transfer fee to platform
        (unwrap! (as-contract (stx-transfer? (get fee-amount escrow) tx-sender (var-get fee-recipient))) err-transfer-failed)
        
        (var-set total-fees-collected (+ (var-get total-fees-collected) (get fee-amount escrow)))
        
        ;; Update arbiter reputation
        (let (
            (rep (default-to 
                { total-cases: u0, resolved-cases: u0, rating-sum: u0 }
                (get-arbiter-reputation arbiter-principal)
            ))
        )
            (map-set arbiter-reputation
                { arbiter: arbiter-principal }
                {
                    total-cases: (+ (get total-cases rep) u1),
                    resolved-cases: (+ (get resolved-cases rep) u1),
                    rating-sum: (get rating-sum rep)
                }
            )
        )
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { 
                state: state-completed,
                completed-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

(define-public (cancel-expired-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-created) err-invalid-state)
        (asserts! (>= stacks-block-height (get expiry-block escrow)) err-not-expired)
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { state: state-cancelled })
        )
        
        (ok true)
    )
)

(define-public (refund-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (get-escrow escrow-id) err-not-found))
        (total-amount (+ (get amount escrow) (get fee-amount escrow)))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq tx-sender (get seller escrow)) err-unauthorized)
        (asserts! (is-eq (get state escrow) state-funded) err-invalid-state)
        
        ;; Refund to buyer
        (unwrap! (as-contract (stx-transfer? total-amount tx-sender (get buyer escrow))) err-transfer-failed)
        
        (map-set escrows
            { escrow-id: escrow-id }
            (merge escrow { state: state-refunded })
        )
        
        (ok true)
    )
)

;; Admin Functions

(define-public (add-authorized-arbiter (arbiter principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (not (is-authorized-arbiter arbiter)) err-already-exists)
        
        (map-set authorized-arbiters arbiter true)
        (ok true)
    )
)

(define-public (remove-authorized-arbiter (arbiter principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-authorized-arbiter arbiter) err-not-found)
        
        (map-delete authorized-arbiters arbiter)
        (ok true)
    )
)

(define-public (update-fee-recipient (new-recipient principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (var-set fee-recipient new-recipient)
        (ok true)
    )
)

(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (var-get contract-paused) err-contract-paused)
        
        (var-set contract-paused false)
        (ok true)
    )
)