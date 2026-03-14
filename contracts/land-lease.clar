;; Land Leasing System Smart Contract
;; Manages property registration, lease agreements, and rental payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-params (err u104))
(define-constant err-property-unavailable (err u105))
(define-constant err-lease-inactive (err u106))
(define-constant err-payment-failed (err u107))
(define-constant err-lease-expired (err u108))
(define-constant err-insufficient-payment (err u109))

;; Data Variables
(define-data-var property-counter uint u0)
(define-data-var lease-counter uint u0)
(define-data-var payment-counter uint u0)

;; Data Maps

;; Properties: tracks all registered land parcels
(define-map properties
  { property-id: uint }
  {
    owner: principal,
    size-sqm: uint,
    location-hash: (string-ascii 64),
    is-available: bool,
    created-at: uint
  }
)

;; Leases: stores all lease agreements
(define-map leases
  { lease-id: uint }
  {
    property-id: uint,
    landlord: principal,
    tenant: principal,
    monthly-rent: uint,
    security-deposit: uint,
    start-block: uint,
    end-block: uint,
    payment-interval: uint,
    total-paid: uint,
    last-payment-block: uint,
    is-active: bool,
    terminated-at: (optional uint)
  }
)

;; Payments: records all rental payments
(define-map payments
  { payment-id: uint }
  {
    lease-id: uint,
    payer: principal,
    amount: uint,
    payment-block: uint,
    payment-period: uint
  }
)

;; Property ownership lookup
(define-map property-by-owner
  { owner: principal, property-id: uint }
  { exists: bool }
)

;; Tenant active leases
(define-map tenant-leases
  { tenant: principal, lease-id: uint }
  { is-active: bool }
)

;; Read-only functions

(define-read-only (get-property (property-id uint))
  (map-get? properties { property-id: property-id })
)

(define-read-only (get-lease (lease-id uint))
  (map-get? leases { lease-id: lease-id })
)

(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-property-count)
  (ok (var-get property-counter))
)

(define-read-only (get-lease-count)
  (ok (var-get lease-counter))
)

(define-read-only (get-payment-count)
  (ok (var-get payment-counter))
)

(define-read-only (check-property-availability (property-id uint))
  (match (map-get? properties { property-id: property-id })
    property (ok (get is-available property))
    err-not-found
  )
)

(define-read-only (get-lease-balance (lease-id uint))
  (match (map-get? leases { lease-id: lease-id })
    lease
      (let
        (
          (blocks-elapsed (- burn-block-height (get start-block lease)))
          (payment-periods (/ blocks-elapsed (get payment-interval lease)))
          (total-due (* payment-periods (get monthly-rent lease)))
          (balance (- total-due (get total-paid lease)))
        )
        (ok balance)
      )
    err-not-found
  )
)

(define-read-only (is-lease-expired (lease-id uint))
  (match (map-get? leases { lease-id: lease-id })
    lease (ok (>= burn-block-height (get end-block lease)))
    err-not-found
  )
)

(define-read-only (calculate-total-rent (lease-id uint))
  (match (map-get? leases { lease-id: lease-id })
    lease
      (let
        (
          (duration (- (get end-block lease) (get start-block lease)))
          (payment-periods (/ duration (get payment-interval lease)))
          (total (* payment-periods (get monthly-rent lease)))
        )
        (ok total)
      )
    err-not-found
  )
)

;; Public functions

(define-public (register-property (size-sqm uint) (location-hash (string-ascii 64)))
  (let
    (
      (new-property-id (+ (var-get property-counter) u1))
    )
    (asserts! (> size-sqm u0) err-invalid-params)
    (asserts! (> (len location-hash) u0) err-invalid-params)
    
    (map-set properties
      { property-id: new-property-id }
      {
        owner: tx-sender,
        size-sqm: size-sqm,
        location-hash: location-hash,
        is-available: true,
        created-at: burn-block-height
      }
    )
    
    (map-set property-by-owner
      { owner: tx-sender, property-id: new-property-id }
      { exists: true }
    )
    
    (var-set property-counter new-property-id)
    (ok new-property-id)
  )
)

