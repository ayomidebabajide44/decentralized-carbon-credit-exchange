;; Carbon Credit Registry Contract
;; Mint verified carbon credits, track ownership transfers, validate environmental impact data,
;; manage credit retirement, and ensure double-spending prevention

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_ALREADY_EXISTS (err u102))
(define-constant ERR_INVALID_AMOUNT (err u103))
(define-constant ERR_CREDIT_RETIRED (err u104))
(define-constant ERR_INSUFFICIENT_CREDITS (err u105))
(define-constant ERR_INVALID_PROJECT (err u106))

;; Data Variables
(define-data-var next-credit-id uint u1)
(define-data-var next-project-id uint u1)
(define-data-var total-credits-minted uint u0)
(define-data-var total-credits-retired uint u0)

;; Project Information Structure
(define-map projects
  { project-id: uint }
  {
    name: (string-ascii 256),
    location: (string-ascii 128),
    methodology: (string-ascii 128),
    developer: principal,
    verifier: principal,
    total-credits: uint,
    is-verified: bool,
    created-at: uint
  }
)

;; Carbon Credit Structure
(define-map carbon-credits
  { credit-id: uint }
  {
    project-id: uint,
    owner: principal,
    amount: uint,
    vintage-year: uint,
    is-retired: bool,
    retired-by: (optional principal),
    retired-at: (optional uint),
    metadata-uri: (string-ascii 256),
    created-at: uint
  }
)

;; Credit Balances by Owner and Project
(define-map balances
  { owner: principal, project-id: uint }
  { balance: uint }
)

;; Total Supply by Project
(define-map project-supplies
  { project-id: uint }
  { total-supply: uint, retired-supply: uint }
)

;; Retirement Records
(define-map retirement-records
  { retirement-id: uint }
  {
    credit-id: uint,
    retired-by: principal,
    amount: uint,
    reason: (string-ascii 256),
    timestamp: uint
  }
)

(define-data-var next-retirement-id uint u1)

;; Project Registration
(define-public (register-project
  (name (string-ascii 256))
  (location (string-ascii 128))
  (methodology (string-ascii 128))
  (verifier principal)
)
  (let
    (
      (project-id (var-get next-project-id))
      (current-block burn-block-height)
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set projects
      { project-id: project-id }
      {
        name: name,
        location: location,
        methodology: methodology,
        developer: tx-sender,
        verifier: verifier,
        total-credits: u0,
        is-verified: false,
        created-at: current-block
      }
    )
    (var-set next-project-id (+ project-id u1))
    (ok project-id)
  )
)

;; Verify Project
(define-public (verify-project (project-id uint))
  (let
    (
      (project-data (unwrap! (map-get? projects { project-id: project-id }) ERR_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get verifier project-data)) ERR_UNAUTHORIZED)
    (map-set projects
      { project-id: project-id }
      (merge project-data { is-verified: true })
    )
    (ok true)
  )
)

