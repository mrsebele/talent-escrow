;; Talent Escrow - Decentralized Freelance Payment Protection
;; A secure milestone-based escrow system for freelancers and clients on Stacks

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-funded (err u105))
(define-constant err-already-approved (err u106))
(define-constant err-already-disputed (err u107))
(define-constant err-deadline-passed (err u108))
(define-constant err-deadline-not-passed (err u109))
(define-constant err-invalid-amount (err u110))
(define-constant err-invalid-deadline (err u111))
(define-constant err-dispute-period-active (err u112))
(define-constant err-no-dispute (err u113))
(define-constant err-transfer-failed (err u114))

;; Platform fee: 2.5%
(define-constant platform-fee-percent u250)
(define-constant fee-denominator u10000)

;; Dispute resolution period: 144 blocks (~24 hours)
(define-constant dispute-period u144)

;; Data Variables
(define-data-var contract-nonce uint u0)
(define-data-var total-platform-fees uint u0)
(define-data-var contract-paused bool false)

;; Data Maps
(define-map contracts
    uint
    {
        client: principal,
        freelancer: principal,
        amount: uint,
        deadline: uint,
        status: (string-ascii 20),
        funded: bool,
        client-approved: bool,
        freelancer-delivered: bool,
        disputed: bool,
        dispute-block: uint,
        arbiter: (optional principal),
        description: (string-utf8 256)
    }
)

(define-map milestones
    {contract-id: uint, milestone-id: uint}
    {
        description: (string-utf8 128),
        amount: uint,
        completed: bool,
        approved: bool
    }
)

(define-map contract-milestone-count
    uint
    uint
)

;; Read-only functions
(define-read-only (get-contract (contract-id uint))
    (map-get? contracts contract-id)
)

(define-read-only (get-milestone (contract-id uint) (milestone-id uint))
    (map-get? milestones {contract-id: contract-id, milestone-id: milestone-id})
)

(define-read-only (get-milestone-count (contract-id uint))
    (default-to u0 (map-get? contract-milestone-count contract-id))
)

(define-read-only (get-total-platform-fees)
    (var-get total-platform-fees)
)

(define-read-only (is-paused)
    (var-get contract-paused)
)

(define-read-only (calculate-fee (amount uint))
    (/ (* amount platform-fee-percent) fee-denominator)
)

(define-read-only (get-net-amount (amount uint))
    (- amount (calculate-fee amount))
)

;; Private helper functions
(define-private (is-client (contract-id uint) (caller principal))
    (match (map-get? contracts contract-id)
        contract-data (is-eq caller (get client contract-data))
        false
    )
)

(define-private (is-freelancer (contract-id uint) (caller principal))
    (match (map-get? contracts contract-id)
        contract-data (is-eq caller (get freelancer contract-data))
        false
    )
)

(define-private (is-arbiter (contract-id uint) (caller principal))
    (match (map-get? contracts contract-id)
        contract-data 
        (match (get arbiter contract-data)
            arbiter-principal (is-eq caller arbiter-principal)
            false
        )
        false
    )
)

;; Public functions

;; Create a new escrow contract
(define-public (create-contract 
    (freelancer principal) 
    (amount uint) 
    (deadline uint)
    (description (string-utf8 256))
)
    (let
        (
            (new-id (+ (var-get contract-nonce) u1))
        )
        ;; Validations
        (asserts! (not (var-get contract-paused)) err-invalid-status)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (> deadline stacks-block-height) err-invalid-deadline)
        (asserts! (not (is-eq tx-sender freelancer)) err-unauthorized)
        
        ;; Create contract
        (map-set contracts new-id
            {
                client: tx-sender,
                freelancer: freelancer,
                amount: amount,
                deadline: deadline,
                status: "created",
                funded: false,
                client-approved: false,
                freelancer-delivered: false,
                disputed: false,
                dispute-block: u0,
                arbiter: none,
                description: description
            }
        )
        
        (map-set contract-milestone-count new-id u0)
        (var-set contract-nonce new-id)
        (ok new-id)
    )
)

;; Fund the escrow contract
(define-public (fund-contract (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (not (get funded contract-data)) err-already-funded)
        (asserts! (is-eq (get status contract-data) "created") err-invalid-status)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? (get amount contract-data) tx-sender (as-contract tx-sender)))
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                funded: true,
                status: "funded"
            })
        )
        
        (ok true)
    )
)

;; Add milestone to contract
(define-public (add-milestone 
    (contract-id uint)
    (description (string-utf8 128))
    (amount uint)
)
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
            (current-count (get-milestone-count contract-id))
            (new-milestone-id (+ current-count u1))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (not (get funded contract-data)) err-already-funded)
        (asserts! (> amount u0) err-invalid-amount)
        
        ;; Add milestone
        (map-set milestones
            {contract-id: contract-id, milestone-id: new-milestone-id}
            {
                description: description,
                amount: amount,
                completed: false,
                approved: false
            }
        )
        
        (map-set contract-milestone-count contract-id new-milestone-id)
        (ok new-milestone-id)
    )
)

