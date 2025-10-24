;; Inventory and Expiry Manager
;; Track stock levels, batch lots, and expiration windows; trigger restock requests

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-expired-batch (err u202))
(define-constant err-insufficient-stock (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-invalid-quantity (err u205))
(define-constant default-expiry-period u52560) ;; ~1 year in blocks

;; Data Variables
(define-data-var next-batch-id uint u1)
(define-data-var restock-threshold uint u5)

;; Data Maps
(define-map inventory-batches
  uint
  {
    dispenser-id: uint,
    product-type: (string-ascii 20),
    quantity: uint,
    expiry-block: uint,
    supplier: principal,
    is-active: bool,
    created-at: uint
  }
)

(define-map dispenser-inventory
  uint
  {
    total-pads: uint,
    total-tampons: uint,
    active-batches: (list 50 uint),
    last-restocked: uint,
    needs-restock: bool
  }
)

(define-map batch-tracking
  uint
  (list 20 uint)
)

(define-map authorized-suppliers
  principal
  bool
)

;; Private Functions
(define-private (is-authorized-supplier (supplier principal))
  (or
    (is-eq supplier contract-owner)
    (default-to false (map-get? authorized-suppliers supplier))
  )
)

(define-private (is-batch-expired (batch-id uint))
  (match (map-get? inventory-batches batch-id)
    batch-data
      (>= stacks-block-height (get expiry-block batch-data))
    false
  )
)

(define-private (calculate-expiry-block (expiry-months uint))
  (+ stacks-block-height (* expiry-months u4380)) ;; ~1 month = 4380 blocks
)

(define-private (update-dispenser-totals (dispenser-id uint))
  (let (
    (current-inventory (default-to 
      { total-pads: u0, total-tampons: u0, active-batches: (list), last-restocked: u0, needs-restock: false }
      (map-get? dispenser-inventory dispenser-id)
    ))
    (batches (get active-batches current-inventory))
  )
    (let (
      (pad-total (fold calculate-product-total batches u0))
      (tampon-total (fold calculate-tampon-total batches u0))
    )
      (map-set dispenser-inventory dispenser-id
        (merge current-inventory {
          total-pads: pad-total,
          total-tampons: tampon-total,
          needs-restock: (or (< pad-total (var-get restock-threshold))
                            (< tampon-total (var-get restock-threshold)))
        })
      )
    )
  )
)

(define-private (calculate-product-total (batch-id uint) (current-total uint))
  (match (map-get? inventory-batches batch-id)
    batch-data
      (if (and (get is-active batch-data)
               (is-eq (get product-type batch-data) "pads")
               (< stacks-block-height (get expiry-block batch-data)))
          (+ current-total (get quantity batch-data))
          current-total)
    current-total
  )
)

(define-private (calculate-tampon-total (batch-id uint) (current-total uint))
  (match (map-get? inventory-batches batch-id)
    batch-data
      (if (and (get is-active batch-data)
               (is-eq (get product-type batch-data) "tampons")
               (< stacks-block-height (get expiry-block batch-data)))
          (+ current-total (get quantity batch-data))
          current-total)
    current-total
  )
)

(define-private (add-batch-to-dispenser (dispenser-id uint) (batch-id uint))
  (let (
    (current-inventory (default-to 
      { total-pads: u0, total-tampons: u0, active-batches: (list), last-restocked: stacks-block-height, needs-restock: false }
      (map-get? dispenser-inventory dispenser-id)
    ))
    (current-batches (get active-batches current-inventory))
  )
    (map-set dispenser-inventory dispenser-id
      (merge current-inventory {
        active-batches: (unwrap! (as-max-len? (append current-batches batch-id) u50) false),
        last-restocked: stacks-block-height
      })
    )
  )
)

;; Public Functions

;; Add new inventory batch
(define-public (add-batch (dispenser-id uint) (product-type (string-ascii 20)) (quantity uint) (expiry-months uint))
  (let (
    (batch-id (var-get next-batch-id))
    (caller tx-sender)
    (expiry-block (calculate-expiry-block expiry-months))
  )
    (asserts! (is-authorized-supplier caller) err-unauthorized)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (or (is-eq product-type "pads") (is-eq product-type "tampons")) err-invalid-quantity)
    
    ;; Create batch record
    (map-set inventory-batches batch-id {
      dispenser-id: dispenser-id,
      product-type: product-type,
      quantity: quantity,
      expiry-block: expiry-block,
      supplier: caller,
      is-active: true,
      created-at: stacks-block-height
    })
    
    ;; Add to dispenser inventory
    (add-batch-to-dispenser dispenser-id batch-id)
    (update-dispenser-totals dispenser-id)
    
    ;; Update batch ID counter
    (var-set next-batch-id (+ batch-id u1))
    
    (ok batch-id)
  )
)

