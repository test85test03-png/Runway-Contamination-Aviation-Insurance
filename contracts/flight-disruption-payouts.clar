;; title: flight-disruption-payouts
;; version: 1.0.0
;; summary: Parametric insurance payout system for flight disruptions caused by runway contamination
;; description: Issues policies, manages premiums, and automatically triggers payouts when disruptions exceed baseline thresholds

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-insufficient-funds (err u301))
(define-constant err-policy-not-found (err u302))
(define-constant err-policy-expired (err u303))
(define-constant err-policy-inactive (err u304))
(define-constant err-invalid-premium (err u305))
(define-constant err-invalid-coverage (err u306))
(define-constant err-payout-already-claimed (err u307))
(define-constant err-threshold-not-met (err u308))
(define-constant err-unauthorized (err u309))

;; Policy status codes
(define-constant status-active u1)
(define-constant status-expired u2)
(define-constant status-claimed u3)
(define-constant status-cancelled u4)

;; Coverage tiers
(define-constant tier-basic u1)
(define-constant tier-standard u2)
(define-constant tier-premium u3)
(define-constant tier-enterprise u4)

;; data vars
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-payouts-distributed uint u0)
(define-data-var contract-reserve uint u0)

;; data maps
(define-map insurance-policies
  { policy-id: uint }
  {
    policyholder: principal,
    runway-id: (string-ascii 10),
    coverage-tier: uint,
    premium-paid: uint,
    coverage-amount: uint,
    baseline-disruptions: uint,
    start-block: uint,
    end-block: uint,
    status: uint,
    created-at: uint
  }
)

(define-map disruption-events
  { event-id: uint }
  {
    policy-id: uint,
    runway-id: (string-ascii 10),
    disruption-count: uint,
    contamination-level: uint,
    severity: uint,
    timestamp: uint,
    recorded-by: principal
  }
)

(define-map payout-claims
  { claim-id: uint }
  {
    policy-id: uint,
    event-id: uint,
    claimant: principal,
    disruptions-reported: uint,
    baseline-threshold: uint,
    excess-disruptions: uint,
    payout-amount: uint,
    claimed-at: uint,
    status: uint
  }
)

(define-map policyholder-stats
  { holder: principal }
  {
    total-policies: uint,
    active-policies: uint,
    total-claims: uint,
    total-payouts-received: uint
  }
)

;; public functions

;; Purchase insurance policy
(define-public (purchase-policy
    (runway-id (string-ascii 10))
    (coverage-tier uint)
    (baseline-disruptions uint)
    (duration-blocks uint)
  )
  (let
    (
      (policy-id (+ (var-get policy-counter) u1))
      (premium (calculate-premium coverage-tier duration-blocks baseline-disruptions))
      (coverage (calculate-coverage-amount coverage-tier))
      (current-block stacks-block-height)
      (holder-stats (default-to
        { total-policies: u0, active-policies: u0, total-claims: u0, total-payouts-received: u0 }
        (map-get? policyholder-stats { holder: tx-sender })
      ))
    )
    (asserts! (> (len runway-id) u0) err-policy-not-found)
    (asserts! (and (>= coverage-tier tier-basic) (<= coverage-tier tier-enterprise)) err-invalid-coverage)
    (asserts! (>= (stx-get-balance tx-sender) premium) err-insufficient-funds)
    
    ;; Transfer premium to contract
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    ;; Create policy
    (map-set insurance-policies
      { policy-id: policy-id }
      {
        policyholder: tx-sender,
        runway-id: runway-id,
        coverage-tier: coverage-tier,
        premium-paid: premium,
        coverage-amount: coverage,
        baseline-disruptions: baseline-disruptions,
        start-block: current-block,
        end-block: (+ current-block duration-blocks),
        status: status-active,
        created-at: current-block
      }
    )
    
    ;; Update stats
    (map-set policyholder-stats
      { holder: tx-sender }
      {
        total-policies: (+ (get total-policies holder-stats) u1),
        active-policies: (+ (get active-policies holder-stats) u1),
        total-claims: (get total-claims holder-stats),
        total-payouts-received: (get total-payouts-received holder-stats)
      }
    )
    
    (var-set policy-counter policy-id)
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
    (var-set contract-reserve (+ (var-get contract-reserve) premium))
    
    (ok policy-id)
  )
)

;; Record disruption event
(define-public (record-disruption
    (policy-id uint)
    (disruption-count uint)
    (contamination-level uint)
    (severity uint)
  )
  (let
    (
      (policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) err-policy-not-found))
      (event-id (+ (var-get claim-counter) u1))
    )
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    (asserts! (<= stacks-block-height (get end-block policy)) err-policy-expired)
    (asserts! (is-eq tx-sender (get policyholder policy)) err-unauthorized)
    
    ;; Record event
    (map-set disruption-events
      { event-id: event-id }
      {
        policy-id: policy-id,
        runway-id: (get runway-id policy),
        disruption-count: disruption-count,
        contamination-level: contamination-level,
        severity: severity,
        timestamp: stacks-block-height,
        recorded-by: tx-sender
      }
    )
    
    (ok event-id)
  )
)

