;; Cleanliness Attestor
;; Log cleaning cycles and surface sanitation attestations with verifier roles

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-found (err u301))
(define-constant err-unauthorized (err u302))
(define-constant err-already-verified (err u303))
(define-constant err-invalid-rating (err u304))
(define-constant required-verifications u2)
(define-constant cleaning-interval u144) ;; ~24 hours in blocks

;; Data Variables
(define-data-var next-cleaning-id uint u1)
(define-data-var next-attestation-id uint u1)

;; Data Maps
(define-map cleaning-records
  uint
  {
    dispenser-id: uint,
    cleaner: principal,
    cleaning-timestamp: uint,
    cleaning-type: (string-ascii 20),
    verification-count: uint,
    is-verified: bool,
    cleanliness-score: uint
  }
)

(define-map sanitation-attestations
  uint
  {
    cleaning-id: uint,
    verifier: principal,
    attestation-timestamp: uint,
    cleanliness-rating: uint,
    notes: (string-ascii 200),
    surface-conditions: (string-ascii 100)
  }
)

(define-map dispenser-cleanliness-status
  uint
  {
    last-cleaning: uint,
    total-cleanings: uint,
    average-score: uint,
    needs-cleaning: bool,
    compliance-status: bool
  }
)

(define-map cleaning-verifications
  { cleaning-id: uint, verifier: principal }
  bool
)

(define-map authorized-cleaners
  principal
  bool
)

(define-map authorized-verifiers
  principal
  bool
)

;; Private Functions
(define-private (is-authorized-cleaner (cleaner principal))
  (or
    (is-eq cleaner contract-owner)
    (default-to false (map-get? authorized-cleaners cleaner))
  )
)

(define-private (is-authorized-verifier (verifier principal))
  (or
    (is-eq verifier contract-owner)
    (default-to false (map-get? authorized-verifiers verifier))
  )
)

(define-private (is-valid-rating (rating uint))
  (and (>= rating u1) (<= rating u10))
)

(define-private (calculate-average-score (dispenser-id uint) (new-score uint))
  (let (
    (status (default-to 
      { last-cleaning: u0, total-cleanings: u0, average-score: u0, needs-cleaning: true, compliance-status: false }
      (map-get? dispenser-cleanliness-status dispenser-id)
    ))
    (current-total (get total-cleanings status))
    (current-average (get average-score status))
  )
    (if (is-eq current-total u0)
        new-score
        (/ (+ (* current-average current-total) new-score) (+ current-total u1))
    )
  )
)

(define-private (update-dispenser-status (dispenser-id uint) (cleaning-score uint))
  (let (
    (current-status (default-to 
      { last-cleaning: u0, total-cleanings: u0, average-score: u0, needs-cleaning: true, compliance-status: false }
      (map-get? dispenser-cleanliness-status dispenser-id)
    ))
    (new-average (calculate-average-score dispenser-id cleaning-score))
    (new-total (+ (get total-cleanings current-status) u1))
  )
    (map-set dispenser-cleanliness-status dispenser-id {
      last-cleaning: stacks-block-height,
      total-cleanings: new-total,
      average-score: new-average,
      needs-cleaning: false,
      compliance-status: (>= new-average u7)
    })
  )
)

(define-private (check-verification-complete (cleaning-id uint))
  (match (map-get? cleaning-records cleaning-id)
    cleaning-data
      (if (>= (get verification-count cleaning-data) required-verifications)
          (map-set cleaning-records cleaning-id
            (merge cleaning-data { is-verified: true })
          )
          false
      )
    false
  )
)

;; Public Functions

;; Log a cleaning cycle
(define-public (log-cleaning (dispenser-id uint) (cleaning-type (string-ascii 20)))
  (let (
    (cleaning-id (var-get next-cleaning-id))
    (caller tx-sender)
  )
    (asserts! (is-authorized-cleaner caller) err-unauthorized)
    
    ;; Create cleaning record
    (map-set cleaning-records cleaning-id {
      dispenser-id: dispenser-id,
      cleaner: caller,
      cleaning-timestamp: stacks-block-height,
      cleaning-type: cleaning-type,
      verification-count: u0,
      is-verified: false,
      cleanliness-score: u0
    })
    
    ;; Update cleaning ID counter
    (var-set next-cleaning-id (+ cleaning-id u1))
    
    (ok cleaning-id)
  )
)

