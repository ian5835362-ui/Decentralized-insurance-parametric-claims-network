;; Decentralized Insurance Parametric Claims Network
;; Parametric Claims Processor Contract
;; Ingests sensor/oracle data, validates triggers, calculates payouts, and executes instant settlements

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-not-found (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-policy-expired (err u105))
(define-constant err-policy-inactive (err u106))
(define-constant err-already-claimed (err u107))
(define-constant err-trigger-not-met (err u108))

;; Policy status
(define-constant status-active u1)
(define-constant status-expired u2)
(define-constant status-claimed u3)
(define-constant status-cancelled u4)

;; Trigger types
(define-constant trigger-rainfall u1)
(define-constant trigger-temperature u2)
(define-constant trigger-wind-speed u3)
(define-constant trigger-flight-delay u4)

;; Data Variables
(define-data-var policy-nonce uint u0)
(define-data-var oracle-data-nonce uint u0)
(define-data-var claim-nonce uint u0)

;; Data Maps

;; Insurance policies
(define-map policies
  { policy-id: uint }
  {
    policyholder: principal,
    coverage-amount: uint,
    premium-paid: uint,
    trigger-type: uint,
    trigger-threshold: int,
    trigger-operator: (string-ascii 10),
    start-date: uint,
    end-date: uint,
    location: (string-ascii 100),
    status: uint,
    created-at: uint
  }
)

;; Oracle data feeds
(define-map oracle-data
  { data-id: uint }
  {
    oracle: principal,
    data-type: uint,
    value: int,
    location: (string-ascii 100),
    timestamp: uint,
    verified: bool
  }
)

;; Claims
(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    data-id: uint,
    payout-amount: uint,
    trigger-value: int,
    processed-at: uint,
    settled: bool
  }
)

;; Authorized oracles
(define-map authorized-oracles
  { oracle: principal }
  { authorized: bool, reputation: uint }
)

;; Policy funds reserve
(define-map policy-reserves
  { policy-id: uint }
  { reserve-amount: uint }
)

;; Policyholder balances
(define-map policyholder-balances
  { policyholder: principal }
  { balance: uint }
)

;; Public Functions

;; Create insurance policy
(define-public (create-policy
  (coverage-amount uint)
  (premium-amount uint)
  (trigger-type uint)
  (trigger-threshold int)
  (trigger-operator (string-ascii 10))
  (start-date uint)
  (end-date uint)
  (location (string-ascii 100)))
  (let
    (
      (policy-id (+ (var-get policy-nonce) u1))
    )
    (asserts! (> coverage-amount u0) err-invalid-amount)
    (asserts! (> premium-amount u0) err-invalid-amount)
    (asserts! (< start-date end-date) err-invalid-amount)
    (asserts! (>= (get-balance tx-sender) premium-amount) err-insufficient-funds)
    
    ;; Deduct premium from policyholder
    (try! (deduct-balance tx-sender premium-amount))
    
    ;; Create policy
    (map-set policies
      { policy-id: policy-id }
      {
        policyholder: tx-sender,
        coverage-amount: coverage-amount,
        premium-paid: premium-amount,
        trigger-type: trigger-type,
        trigger-threshold: trigger-threshold,
        trigger-operator: trigger-operator,
        start-date: start-date,
        end-date: end-date,
        location: location,
        status: status-active,
        created-at: stacks-block-height
      }
    )
    
    ;; Set reserve for policy
    (map-set policy-reserves
      { policy-id: policy-id }
      { reserve-amount: coverage-amount }
    )
    
    (var-set policy-nonce policy-id)
    (ok policy-id)
  )
)

;; Submit oracle data
(define-public (submit-oracle-data
  (data-type uint)
  (value int)
  (location (string-ascii 100)))
  (let
    (
      (data-id (+ (var-get oracle-data-nonce) u1))
    )
    (asserts! (is-authorized-oracle tx-sender) err-not-authorized)
    
    (map-set oracle-data
      { data-id: data-id }
      {
        oracle: tx-sender,
        data-type: data-type,
        value: value,
        location: location,
        timestamp: stacks-block-height,
        verified: true
      }
    )
    
    (var-set oracle-data-nonce data-id)
    (ok data-id)
  )
)

