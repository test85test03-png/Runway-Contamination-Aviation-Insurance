;; title: ops-impact-oracle
;; version: 1.0.0
;; summary: Oracle for modeling operational impact, closure and diversion probability by aircraft class
;; description: Calculates risk factors and operational impact severity based on runway conditions to support parametric insurance payouts

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-aircraft-class (err u201))
(define-constant err-invalid-contamination-level (err u202))
(define-constant err-assessment-not-found (err u203))
(define-constant err-invalid-runway-id (err u204))
(define-constant err-invalid-probability (err u205))

;; Aircraft class definitions
(define-constant class-light u1)
(define-constant class-medium u2)
(define-constant class-heavy u3)
(define-constant class-super-heavy u4)

;; Impact severity levels
(define-constant severity-none u0)
(define-constant severity-minimal u1)
(define-constant severity-moderate u2)
(define-constant severity-significant u3)
(define-constant severity-critical u4)

;; data vars
(define-data-var assessment-counter uint u0)
(define-data-var oracle-active bool true)
(define-data-var baseline-operations-per-hour uint u20)

;; data maps
(define-map impact-assessments
  { assessment-id: uint }
  {
    runway-id: (string-ascii 10),
    timestamp: uint,
    contamination-level: uint,
    braking-action: uint,
    visibility: uint,
    closure-probability: uint,
    diversion-probability: uint,
    impact-severity: uint,
    assessor: principal
  }
)

(define-map aircraft-class-risk
  { assessment-id: uint, aircraft-class: uint }
  {
    operational-capability: bool,
    diversion-probability: uint,
    delay-probability: uint,
    risk-score: uint
  }
)

(define-map runway-impact-summary
  { runway-id: (string-ascii 10) }
  {
    latest-assessment-id: uint,
    last-updated: uint,
    current-severity: uint,
    affected-operations-count: uint,
    total-assessments: uint
  }
)

(define-map authorized-assessors
  { assessor: principal }
  { authorized: bool, assessments-submitted: uint }
)

;; public functions

;; Authorize or revoke assessor status
(define-public (set-authorized-assessor (assessor principal) (authorized bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-assessors
      { assessor: assessor }
      { authorized: authorized, assessments-submitted: u0 }
    ))
  )
)

;; Submit operational impact assessment
(define-public (submit-impact-assessment
    (runway-id (string-ascii 10))
    (contamination-level uint)
    (braking-action uint)
    (visibility uint)
  )
  (let
    (
      (assessment-id (+ (var-get assessment-counter) u1))
      (current-time stacks-block-height)
      (assessor-info (default-to { authorized: false, assessments-submitted: u0 }
        (map-get? authorized-assessors { assessor: tx-sender })))
      (closure-prob (calculate-closure-probability contamination-level braking-action visibility))
      (diversion-prob (calculate-diversion-probability contamination-level braking-action))
      (severity (determine-impact-severity closure-prob diversion-prob))
    )
    (asserts! (get authorized assessor-info) err-owner-only)
    (asserts! (var-get oracle-active) err-owner-only)
    (asserts! (> (len runway-id) u0) err-invalid-runway-id)
    (asserts! (<= contamination-level u100) err-invalid-contamination-level)
    (asserts! (<= braking-action u4) err-invalid-aircraft-class)
    
    ;; Store impact assessment
    (map-set impact-assessments
      { assessment-id: assessment-id }
      {
        runway-id: runway-id,
        timestamp: current-time,
        contamination-level: contamination-level,
        braking-action: braking-action,
        visibility: visibility,
        closure-probability: closure-prob,
        diversion-probability: diversion-prob,
        impact-severity: severity,
        assessor: tx-sender
      }
    )
    
    ;; Calculate and store risk for each aircraft class
    (map-set aircraft-class-risk
      { assessment-id: assessment-id, aircraft-class: class-light }
      (calculate-aircraft-risk class-light contamination-level braking-action)
    )
    (map-set aircraft-class-risk
      { assessment-id: assessment-id, aircraft-class: class-medium }
      (calculate-aircraft-risk class-medium contamination-level braking-action)
    )
    (map-set aircraft-class-risk
      { assessment-id: assessment-id, aircraft-class: class-heavy }
      (calculate-aircraft-risk class-heavy contamination-level braking-action)
    )
    (map-set aircraft-class-risk
      { assessment-id: assessment-id, aircraft-class: class-super-heavy }
      (calculate-aircraft-risk class-super-heavy contamination-level braking-action)
    )
    
    ;; Update runway summary
    (let
      (
        (current-summary (default-to
          { latest-assessment-id: u0, last-updated: u0, current-severity: u0, affected-operations-count: u0, total-assessments: u0 }
          (map-get? runway-impact-summary { runway-id: runway-id })
        ))
        (affected-ops (calculate-affected-operations severity))
      )
      (map-set runway-impact-summary
        { runway-id: runway-id }
        {
          latest-assessment-id: assessment-id,
          last-updated: current-time,
          current-severity: severity,
          affected-operations-count: affected-ops,
          total-assessments: (+ (get total-assessments current-summary) u1)
        }
      )
    )
    
    ;; Update assessor stats
    (map-set authorized-assessors
      { assessor: tx-sender }
      { authorized: true, assessments-submitted: (+ (get assessments-submitted assessor-info) u1) }
    )
    
    (var-set assessment-counter assessment-id)
    (ok assessment-id)
  )
)