;; Submit sanitation attestation
(define-public (attest-cleanliness (cleaning-id uint) (rating uint) (notes (string-ascii 200)) (surface-conditions (string-ascii 100)))
  (let (
    (attestation-id (var-get next-attestation-id))
    (caller tx-sender)
    (cleaning-data (unwrap! (map-get? cleaning-records cleaning-id) err-not-found))
    (verification-key { cleaning-id: cleaning-id, verifier: caller })
  )
    (asserts! (is-authorized-verifier caller) err-unauthorized)
    (asserts! (is-valid-rating rating) err-invalid-rating)
    (asserts! (not (default-to false (map-get? cleaning-verifications verification-key))) err-already-verified)
    
    ;; Create attestation record
    (map-set sanitation-attestations attestation-id {
      cleaning-id: cleaning-id,
      verifier: caller,
      attestation-timestamp: stacks-block-height,
      cleanliness-rating: rating,
      notes: notes,
      surface-conditions: surface-conditions
    })
    
    ;; Mark this verifier as having verified this cleaning
    (map-set cleaning-verifications verification-key true)
    
    ;; Update cleaning record
    (let ((updated-count (+ (get verification-count cleaning-data) u1)))
      (map-set cleaning-records cleaning-id
        (merge cleaning-data {
          verification-count: updated-count,
          cleanliness-score: (+ (get cleanliness-score cleaning-data) rating)
        })
      )
      
      ;; Check if verification is complete
      (if (>= updated-count required-verifications)
          (let (
            (final-score (/ (get cleanliness-score (unwrap! (map-get? cleaning-records cleaning-id) err-not-found)) updated-count))
          )
            (map-set cleaning-records cleaning-id
              (merge (unwrap! (map-get? cleaning-records cleaning-id) err-not-found) {
                is-verified: true,
                cleanliness-score: final-score
              })
            )
            (update-dispenser-status (get dispenser-id cleaning-data) final-score)
          )
          true
      )
    )
    
    ;; Update attestation ID counter
    (var-set next-attestation-id (+ attestation-id u1))
    
    (ok attestation-id)
  )
)

;; Add authorized cleaner
(define-public (add-cleaner (cleaner principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-cleaners cleaner true)
    (ok true)
  )
)

;; Remove cleaner authorization
(define-public (remove-cleaner (cleaner principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-cleaners cleaner)
    (ok true)
  )
)

;; Add authorized verifier
(define-public (add-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers verifier true)
    (ok true)
  )
)

;; Remove verifier authorization
(define-public (remove-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-verifiers verifier)
    (ok true)
  )
)

;; Update cleaning requirements for dispenser
(define-public (update-cleaning-requirement (dispenser-id uint))
  (let (
    (status (default-to 
      { last-cleaning: u0, total-cleanings: u0, average-score: u0, needs-cleaning: true, compliance-status: false }
      (map-get? dispenser-cleanliness-status dispenser-id)
    ))
    (time-since-cleaning (- stacks-block-height (get last-cleaning status)))
  )
    (if (> time-since-cleaning cleaning-interval)
        (map-set dispenser-cleanliness-status dispenser-id
          (merge status { needs-cleaning: true, compliance-status: false })
        )
        true
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get cleaning record
(define-read-only (get-cleaning-record (cleaning-id uint))
  (map-get? cleaning-records cleaning-id)
)

;; Get sanitation attestation
(define-read-only (get-attestation (attestation-id uint))
  (map-get? sanitation-attestations attestation-id)
)

;; Get dispenser cleanliness status
(define-read-only (get-cleanliness-status (dispenser-id uint))
  (map-get? dispenser-cleanliness-status dispenser-id)
)

;; Check if cleaner is authorized
(define-read-only (is-cleaner-authorized (cleaner principal))
  (is-authorized-cleaner cleaner)
)

;; Check if verifier is authorized
(define-read-only (is-verifier-authorized (verifier principal))
  (is-authorized-verifier verifier)
)

;; Check if dispenser needs cleaning
(define-read-only (needs-cleaning (dispenser-id uint))
  (match (map-get? dispenser-cleanliness-status dispenser-id)
    status-data
      (let ((time-since-cleaning (- stacks-block-height (get last-cleaning status-data))))
        (or (get needs-cleaning status-data)
            (> time-since-cleaning cleaning-interval))
      )
    true
  )
)

;; Get compliance status
(define-read-only (is-compliant (dispenser-id uint))
  (match (map-get? dispenser-cleanliness-status dispenser-id)
    status-data
      (and (get compliance-status status-data)
           (< (- stacks-block-height (get last-cleaning status-data)) cleaning-interval))
    false
  )
)
