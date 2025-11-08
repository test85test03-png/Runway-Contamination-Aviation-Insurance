;; title: runway-friction-oracle
;; version: 1.0.0
;; summary: Oracle contract for ingesting and managing runway friction and weather data from METAR/TAF reports
;; description: Tracks braking action, precipitation type, temperature, and runway contamination levels to provide authoritative data for parametric insurance triggers

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-braking-action (err u101))
(define-constant err-invalid-precipitation (err u102))
(define-constant err-invalid-temperature (err u103))
(define-constant err-report-not-found (err u104))
(define-constant err-invalid-runway-id (err u105))
(define-constant err-invalid-visibility (err u106))

;; Braking action levels
(define-constant braking-good u4)
(define-constant braking-medium u3)
(define-constant braking-poor u2)
(define-constant braking-nil u1)

;; Precipitation types
(define-constant precip-none u0)
(define-constant precip-rain u1)
(define-constant precip-snow u2)
(define-constant precip-slush u3)
(define-constant precip-ice u4)
(define-constant precip-hail u5)

;; data vars
(define-data-var report-counter uint u0)
(define-data-var oracle-active bool true)

;; data maps
(define-map weather-reports
  { report-id: uint }
  {
    runway-id: (string-ascii 10),
    timestamp: uint,
    braking-action: uint,
    precipitation-type: uint,
    temperature-celsius: int,
    visibility-meters: uint,
    wind-speed-knots: uint,
    runway-condition-code: uint,
    reporter: principal,
    verified: bool
  }
)

(define-map runway-current-status
  { runway-id: (string-ascii 10) }
  {
    latest-report-id: uint,
    last-updated: uint,
    contamination-level: uint,
    operational-status: bool
  }
)

(define-map authorized-reporters
  { reporter: principal }
  { authorized: bool, reports-submitted: uint }
)

;; public functions

;; Initialize or update authorized reporter status
(define-public (set-authorized-reporter (reporter principal) (authorized bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-reporters
      { reporter: reporter }
      { authorized: authorized, reports-submitted: u0 }
    ))
  )
)

;; Submit weather report for a runway
(define-public (submit-weather-report
    (runway-id (string-ascii 10))
    (braking-action uint)
    (precipitation-type uint)
    (temperature-celsius int)
    (visibility-meters uint)
    (wind-speed-knots uint)
  )
  (let
    (
      (report-id (+ (var-get report-counter) u1))
      (current-time stacks-block-height)
      (reporter-info (default-to { authorized: false, reports-submitted: u0 }
        (map-get? authorized-reporters { reporter: tx-sender })))
      (condition-code (calculate-runway-condition braking-action precipitation-type))
    )
    (asserts! (get authorized reporter-info) err-owner-only)
    (asserts! (var-get oracle-active) err-owner-only)
    (asserts! (> (len runway-id) u0) err-invalid-runway-id)
    (asserts! (and (>= braking-action braking-nil) (<= braking-action braking-good)) err-invalid-braking-action)
    (asserts! (<= precipitation-type precip-hail) err-invalid-precipitation)
    (asserts! (and (>= temperature-celsius -50) (<= temperature-celsius 60)) err-invalid-temperature)
    (asserts! (<= visibility-meters u50000) err-invalid-visibility)
    
    ;; Store weather report
    (map-set weather-reports
      { report-id: report-id }
      {
        runway-id: runway-id,
        timestamp: current-time,
        braking-action: braking-action,
        precipitation-type: precipitation-type,
        temperature-celsius: temperature-celsius,
        visibility-meters: visibility-meters,
        wind-speed-knots: wind-speed-knots,
        runway-condition-code: condition-code,
        reporter: tx-sender,
        verified: true
      }
    )
    
    ;; Update runway status
    (map-set runway-current-status
      { runway-id: runway-id }
      {
        latest-report-id: report-id,
        last-updated: current-time,
        contamination-level: (calculate-contamination-level braking-action precipitation-type temperature-celsius),
        operational-status: (is-runway-operational braking-action visibility-meters)
      }
    )
    
    ;; Update reporter stats
    (map-set authorized-reporters
      { reporter: tx-sender }
      { authorized: true, reports-submitted: (+ (get reports-submitted reporter-info) u1) }
    )
    
    (var-set report-counter report-id)
    (ok report-id)
  )
)

;; Toggle oracle active status
(define-public (set-oracle-status (active bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set oracle-active active)
    (ok true)
  )
)

;; read only functions

;; Get specific weather report
(define-read-only (get-weather-report (report-id uint))
  (ok (map-get? weather-reports { report-id: report-id }))
)

;; Get current runway status
(define-read-only (get-runway-status (runway-id (string-ascii 10)))
  (ok (map-get? runway-current-status { runway-id: runway-id }))
)

;; Get latest report for a runway
(define-read-only (get-latest-runway-report (runway-id (string-ascii 10)))
  (match (map-get? runway-current-status { runway-id: runway-id })
    status (ok (map-get? weather-reports { report-id: (get latest-report-id status) }))
    (ok none)
  )
)

;; Check if reporter is authorized
(define-read-only (is-authorized-reporter (reporter principal))
  (match (map-get? authorized-reporters { reporter: reporter })
    info (ok (get authorized info))
    (ok false)
  )
)

;; Get total reports submitted
(define-read-only (get-total-reports)
  (ok (var-get report-counter))
)

;; Get oracle status
(define-read-only (get-oracle-status)
  (ok (var-get oracle-active))
)

;; private functions

;; Calculate runway condition code based on braking action and precipitation
(define-private (calculate-runway-condition (braking uint) (precip uint))
  (if (is-eq braking braking-nil)
    u0
    (if (is-eq braking braking-poor)
      (if (>= precip precip-slush) u1 u2)
      (if (is-eq braking braking-medium)
        (if (>= precip precip-snow) u3 u4)
        (if (is-eq precip precip-none) u6 u5)
      )
    )
  )
)

;; Calculate contamination level (0-100)
(define-private (calculate-contamination-level (braking uint) (precip uint) (temp int))
  (let
    (
      (base-level (if (is-eq braking braking-nil)
        u100
        (if (is-eq braking braking-poor)
          u75
          (if (is-eq braking braking-medium)
            u40
            u10
          )
        )
      ))
      (precip-factor (if (>= precip precip-slush) u20 u0))
      (temp-factor (if (<= temp 0) u15 u0))
    )
    (+ (+ base-level precip-factor) temp-factor)
  )
)

;; Determine if runway is operationally safe
(define-private (is-runway-operational (braking uint) (visibility uint))
  (and
    (>= braking braking-medium)
    (>= visibility u800)
  )
)

