;; Care Donation Rewards
;; Tokenize donations and maintenance bounties; reward verified service completion

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u400))
(define-constant err-not-found (err u401))
(define-constant err-unauthorized (err u402))
(define-constant err-insufficient-funds (err u403))
(define-constant err-invalid-amount (err u404))
(define-constant err-bounty-claimed (err u405))
(define-constant token-decimals u6)
(define-constant base-cleaning-reward u1000000) ;; 1 token
(define-constant base-maintenance-reward u2000000) ;; 2 tokens
(define-constant base-restock-reward u1500000) ;; 1.5 tokens

;; Data Variables
(define-data-var total-token-supply uint u0)
(define-data-var next-donation-id uint u1)
(define-data-var next-bounty-id uint u1)
(define-data-var treasury-balance uint u0)

;; Data Maps
(define-map token-balances
  principal
  uint
)

(define-map donations
  uint
  {
    donor: principal,
    amount: uint,
    dispenser-id: uint,
    donation-type: (string-ascii 20),
    timestamp: uint,
    tokens-awarded: uint
  }
)

(define-map bounties
  uint
  {
    bounty-type: (string-ascii 30),
    dispenser-id: uint,
    reward-amount: uint,
    creator: principal,
    is-active: bool,
    completion-criteria: (string-ascii 200),
    claimed-by: (optional principal),
    claimed-at: (optional uint)
  }
)

(define-map service-completions
  uint
  {
    service-provider: principal,
    service-type: (string-ascii 30),
    dispenser-id: uint,
    completion-timestamp: uint,
    verified: bool,
    reward-amount: uint,
    verification-count: uint
  }
)

(define-map completion-verifications
  { completion-id: uint, verifier: principal }
  bool
)

(define-map authorized-verifiers
  principal
  bool
)

(define-map service-providers
  principal
  {
    total-services: uint,
    total-rewards: uint,
    reputation-score: uint,
    is-active: bool
  }
)

;; Private Functions
(define-private (is-authorized-verifier (verifier principal))
  (or
    (is-eq verifier contract-owner)
    (default-to false (map-get? authorized-verifiers verifier))
  )
)

(define-private (mint-tokens (recipient principal) (amount uint))
  (let (
    (current-balance (default-to u0 (map-get? token-balances recipient)))
    (current-supply (var-get total-token-supply))
  )
    (map-set token-balances recipient (+ current-balance amount))
    (var-set total-token-supply (+ current-supply amount))
    true
  )
)

(define-private (transfer-tokens (sender principal) (recipient principal) (amount uint))
  (let (
    (sender-balance (default-to u0 (map-get? token-balances sender)))
    (recipient-balance (default-to u0 (map-get? token-balances recipient)))
  )
    (if (>= sender-balance amount)
        (begin
          (map-set token-balances sender (- sender-balance amount))
          (map-set token-balances recipient (+ recipient-balance amount))
          true
        )
        false
    )
  )
)

(define-private (calculate-donation-tokens (amount uint))
  ;; Simple 1:1 ratio for STX to tokens
  amount
)

(define-private (calculate-service-reward (service-type (string-ascii 30)))
  (if (is-eq service-type "cleaning")
      base-cleaning-reward
      (if (is-eq service-type "maintenance")
          base-maintenance-reward
          (if (is-eq service-type "restock")
              base-restock-reward
              base-cleaning-reward
          )
      )
  )
)

(define-private (update-provider-stats (provider principal) (reward-amount uint))
  (let (
    (current-stats (default-to 
      { total-services: u0, total-rewards: u0, reputation-score: u0, is-active: true }
      (map-get? service-providers provider)
    ))
    (new-services (+ (get total-services current-stats) u1))
    (new-rewards (+ (get total-rewards current-stats) reward-amount))
    (new-reputation (/ new-rewards new-services))
  )
    (map-set service-providers provider {
      total-services: new-services,
      total-rewards: new-rewards,
      reputation-score: new-reputation,
      is-active: true
    })
  )
)

;; Public Functions

;; Make a donation to the network
(define-public (donate (dispenser-id uint) (donation-type (string-ascii 20)))
  (let (
    (donation-id (var-get next-donation-id))
    (caller tx-sender)
    (donation-amount (stx-get-balance caller))
  )
    (asserts! (> donation-amount u0) err-invalid-amount)
    
    ;; Calculate token reward
    (let ((tokens-to-award (calculate-donation-tokens donation-amount)))
      ;; Record donation
      (map-set donations donation-id {
        donor: caller,
        amount: donation-amount,
        dispenser-id: dispenser-id,
        donation-type: donation-type,
        timestamp: stacks-block-height,
        tokens-awarded: tokens-to-award
      })
      
      ;; Award tokens to donor
      (mint-tokens caller tokens-to-award)
      
      ;; Add to treasury (simplified - in real implementation would handle STX transfer)
      (var-set treasury-balance (+ (var-get treasury-balance) donation-amount))
      
      ;; Update donation ID
      (var-set next-donation-id (+ donation-id u1))
      
      (ok donation-id)
    )
  )
)