;; Process claim based on oracle data
(define-public (process-claim (policy-id uint) (data-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      (data (unwrap! (map-get? oracle-data { data-id: data-id }) err-not-found))
      (claim-id (+ (var-get claim-nonce) u1))
    )
    ;; Validate policy is active
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    
    ;; Validate policy period
    (asserts! (>= stacks-block-height (get start-date policy)) err-policy-inactive)
    (asserts! (<= stacks-block-height (get end-date policy)) err-policy-expired)
    
    ;; Validate data type matches policy trigger
    (asserts! (is-eq (get trigger-type policy) (get data-type data)) err-not-authorized)
    
    ;; Validate trigger condition
    (asserts! (check-trigger-condition 
                (get trigger-operator policy)
                (get value data)
                (get trigger-threshold policy)) err-trigger-not-met)
    
    ;; Calculate payout
    (let
      (
        (payout (calculate-payout policy data))
      )
      ;; Create claim record
      (map-set claims
        { claim-id: claim-id }
        {
          policy-id: policy-id,
          data-id: data-id,
          payout-amount: payout,
          trigger-value: (get value data),
          processed-at: stacks-block-height,
          settled: true
        }
      )
      
      ;; Update policy status
      (map-set policies
        { policy-id: policy-id }
        (merge policy { status: status-claimed })
      )
      
      ;; Execute payout
      (unwrap-panic (add-balance (get policyholder policy) payout))
      
      ;; Reduce reserve
      (map-set policy-reserves
        { policy-id: policy-id }
        { reserve-amount: u0 }
      )
      
      (var-set claim-nonce claim-id)
      (ok claim-id)
    )
  )
)

;; Authorize oracle
(define-public (authorize-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles
      { oracle: oracle }
      { authorized: true, reputation: u100 }
    )
    (ok true)
  )
)

;; Revoke oracle authorization
(define-public (revoke-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles
      { oracle: oracle }
      { authorized: false, reputation: u0 }
    )
    (ok true)
  )
)

;; Cancel policy
(define-public (cancel-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get policyholder policy)) err-not-authorized)
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    
    ;; Refund partial premium if cancelled before end date
    (let
      (
        (remaining-time (- (get end-date policy) stacks-block-height))
        (total-time (- (get end-date policy) (get start-date policy)))
        (refund-amount (/ (* (get premium-paid policy) remaining-time) total-time))
      )
      (unwrap-panic (add-balance tx-sender refund-amount))
    )
    
    (map-set policies
      { policy-id: policy-id }
      (merge policy { status: status-cancelled })
    )
    (ok true)
  )
)

;; Deposit funds
(define-public (deposit (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (unwrap-panic (add-balance tx-sender amount))
    (ok true)
  )
)

;; Withdraw funds
(define-public (withdraw (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get-balance tx-sender) amount) err-insufficient-funds)
    (unwrap-panic (deduct-balance tx-sender amount))
    (ok true)
  )
)

;; Private helper functions

;; Check if trigger condition is met
(define-private (check-trigger-condition (operator (string-ascii 10)) (actual-value int) (threshold int))
  (if (is-eq operator "less-than")
    (< actual-value threshold)
    (if (is-eq operator "greater-than")
      (> actual-value threshold)
      (if (is-eq operator "equals")
        (is-eq actual-value threshold)
        false
      )
    )
  )
)

;; Calculate payout amount
(define-private (calculate-payout (policy { policyholder: principal, coverage-amount: uint, premium-paid: uint, trigger-type: uint, trigger-threshold: int, trigger-operator: (string-ascii 10), start-date: uint, end-date: uint, location: (string-ascii 100), status: uint, created-at: uint }) 
                                 (data { oracle: principal, data-type: uint, value: int, location: (string-ascii 100), timestamp: uint, verified: bool }))
  (let
    (
      (deviation (if (> (get value data) (get trigger-threshold policy))
                    (- (get value data) (get trigger-threshold policy))
                    (- (get trigger-threshold policy) (get value data))))
      (severity-factor (/ (to-uint deviation) u10))
    )
    ;; Base payout is full coverage, can be adjusted based on severity
    (if (> severity-factor u5)
      (get coverage-amount policy)
      (/ (* (get coverage-amount policy) (+ severity-factor u1)) u6)
    )
  )
)

;; Add balance
(define-private (add-balance (user principal) (amount uint))
  (let
    (
      (current-balance (get-balance user))
    )
    (map-set policyholder-balances
      { policyholder: user }
      { balance: (+ current-balance amount) }
    )
    (ok true)
  )
)

;; Deduct balance
(define-private (deduct-balance (user principal) (amount uint))
  (let
    (
      (current-balance (get-balance user))
    )
    (asserts! (>= current-balance amount) err-insufficient-funds)
    (map-set policyholder-balances
      { policyholder: user }
      { balance: (- current-balance amount) }
    )
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

(define-read-only (get-oracle-data (data-id uint))
  (map-get? oracle-data { data-id: data-id })
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (is-authorized-oracle (oracle principal))
  (default-to false (get authorized (map-get? authorized-oracles { oracle: oracle })))
)

(define-read-only (get-balance (user principal))
  (default-to u0 (get balance (map-get? policyholder-balances { policyholder: user })))
)

(define-read-only (get-policy-reserve (policy-id uint))
  (default-to u0 (get reserve-amount (map-get? policy-reserves { policy-id: policy-id })))
)

(define-read-only (get-policy-nonce)
  (var-get policy-nonce)
)

(define-read-only (get-oracle-data-nonce)
  (var-get oracle-data-nonce)
)

(define-read-only (get-claim-nonce)
  (var-get claim-nonce)
)

;; title: parametric-claims-processor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