;; Freelancer marks work as delivered
(define-public (mark-delivered (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-freelancer contract-id tx-sender) err-unauthorized)
        (asserts! (get funded contract-data) err-invalid-status)
        (asserts! (not (get freelancer-delivered contract-data)) err-invalid-status)
        (asserts! (< stacks-block-height (get deadline contract-data)) err-deadline-passed)
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                freelancer-delivered: true,
                status: "delivered"
            })
        )
        
        (ok true)
    )
)

;; Client approves work and releases payment
(define-public (approve-and-release (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
            (amount (get amount contract-data))
            (fee (calculate-fee amount))
            (net-amount (- amount fee))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (get funded contract-data) err-invalid-status)
        (asserts! (get freelancer-delivered contract-data) err-invalid-status)
        (asserts! (not (get client-approved contract-data)) err-already-approved)
        (asserts! (not (get disputed contract-data)) err-already-disputed)
        
        ;; Transfer payment to freelancer
        (try! (as-contract (stx-transfer? net-amount tx-sender (get freelancer contract-data))))
        
        ;; Update platform fees
        (var-set total-platform-fees (+ (var-get total-platform-fees) fee))
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                client-approved: true,
                status: "completed"
            })
        )
        
        (ok net-amount)
    )
)

;; Client disputes the work
(define-public (raise-dispute (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (get funded contract-data) err-invalid-status)
        (asserts! (get freelancer-delivered contract-data) err-invalid-status)
        (asserts! (not (get disputed contract-data)) err-already-disputed)
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                disputed: true,
                dispute-block: stacks-block-height,
                status: "disputed"
            })
        )
        
        (ok true)
    )
)

;; Assign arbiter to disputed contract (owner only)
(define-public (assign-arbiter (contract-id uint) (arbiter principal))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (get disputed contract-data) err-no-dispute)
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                arbiter: (some arbiter)
            })
        )
        
        (ok true)
    )
)

;; Arbiter resolves dispute
(define-public (resolve-dispute 
    (contract-id uint) 
    (client-percentage uint)
)
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
            (amount (get amount contract-data))
            (fee (calculate-fee amount))
            (net-amount (- amount fee))
            (client-amount (/ (* net-amount client-percentage) u100))
            (freelancer-amount (- net-amount client-amount))
        )
        ;; Validations
        (asserts! (is-arbiter contract-id tx-sender) err-unauthorized)
        (asserts! (get disputed contract-data) err-no-dispute)
        (asserts! (<= client-percentage u100) err-invalid-amount)
        
        ;; Transfer to client if applicable
        (if (> client-amount u0)
            (try! (as-contract (stx-transfer? client-amount tx-sender (get client contract-data))))
            true
        )
        
        ;; Transfer to freelancer if applicable
        (if (> freelancer-amount u0)
            (try! (as-contract (stx-transfer? freelancer-amount tx-sender (get freelancer contract-data))))
            true
        )
        
        ;; Update platform fees
        (var-set total-platform-fees (+ (var-get total-platform-fees) fee))
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                status: "resolved"
            })
        )
        
        (ok {client-refund: client-amount, freelancer-payment: freelancer-amount})
    )
)

;; Client cancels unfunded contract
(define-public (cancel-contract (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (not (get funded contract-data)) err-invalid-status)
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                status: "cancelled"
            })
        )
        
        (ok true)
    )
)

;; Refund client if deadline passed and no delivery
(define-public (refund-expired (contract-id uint))
    (let
        (
            (contract-data (unwrap! (map-get? contracts contract-id) err-not-found))
            (amount (get amount contract-data))
        )
        ;; Validations
        (asserts! (is-client contract-id tx-sender) err-unauthorized)
        (asserts! (get funded contract-data) err-invalid-status)
        (asserts! (not (get freelancer-delivered contract-data)) err-invalid-status)
        (asserts! (>= stacks-block-height (get deadline contract-data)) err-deadline-not-passed)
        (asserts! (not (get disputed contract-data)) err-already-disputed)
        
        ;; Full refund to client (no fee on expired contracts)
        (try! (as-contract (stx-transfer? amount tx-sender (get client contract-data))))
        
        ;; Update contract
        (map-set contracts contract-id
            (merge contract-data {
                status: "refunded"
            })
        )
        
        (ok amount)
    )
)

;; Pause contract (owner only, emergency)
(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

;; Unpause contract (owner only)
(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

;; Withdraw platform fees (owner only)
(define-public (withdraw-platform-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get total-platform-fees)) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set total-platform-fees (- (var-get total-platform-fees) amount))
        
        (ok amount)
    )
)