(define-public (create-lease
  (property-id uint)
  (tenant principal)
  (monthly-rent uint)
  (security-deposit uint)
  (duration-blocks uint)
  (payment-interval uint)
)
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
      (new-lease-id (+ (var-get lease-counter) u1))
      (end-block (+ burn-block-height duration-blocks))
    )
    ;; Validations
    (asserts! (is-eq tx-sender (get owner property)) err-unauthorized)
    (asserts! (get is-available property) err-property-unavailable)
    (asserts! (> monthly-rent u0) err-invalid-params)
    (asserts! (> duration-blocks u0) err-invalid-params)
    (asserts! (> payment-interval u0) err-invalid-params)
    (asserts! (not (is-eq tenant tx-sender)) err-invalid-params)
    
    ;; Create lease
    (map-set leases
      { lease-id: new-lease-id }
      {
        property-id: property-id,
        landlord: tx-sender,
        tenant: tenant,
        monthly-rent: monthly-rent,
        security-deposit: security-deposit,
        start-block: burn-block-height,
        end-block: end-block,
        payment-interval: payment-interval,
        total-paid: u0,
        last-payment-block: u0,
        is-active: true,
        terminated-at: none
      }
    )
    
    ;; Mark property as unavailable
    (map-set properties
      { property-id: property-id }
      (merge property { is-available: false })
    )
    
    ;; Track tenant lease
    (map-set tenant-leases
      { tenant: tenant, lease-id: new-lease-id }
      { is-active: true }
    )
    
    (var-set lease-counter new-lease-id)
    (ok new-lease-id)
  )
)

(define-public (make-payment (lease-id uint) (amount uint))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (new-payment-id (+ (var-get payment-counter) u1))
      (new-total-paid (+ (get total-paid lease) amount))
    )
    ;; Validations
    (asserts! (is-eq tx-sender (get tenant lease)) err-unauthorized)
    (asserts! (get is-active lease) err-lease-inactive)
    (asserts! (< burn-block-height (get end-block lease)) err-lease-expired)
    (asserts! (> amount u0) err-invalid-params)
    (asserts! (>= amount (get monthly-rent lease)) err-insufficient-payment)
    
    ;; Record payment
    (map-set payments
      { payment-id: new-payment-id }
      {
        lease-id: lease-id,
        payer: tx-sender,
        amount: amount,
        payment-block: burn-block-height,
        payment-period: (/ (- burn-block-height (get start-block lease)) (get payment-interval lease))
      }
    )
    
    ;; Update lease
    (map-set leases
      { lease-id: lease-id }
      (merge lease {
        total-paid: new-total-paid,
        last-payment-block: burn-block-height
      })
    )
    
    (var-set payment-counter new-payment-id)
    (ok new-payment-id)
  )
)

(define-public (terminate-lease (lease-id uint))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (property (unwrap! (map-get? properties { property-id: (get property-id lease) }) err-not-found))
    )
    ;; Only landlord can terminate
    (asserts! (is-eq tx-sender (get landlord lease)) err-unauthorized)
    (asserts! (get is-active lease) err-lease-inactive)
    
    ;; Deactivate lease
    (map-set leases
      { lease-id: lease-id }
      (merge lease {
        is-active: false,
        terminated-at: (some burn-block-height)
      })
    )
    
    ;; Make property available again
    (map-set properties
      { property-id: (get property-id lease) }
      (merge property { is-available: true })
    )
    
    ;; Update tenant lease status
    (map-set tenant-leases
      { tenant: (get tenant lease), lease-id: lease-id }
      { is-active: false }
    )
    
    (ok true)
  )
)

(define-public (update-property-availability (property-id uint) (available bool))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner property)) err-unauthorized)
    
    (map-set properties
      { property-id: property-id }
      (merge property { is-available: available })
    )
    
    (ok true)
  )
)

(define-public (extend-lease (lease-id uint) (additional-blocks uint))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (new-end-block (+ (get end-block lease) additional-blocks))
    )
    (asserts! (is-eq tx-sender (get landlord lease)) err-unauthorized)
    (asserts! (get is-active lease) err-lease-inactive)
    (asserts! (> additional-blocks u0) err-invalid-params)
    
    (map-set leases
      { lease-id: lease-id }
      (merge lease { end-block: new-end-block })
    )
    
    (ok new-end-block)
  )
)

(define-public (transfer-property (property-id uint) (new-owner principal))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner property)) err-unauthorized)
    (asserts! (get is-available property) err-property-unavailable)
    (asserts! (not (is-eq new-owner tx-sender)) err-invalid-params)
    
    ;; Remove old owner mapping
    (map-delete property-by-owner
      { owner: tx-sender, property-id: property-id }
    )
    
    ;; Add new owner mapping
    (map-set property-by-owner
      { owner: new-owner, property-id: property-id }
      { exists: true }
    )
    
    ;; Update property owner
    (map-set properties
      { property-id: property-id }
      (merge property { owner: new-owner })
    )
    
    (ok true)
  )
)

;; title: land-lease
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