;; Submit claim for payout
(define-public (submit-claim (policy-id uint) (event-id uint))
  (let
    (
      (policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) err-policy-not-found))
      (event (unwrap! (map-get? disruption-events { event-id: event-id }) err-policy-not-found))
      (claim-id (+ (var-get claim-counter) u1))
      (disruptions (get disruption-count event))
      (baseline (get baseline-disruptions policy))
      (excess (if (> disruptions baseline) (- disruptions baseline) u0))
      (payout (calculate-payout excess (get coverage-amount policy) (get severity event)))
      (holder-stats (unwrap! (map-get? policyholder-stats { holder: tx-sender }) err-unauthorized))
    )
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    (asserts! (is-eq (get policyholder policy) tx-sender) err-unauthorized)
    (asserts! (is-eq (get policy-id event) policy-id) err-policy-not-found)
    (asserts! (> excess u0) err-threshold-not-met)
    (asserts! (>= (var-get contract-reserve) payout) err-insufficient-funds)
    
    ;; Create claim
    (map-set payout-claims
      { claim-id: claim-id }
      {
        policy-id: policy-id,
        event-id: event-id,
        claimant: tx-sender,
        disruptions-reported: disruptions,
        baseline-threshold: baseline,
        excess-disruptions: excess,
        payout-amount: payout,
        claimed-at: stacks-block-height,
        status: status-claimed
      }
    )
    
    ;; Execute payout
    (try! (as-contract (stx-transfer? payout tx-sender (get policyholder policy))))
    
    ;; Update policy status
    (map-set insurance-policies
      { policy-id: policy-id }
      (merge policy { status: status-claimed })
    )
    
    ;; Update stats
    (map-set policyholder-stats
      { holder: tx-sender }
      {
        total-policies: (get total-policies holder-stats),
        active-policies: (- (get active-policies holder-stats) u1),
        total-claims: (+ (get total-claims holder-stats) u1),
        total-payouts-received: (+ (get total-payouts-received holder-stats) payout)
      }
    )
    
    (var-set claim-counter claim-id)
    (var-set total-payouts-distributed (+ (var-get total-payouts-distributed) payout))
    (var-set contract-reserve (- (var-get contract-reserve) payout))
    
    (ok claim-id)
  )
)

;; Cancel policy (owner only, for expired/invalid policies)
(define-public (cancel-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) err-policy-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    
    (map-set insurance-policies
      { policy-id: policy-id }
      (merge policy { status: status-cancelled })
    )
    
    (ok true)
  )
)

;; read only functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (ok (map-get? insurance-policies { policy-id: policy-id }))
)

;; Get disruption event
(define-read-only (get-disruption-event (event-id uint))
  (ok (map-get? disruption-events { event-id: event-id }))
)

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (ok (map-get? payout-claims { claim-id: claim-id }))
)

;; Get policyholder stats
(define-read-only (get-holder-stats (holder principal))
  (ok (map-get? policyholder-stats { holder: holder }))
)

;; Get contract stats
(define-read-only (get-contract-stats)
  (ok {
    total-policies: (var-get policy-counter),
    total-claims: (var-get claim-counter),
    total-premiums: (var-get total-premiums-collected),
    total-payouts: (var-get total-payouts-distributed),
    contract-reserve: (var-get contract-reserve)
  })
)

;; Check if policy is active
(define-read-only (is-policy-active (policy-id uint))
  (match (map-get? insurance-policies { policy-id: policy-id })
    policy (ok (and
      (is-eq (get status policy) status-active)
      (<= stacks-block-height (get end-block policy))
    ))
    (ok false)
  )
)

;; private functions

;; Calculate premium based on coverage tier and duration
(define-private (calculate-premium (tier uint) (duration uint) (baseline uint))
  (let
    (
      (base-rate (if (is-eq tier tier-enterprise)
        u10000000
        (if (is-eq tier tier-premium)
          u5000000
          (if (is-eq tier tier-standard)
            u2000000
            u1000000
          )
        )
      ))
      (duration-factor (/ duration u1000))
      (baseline-factor (if (< baseline u10) u150 u100))
    )
    (/ (* (* base-rate duration-factor) baseline-factor) u100)
  )
)

;; Calculate coverage amount based on tier
(define-private (calculate-coverage-amount (tier uint))
  (if (is-eq tier tier-enterprise)
    u100000000
    (if (is-eq tier tier-premium)
      u50000000
      (if (is-eq tier tier-standard)
        u20000000
        u10000000
      )
    )
  )
)

;; Calculate payout based on excess disruptions
(define-private (calculate-payout (excess uint) (coverage uint) (severity uint))
  (let
    (
      (base-payout (/ (* coverage excess) u100))
      (severity-multiplier (if (>= severity u4)
        u200
        (if (>= severity u3)
          u150
          (if (>= severity u2)
            u110
            u100
          )
        )
      ))
      (total (/ (* base-payout severity-multiplier) u100))
    )
    (if (> total coverage) coverage total)
  )
)