;; Mint Carbon Credits
(define-public (mint-credits
  (project-id uint)
  (recipient principal)
  (amount uint)
  (vintage-year uint)
  (metadata-uri (string-ascii 256))
)
  (let
    (
      (credit-id (var-get next-credit-id))
      (project-data (unwrap! (map-get? projects { project-id: project-id }) ERR_INVALID_PROJECT))
      (current-block burn-block-height)
      (current-balance (default-to { balance: u0 } (map-get? balances { owner: recipient, project-id: project-id })))
      (current-supply (default-to { total-supply: u0, retired-supply: u0 } (map-get? project-supplies { project-id: project-id })))
    )
    (asserts! (is-eq tx-sender (get developer project-data)) ERR_UNAUTHORIZED)
    (asserts! (get is-verified project-data) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Create credit record
    (map-set carbon-credits
      { credit-id: credit-id }
      {
        project-id: project-id,
        owner: recipient,
        amount: amount,
        vintage-year: vintage-year,
        is-retired: false,
        retired-by: none,
        retired-at: none,
        metadata-uri: metadata-uri,
        created-at: current-block
      }
    )
    
    ;; Update balances
    (map-set balances
      { owner: recipient, project-id: project-id }
      { balance: (+ (get balance current-balance) amount) }
    )
    
    ;; Update project supply
    (map-set project-supplies
      { project-id: project-id }
      { total-supply: (+ (get total-supply current-supply) amount), retired-supply: (get retired-supply current-supply) }
    )
    
    ;; Update global counters
    (var-set next-credit-id (+ credit-id u1))
    (var-set total-credits-minted (+ (var-get total-credits-minted) amount))
    
    ;; Update project total credits
    (map-set projects
      { project-id: project-id }
      (merge project-data { total-credits: (+ (get total-credits project-data) amount) })
    )
    
    (ok credit-id)
  )
)

;; Transfer Credits
(define-public (transfer-credits
  (credit-id uint)
  (sender principal)
  (recipient principal)
  (amount uint)
)
  (let
    (
      (credit-data (unwrap! (map-get? carbon-credits { credit-id: credit-id }) ERR_NOT_FOUND))
      (sender-balance (default-to { balance: u0 } (map-get? balances { owner: sender, project-id: (get project-id credit-data) })))
      (recipient-balance (default-to { balance: u0 } (map-get? balances { owner: recipient, project-id: (get project-id credit-data) })))
    )
    (asserts! (or (is-eq tx-sender sender) (is-eq tx-sender CONTRACT_OWNER)) ERR_UNAUTHORIZED)
    (asserts! (not (get is-retired credit-data)) ERR_CREDIT_RETIRED)
    (asserts! (>= (get balance sender-balance) amount) ERR_INSUFFICIENT_CREDITS)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update balances
    (map-set balances
      { owner: sender, project-id: (get project-id credit-data) }
      { balance: (- (get balance sender-balance) amount) }
    )
    (map-set balances
      { owner: recipient, project-id: (get project-id credit-data) }
      { balance: (+ (get balance recipient-balance) amount) }
    )
    
    ;; Update credit ownership if full transfer
    (if (is-eq amount (get amount credit-data))
      (begin
        (map-set carbon-credits
          { credit-id: credit-id }
          (merge credit-data { owner: recipient })
        )
        true
      )
      true
    )
    
    (ok true)
  )
)

;; Retire Credits
(define-public (retire-credits
  (credit-id uint)
  (amount uint)
  (reason (string-ascii 256))
)
  (let
    (
      (credit-data (unwrap! (map-get? carbon-credits { credit-id: credit-id }) ERR_NOT_FOUND))
      (owner-balance (default-to { balance: u0 } (map-get? balances { owner: tx-sender, project-id: (get project-id credit-data) })))
      (current-supply (default-to { total-supply: u0, retired-supply: u0 } (map-get? project-supplies { project-id: (get project-id credit-data) })))
      (retirement-id (var-get next-retirement-id))
      (current-block burn-block-height)
    )
    (asserts! (not (get is-retired credit-data)) ERR_CREDIT_RETIRED)
    (asserts! (>= (get balance owner-balance) amount) ERR_INSUFFICIENT_CREDITS)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Create retirement record
    (map-set retirement-records
      { retirement-id: retirement-id }
      {
        credit-id: credit-id,
        retired-by: tx-sender,
        amount: amount,
        reason: reason,
        timestamp: current-block
      }
    )
    
    ;; Update balances
    (map-set balances
      { owner: tx-sender, project-id: (get project-id credit-data) }
      { balance: (- (get balance owner-balance) amount) }
    )
    
    ;; Update project supply
    (map-set project-supplies
      { project-id: (get project-id credit-data) }
      { total-supply: (get total-supply current-supply), retired-supply: (+ (get retired-supply current-supply) amount) }
    )
    
    ;; Mark credit as retired if full amount
    (if (is-eq amount (get amount credit-data))
      (begin
        (map-set carbon-credits
          { credit-id: credit-id }
          (merge credit-data { is-retired: true, retired-by: (some tx-sender), retired-at: (some current-block) })
        )
        true
      )
      true
    )
    
    ;; Update global counters
    (var-set next-retirement-id (+ retirement-id u1))
    (var-set total-credits-retired (+ (var-get total-credits-retired) amount))
    
    (ok retirement-id)
  )
)

;; Read-only Functions

(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

(define-read-only (get-credit (credit-id uint))
  (map-get? carbon-credits { credit-id: credit-id })
)

(define-read-only (get-balance (owner principal) (project-id uint))
  (default-to { balance: u0 } (map-get? balances { owner: owner, project-id: project-id }))
)

(define-read-only (get-project-supply (project-id uint))
  (default-to { total-supply: u0, retired-supply: u0 } (map-get? project-supplies { project-id: project-id }))
)

(define-read-only (get-retirement-record (retirement-id uint))
  (map-get? retirement-records { retirement-id: retirement-id })
)

(define-read-only (get-total-minted)
  (var-get total-credits-minted)
)

(define-read-only (get-total-retired)
  (var-get total-credits-retired)
)

(define-read-only (get-next-credit-id)
  (var-get next-credit-id)
)

(define-read-only (get-next-project-id)
  (var-get next-project-id)
)