;; Update baseline operations per hour
(define-public (set-baseline-operations (ops-per-hour uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set baseline-operations-per-hour ops-per-hour)
    (ok true)
  )
)

;; Toggle oracle status
(define-public (set-oracle-status (active bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set oracle-active active)
    (ok true)
  )
)

;; read only functions

;; Get impact assessment by ID
(define-read-only (get-impact-assessment (assessment-id uint))
  (ok (map-get? impact-assessments { assessment-id: assessment-id }))
)

;; Get aircraft class risk for specific assessment
(define-read-only (get-aircraft-risk (assessment-id uint) (aircraft-class uint))
  (ok (map-get? aircraft-class-risk { assessment-id: assessment-id, aircraft-class: aircraft-class }))
)

;; Get runway impact summary
(define-read-only (get-runway-impact (runway-id (string-ascii 10)))
  (ok (map-get? runway-impact-summary { runway-id: runway-id }))
)

;; Check if assessor is authorized
(define-read-only (is-authorized-assessor (assessor principal))
  (match (map-get? authorized-assessors { assessor: assessor })
    info (ok (get authorized info))
    (ok false)
  )
)

;; Get total assessments count
(define-read-only (get-total-assessments)
  (ok (var-get assessment-counter))
)

;; Get baseline operations
(define-read-only (get-baseline-operations)
  (ok (var-get baseline-operations-per-hour))
)

;; Get oracle status
(define-read-only (get-oracle-status)
  (ok (var-get oracle-active))
)

;; private functions

;; Calculate closure probability (0-100)
(define-private (calculate-closure-probability (contamination uint) (braking uint) (visibility uint))
  (let
    (
      (base-prob (if (>= contamination u75)
        u80
        (if (>= contamination u50)
          u50
          (if (>= contamination u25)
            u20
            u5
          )
        )
      ))
      (braking-factor (if (<= braking u1) u20 (if (is-eq braking u2) u10 u0)))
      (visibility-factor (if (< visibility u800) u15 u0))
    )
    (if (> (+ (+ base-prob braking-factor) visibility-factor) u100)
      u100
      (+ (+ base-prob braking-factor) visibility-factor)
    )
  )
)

;; Calculate diversion probability (0-100)
(define-private (calculate-diversion-probability (contamination uint) (braking uint))
  (let
    (
      (base-prob (if (>= contamination u60)
        u70
        (if (>= contamination u40)
          u45
          (if (>= contamination u20)
            u15
            u5
          )
        )
      ))
      (braking-factor (if (<= braking u2) u15 u0))
    )
    (if (> (+ base-prob braking-factor) u100)
      u100
      (+ base-prob braking-factor)
    )
  )
)

;; Determine impact severity
(define-private (determine-impact-severity (closure-prob uint) (diversion-prob uint))
  (if (>= closure-prob u75)
    severity-critical
    (if (or (>= closure-prob u50) (>= diversion-prob u70))
      severity-significant
      (if (or (>= closure-prob u25) (>= diversion-prob u40))
        severity-moderate
        (if (or (>= closure-prob u10) (>= diversion-prob u15))
          severity-minimal
          severity-none
        )
      )
    )
  )
)

;; Calculate aircraft-specific risk
(define-private (calculate-aircraft-risk (aircraft-class uint) (contamination uint) (braking uint))
  (let
    (
      (class-multiplier (if (is-eq aircraft-class class-light)
        u150
        (if (is-eq aircraft-class class-medium)
          u100
          (if (is-eq aircraft-class class-heavy)
            u75
            u50
          )
        )
      ))
      (base-risk (/ (* contamination class-multiplier) u100))
      (braking-impact (if (<= braking u2) u30 u10))
      (total-risk (+ base-risk braking-impact))
      (can-operate (< total-risk u70))
      (div-prob (if can-operate (/ total-risk u2) u95))
      (delay-prob (if can-operate (/ total-risk u3) u80))
    )
    {
      operational-capability: can-operate,
      diversion-probability: div-prob,
      delay-probability: delay-prob,
      risk-score: total-risk
    }
  )
)

;; Calculate affected operations count
(define-private (calculate-affected-operations (severity uint))
  (let
    (
      (baseline (var-get baseline-operations-per-hour))
    )
    (if (is-eq severity severity-critical)
      baseline
      (if (is-eq severity severity-significant)
        (/ (* baseline u75) u100)
        (if (is-eq severity severity-moderate)
          (/ (* baseline u40) u100)
          (if (is-eq severity severity-minimal)
            (/ (* baseline u15) u100)
            u0
          )
        )
      )
    )
  )
)

