;; Dispenser Station Registry
;; Register pad/tampon dispensers with capacity, accessibility, and fault status

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-capacity (err u103))
(define-constant err-unauthorized (err u104))

;; Data Variables
(define-data-var next-dispenser-id uint u1)
(define-data-var total-dispensers uint u0)

;; Data Maps
(define-map dispensers
  uint
  {
    location: (string-ascii 100),
    capacity: uint,
    current-stock: uint,
    is-accessible: bool,
    fault-status: bool,
    last-maintenance: uint,
    owner: principal,
    is-active: bool
  }
)

(define-map dispenser-operators
  uint
  principal
)

(define-map operator-permissions
  principal
  bool
)

;; Private Functions
(define-private (is-authorized (user principal))
  (or 
    (is-eq user contract-owner)
    (default-to false (map-get? operator-permissions user))
  )
)

(define-private (validate-capacity (capacity uint))
  (and (> capacity u0) (<= capacity u1000))
)

(define-private (update-maintenance-timestamp (dispenser-id uint))
  (let ((dispenser-data (unwrap! (map-get? dispensers dispenser-id) false)))
    (map-set dispensers dispenser-id
      (merge dispenser-data { last-maintenance: stacks-block-height })
    )
  )
)

;; Public Functions

;; Register a new dispenser
(define-public (register-dispenser (location (string-ascii 100)) (capacity uint) (is-accessible bool))
  (let (
    (dispenser-id (var-get next-dispenser-id))
    (caller tx-sender)
  )
    (asserts! (is-authorized caller) err-unauthorized)
    (asserts! (validate-capacity capacity) err-invalid-capacity)
    
    ;; Create dispenser record
    (map-set dispensers dispenser-id {
      location: location,
      capacity: capacity,
      current-stock: u0,
      is-accessible: is-accessible,
      fault-status: false,
      last-maintenance: stacks-block-height,
      owner: caller,
      is-active: true
    })
    
    ;; Set operator permissions
    (map-set dispenser-operators dispenser-id caller)
    (map-set operator-permissions caller true)
    
    ;; Update counters
    (var-set next-dispenser-id (+ dispenser-id u1))
    (var-set total-dispensers (+ (var-get total-dispensers) u1))
    
    (ok dispenser-id)
  )
)

;; Update dispenser stock level
(define-public (update-stock (dispenser-id uint) (new-stock uint))
  (let (
    (dispenser-data (unwrap! (map-get? dispensers dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (is-authorized caller) err-unauthorized)
    (asserts! (<= new-stock (get capacity dispenser-data)) err-invalid-capacity)
    
    (map-set dispensers dispenser-id
      (merge dispenser-data { current-stock: new-stock })
    )
    (ok true)
  )
)

;; Report fault status
(define-public (report-fault (dispenser-id uint) (fault-exists bool))
  (let (
    (dispenser-data (unwrap! (map-get? dispensers dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (is-authorized caller) err-unauthorized)
    
    (map-set dispensers dispenser-id
      (merge dispenser-data { fault-status: fault-exists })
    )
    (ok true)
  )
)

;; Update accessibility status
(define-public (update-accessibility (dispenser-id uint) (accessible bool))
  (let (
    (dispenser-data (unwrap! (map-get? dispensers dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (is-authorized caller) err-unauthorized)
    
    (map-set dispensers dispenser-id
      (merge dispenser-data { is-accessible: accessible })
    )
    (ok true)
  )
)

;; Record maintenance activity
(define-public (record-maintenance (dispenser-id uint))
  (let (
    (dispenser-data (unwrap! (map-get? dispensers dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (is-authorized caller) err-unauthorized)
    
    (update-maintenance-timestamp dispenser-id)
    (map-set dispensers dispenser-id
      (merge dispenser-data { 
        fault-status: false,
        last-maintenance: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Deactivate dispenser
(define-public (deactivate-dispenser (dispenser-id uint))
  (let (
    (dispenser-data (unwrap! (map-get? dispensers dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (or (is-eq caller contract-owner) 
                 (is-eq caller (get owner dispenser-data))) err-unauthorized)
    
    (map-set dispensers dispenser-id
      (merge dispenser-data { is-active: false })
    )
    (var-set total-dispensers (- (var-get total-dispensers) u1))
    (ok true)
  )
)

;; Add operator permission
(define-public (add-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set operator-permissions operator true)
    (ok true)
  )
)

;; Remove operator permission
(define-public (remove-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete operator-permissions operator)
    (ok true)
  )
)

;; Read-only functions

;; Get dispenser information
(define-read-only (get-dispenser (dispenser-id uint))
  (map-get? dispensers dispenser-id)
)

;; Get total number of active dispensers
(define-read-only (get-total-dispensers)
  (var-get total-dispensers)
)

;; Check if user is authorized
(define-read-only (is-operator (user principal))
  (is-authorized user)
)

;; Get next dispenser ID
(define-read-only (get-next-id)
  (var-get next-dispenser-id)
)

;; Check if dispenser needs maintenance (more than 1000 blocks ago)
(define-read-only (needs-maintenance (dispenser-id uint))
  (match (map-get? dispensers dispenser-id)
    dispenser-data 
      (let ((last-maintenance (get last-maintenance dispenser-data)))
        (> (- stacks-block-height last-maintenance) u1000)
      )
    false
  )
)