;; Consume products from inventory
(define-public (consume-products (dispenser-id uint) (product-type (string-ascii 20)) (quantity uint))
  (let (
    (inventory (unwrap! (map-get? dispenser-inventory dispenser-id) err-not-found))
    (available-quantity (if (is-eq product-type "pads")
                          (get total-pads inventory)
                          (get total-tampons inventory)))
  )
    (asserts! (>= available-quantity quantity) err-insufficient-stock)
    
    ;; Process consumption through batches (FIFO)
    (consume-from-batches dispenser-id product-type quantity)
    (update-dispenser-totals dispenser-id)
    
    (ok true)
  )
)

;; Mark batch as expired
(define-public (mark-expired-batch (batch-id uint))
  (let (
    (batch-data (unwrap! (map-get? inventory-batches batch-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (or (is-eq caller contract-owner)
                 (is-eq caller (get supplier batch-data))) err-unauthorized)
    (asserts! (>= stacks-block-height (get expiry-block batch-data)) err-expired-batch)
    
    (map-set inventory-batches batch-id
      (merge batch-data { is-active: false })
    )
    
    (update-dispenser-totals (get dispenser-id batch-data))
    (ok true)
  )
)

;; Trigger restock request
(define-public (request-restock (dispenser-id uint))
  (let (
    (inventory (unwrap! (map-get? dispenser-inventory dispenser-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (is-authorized-supplier caller) err-unauthorized)
    
    (map-set dispenser-inventory dispenser-id
      (merge inventory { needs-restock: true })
    )
    (ok true)
  )
)

;; Add authorized supplier
(define-public (add-supplier (supplier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-suppliers supplier true)
    (ok true)
  )
)

;; Remove supplier authorization
(define-public (remove-supplier (supplier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-suppliers supplier)
    (ok true)
  )
)

;; Set restock threshold
(define-public (set-restock-threshold (threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set restock-threshold threshold)
    (ok true)
  )
)

;; Private helper for consumption
(define-private (consume-from-batches (dispenser-id uint) (product-type (string-ascii 20)) (quantity uint))
  ;; Simplified consumption logic - would need more complex FIFO implementation
  true
)

;; Read-only Functions

;; Get batch information
(define-read-only (get-batch (batch-id uint))
  (map-get? inventory-batches batch-id)
)

;; Get dispenser inventory summary
(define-read-only (get-inventory (dispenser-id uint))
  (map-get? dispenser-inventory dispenser-id)
)

;; Check if batch is expired
(define-read-only (is-expired (batch-id uint))
  (is-batch-expired batch-id)
)

;; Get batches expiring soon (within 1000 blocks)
(define-read-only (get-expiring-batches (dispenser-id uint))
  (match (map-get? dispenser-inventory dispenser-id)
    inventory-data
      (filter is-expiring-soon (get active-batches inventory-data))
    (list)
  )
)

(define-private (is-expiring-soon (batch-id uint))
  (match (map-get? inventory-batches batch-id)
    batch-data
      (and (get is-active batch-data)
           (< (- (get expiry-block batch-data) stacks-block-height) u1000))
    false
  )
)

;; Check if supplier is authorized
(define-read-only (is-supplier-authorized (supplier principal))
  (is-authorized-supplier supplier)
)

;; Get current restock threshold
(define-read-only (get-restock-threshold)
  (var-get restock-threshold)
)