;; Create a bounty for service completion
(define-public (create-bounty (bounty-type (string-ascii 30)) (dispenser-id uint) (reward-amount uint) (criteria (string-ascii 200)))
  (let (
    (bounty-id (var-get next-bounty-id))
    (caller tx-sender)
    (caller-balance (default-to u0 (map-get? token-balances caller)))
  )
    (asserts! (>= caller-balance reward-amount) err-insufficient-funds)
    (asserts! (> reward-amount u0) err-invalid-amount)
    
    ;; Transfer tokens from creator to contract (escrow)
    (transfer-tokens caller contract-owner reward-amount)
    
    ;; Create bounty
    (map-set bounties bounty-id {
      bounty-type: bounty-type,
      dispenser-id: dispenser-id,
      reward-amount: reward-amount,
      creator: caller,
      is-active: true,
      completion-criteria: criteria,
      claimed-by: none,
      claimed-at: none
    })
    
    ;; Update bounty ID
    (var-set next-bounty-id (+ bounty-id u1))
    
    (ok bounty-id)
  )
)

;; Report service completion
(define-public (report-service-completion (service-type (string-ascii 30)) (dispenser-id uint))
  (let (
    (completion-id stacks-block-height) ;; Use block height as completion ID
    (caller tx-sender)
    (reward-amount (calculate-service-reward service-type))
  )
    ;; Create service completion record
    (map-set service-completions completion-id {
      service-provider: caller,
      service-type: service-type,
      dispenser-id: dispenser-id,
      completion-timestamp: stacks-block-height,
      verified: false,
      reward-amount: reward-amount,
      verification-count: u0
    })
    
    (ok completion-id)
  )
)

;; Verify service completion
(define-public (verify-service-completion (completion-id uint))
  (let (
    (caller tx-sender)
    (completion-data (unwrap! (map-get? service-completions completion-id) err-not-found))
    (verification-key { completion-id: completion-id, verifier: caller })
  )
    (asserts! (is-authorized-verifier caller) err-unauthorized)
    (asserts! (not (default-to false (map-get? completion-verifications verification-key))) err-unauthorized)
    
    ;; Mark verification
    (map-set completion-verifications verification-key true)
    
    ;; Update completion record
    (let ((new-count (+ (get verification-count completion-data) u1)))
      (map-set service-completions completion-id
        (merge completion-data {
          verification-count: new-count,
          verified: (>= new-count u2) ;; Require 2 verifications
        })
      )
      
      ;; If verification complete, award tokens
      (if (>= new-count u2)
          (begin
            (mint-tokens (get service-provider completion-data) (get reward-amount completion-data))
            (update-provider-stats (get service-provider completion-data) (get reward-amount completion-data))
          )
          true
      )
    )
    
    (ok true)
  )
)

;; Claim bounty reward
(define-public (claim-bounty (bounty-id uint) (completion-id uint))
  (let (
    (bounty-data (unwrap! (map-get? bounties bounty-id) err-not-found))
    (completion-data (unwrap! (map-get? service-completions completion-id) err-not-found))
    (caller tx-sender)
  )
    (asserts! (get is-active bounty-data) err-bounty-claimed)
    (asserts! (get verified completion-data) err-unauthorized)
    (asserts! (is-eq caller (get service-provider completion-data)) err-unauthorized)
    
    ;; Transfer bounty tokens
    (transfer-tokens contract-owner caller (get reward-amount bounty-data))
    
    ;; Mark bounty as claimed
    (map-set bounties bounty-id
      (merge bounty-data {
        is-active: false,
        claimed-by: (some caller),
        claimed-at: (some stacks-block-height)
      })
    )
    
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

;; Transfer tokens between users
(define-public (transfer (recipient principal) (amount uint))
  (let ((caller tx-sender))
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (transfer-tokens caller recipient amount) err-insufficient-funds)
    (ok true)
  )
)

;; Read-only Functions

;; Get token balance
(define-read-only (get-balance (account principal))
  (default-to u0 (map-get? token-balances account))
)

;; Get total token supply
(define-read-only (get-total-supply)
  (var-get total-token-supply)
)

;; Get donation information
(define-read-only (get-donation (donation-id uint))
  (map-get? donations donation-id)
)

;; Get bounty information
(define-read-only (get-bounty (bounty-id uint))
  (map-get? bounties bounty-id)
)

;; Get service completion information
(define-read-only (get-service-completion (completion-id uint))
  (map-get? service-completions completion-id)
)

;; Get service provider stats
(define-read-only (get-provider-stats (provider principal))
  (map-get? service-providers provider)
)

;; Check if verifier is authorized
(define-read-only (is-verifier-authorized (verifier principal))
  (is-authorized-verifier verifier)
)

;; Get treasury balance
(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

;; Calculate potential reward for service type
(define-read-only (get-service-reward (service-type (string-ascii 30)))
  (calculate-service-reward service-type)
)
