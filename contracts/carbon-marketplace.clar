;; Carbon Marketplace Contract
;; Enable peer-to-peer carbon credit trading, facilitate bulk purchases for enterprises,
;; implement price discovery mechanisms, manage escrow for transactions, and distribute revenue to project developers

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_NOT_FOUND (err u201))
(define-constant ERR_INVALID_AMOUNT (err u202))
(define-constant ERR_INSUFFICIENT_FUNDS (err u203))
(define-constant ERR_ORDER_ALREADY_EXISTS (err u204))
(define-constant ERR_ORDER_EXPIRED (err u205))
(define-constant ERR_INVALID_PRICE (err u206))
(define-constant ERR_ORDER_CANCELLED (err u207))
(define-constant ERR_SELF_TRADE (err u208))

;; Platform fee in basis points (100 = 1%)
(define-constant PLATFORM_FEE_BPS u100)
(define-constant DEVELOPER_SHARE_BPS u500) ;; 5% to project developer

;; Data Variables
(define-data-var next-order-id uint u1)
(define-data-var total-volume uint u0)
(define-data-var total-trades uint u0)
(define-data-var platform-fee-collected uint u0)

;; Order Types
(define-constant ORDER_TYPE_BUY u1)
(define-constant ORDER_TYPE_SELL u2)
(define-constant ORDER_STATUS_ACTIVE u1)
(define-constant ORDER_STATUS_FILLED u2)
(define-constant ORDER_STATUS_CANCELLED u3)
(define-constant ORDER_STATUS_EXPIRED u4)

;; Trading Order Structure
(define-map orders
  { order-id: uint }
  {
    project-id: uint,
    trader: principal,
    order-type: uint, ;; 1 = buy, 2 = sell
    amount: uint,
    price-per-credit: uint, ;; in micro-STX
    total-value: uint,
    filled-amount: uint,
    status: uint,
    expiry-block: uint,
    created-at: uint
  }
)

;; Market Data by Project
(define-map market-data
  { project-id: uint }
  {
    last-price: uint,
    volume-24h: uint,
    total-volume: uint,
    best-bid: uint,
    best-ask: uint,
    last-updated: uint
  }
)

;; Escrow for Active Orders
(define-map order-escrow
  { order-id: uint }
  { escrowed-amount: uint }
)

;; Trade History
(define-map trades
  { trade-id: uint }
  {
    buy-order-id: uint,
    sell-order-id: uint,
    project-id: uint,
    buyer: principal,
    seller: principal,
    amount: uint,
    price-per-credit: uint,
    total-value: uint,
    platform-fee: uint,
    developer-fee: uint,
    timestamp: uint
  }
)

(define-data-var next-trade-id uint u1)

;; Revenue Tracking
(define-map developer-revenue
  { project-id: uint, developer: principal }
  { total-earned: uint, withdrawable: uint }
)

;; User Trading Stats
(define-map user-stats
  { user: principal }
  {
    total-bought: uint,
    total-sold: uint,
    total-volume: uint,
    trade-count: uint
  }
)

;; Create Buy Order
(define-public (create-buy-order
  (project-id uint)
  (amount uint)
  (price-per-credit uint)
  (expiry-blocks uint)
)
  (let
    (
      (order-id (var-get next-order-id))
      (total-value (* amount price-per-credit))
      (current-block burn-block-height)
    )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> price-per-credit u0) ERR_INVALID_PRICE)
    (asserts! (> expiry-blocks u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer STX to escrow
    (try! (stx-transfer? total-value tx-sender (as-contract tx-sender)))
    
    ;; Create order
    (map-set orders
      { order-id: order-id }
      {
        project-id: project-id,
        trader: tx-sender,
        order-type: ORDER_TYPE_BUY,
        amount: amount,
        price-per-credit: price-per-credit,
        total-value: total-value,
        filled-amount: u0,
        status: ORDER_STATUS_ACTIVE,
        expiry-block: (+ current-block expiry-blocks),
        created-at: current-block
      }
    )
    
    ;; Set escrow
    (map-set order-escrow
      { order-id: order-id }
      { escrowed-amount: total-value }
    )
    
    ;; Update market data
    (update-market-bid project-id price-per-credit)
    
    (var-set next-order-id (+ order-id u1))
    (ok order-id)
  )
)

;; Create Sell Order
(define-public (create-sell-order
  (project-id uint)
  (amount uint)
  (price-per-credit uint)
  (expiry-blocks uint)
)
  (let
    (
      (order-id (var-get next-order-id))
      (total-value (* amount price-per-credit))
      (current-block burn-block-height)
    )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> price-per-credit u0) ERR_INVALID_PRICE)
    (asserts! (> expiry-blocks u0) ERR_INVALID_AMOUNT)
    
    ;; Note: In a complete implementation, we would verify the seller has the credits
    ;; For this demo, we assume the verification is done elsewhere
    
    ;; Create order
    (map-set orders
      { order-id: order-id }
      {
        project-id: project-id,
        trader: tx-sender,
        order-type: ORDER_TYPE_SELL,
        amount: amount,
        price-per-credit: price-per-credit,
        total-value: total-value,
        filled-amount: u0,
        status: ORDER_STATUS_ACTIVE,
        expiry-block: (+ current-block expiry-blocks),
        created-at: current-block
      }
    )
    
    ;; Update market data
    (update-market-ask project-id price-per-credit)
    
    (var-set next-order-id (+ order-id u1))
    (ok order-id)
  )
)

;; Execute Trade
(define-public (execute-trade
  (buy-order-id uint)
  (sell-order-id uint)
  (trade-amount uint)
)
  (let
    (
      (buy-order (unwrap! (map-get? orders { order-id: buy-order-id }) ERR_NOT_FOUND))
      (sell-order (unwrap! (map-get? orders { order-id: sell-order-id }) ERR_NOT_FOUND))
      (trade-id (var-get next-trade-id))
      (trade-price (get price-per-credit sell-order))
      (total-value (* trade-amount trade-price))
      (platform-fee (/ (* total-value PLATFORM_FEE_BPS) u10000))
      (developer-fee (/ (* total-value DEVELOPER_SHARE_BPS) u10000))
      (seller-proceeds (- total-value (+ platform-fee developer-fee)))
      (current-block burn-block-height)
    )
    ;; Validate orders
    (asserts! (is-eq (get project-id buy-order) (get project-id sell-order)) ERR_NOT_FOUND)
    (asserts! (is-eq (get status buy-order) ORDER_STATUS_ACTIVE) ERR_NOT_FOUND)
    (asserts! (is-eq (get status sell-order) ORDER_STATUS_ACTIVE) ERR_NOT_FOUND)
    (asserts! (not (is-eq (get trader buy-order) (get trader sell-order))) ERR_SELF_TRADE)
    (asserts! (< current-block (get expiry-block buy-order)) ERR_ORDER_EXPIRED)
    (asserts! (< current-block (get expiry-block sell-order)) ERR_ORDER_EXPIRED)
    (asserts! (<= (get price-per-credit sell-order) (get price-per-credit buy-order)) ERR_INVALID_PRICE)
    (asserts! (> trade-amount u0) ERR_INVALID_AMOUNT)
    
    ;; Check sufficient amounts available
    (asserts! (<= trade-amount (- (get amount buy-order) (get filled-amount buy-order))) ERR_INSUFFICIENT_FUNDS)
    (asserts! (<= trade-amount (- (get amount sell-order) (get filled-amount sell-order))) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer funds from escrow to seller
    (try! (as-contract (stx-transfer? seller-proceeds tx-sender (get trader sell-order))))
    
    ;; Transfer platform fee
    (try! (as-contract (stx-transfer? platform-fee tx-sender CONTRACT_OWNER)))
    
    ;; Track developer revenue (for later withdrawal)
    (update-developer-revenue (get project-id sell-order) developer-fee)
    
    ;; Record trade
    (map-set trades
      { trade-id: trade-id }
      {
        buy-order-id: buy-order-id,
        sell-order-id: sell-order-id,
        project-id: (get project-id buy-order),
        buyer: (get trader buy-order),
        seller: (get trader sell-order),
        amount: trade-amount,
        price-per-credit: trade-price,
        total-value: total-value,
        platform-fee: platform-fee,
        developer-fee: developer-fee,
        timestamp: current-block
      }
    )
    
    ;; Update order filled amounts
    (map-set orders
      { order-id: buy-order-id }
      (merge buy-order { filled-amount: (+ (get filled-amount buy-order) trade-amount) })
    )
    (map-set orders
      { order-id: sell-order-id }
      (merge sell-order { filled-amount: (+ (get filled-amount sell-order) trade-amount) })
    )
    
    ;; Update user stats
    (update-user-stats (get trader buy-order) trade-amount total-value true)
    (update-user-stats (get trader sell-order) trade-amount total-value false)
    
    ;; Update market data
    (update-market-data (get project-id buy-order) trade-price total-value)
    
    ;; Update global stats
    (var-set total-volume (+ (var-get total-volume) total-value))
    (var-set total-trades (+ (var-get total-trades) u1))
    (var-set platform-fee-collected (+ (var-get platform-fee-collected) platform-fee))
    (var-set next-trade-id (+ trade-id u1))
    
    (ok trade-id)
  )
)

;; Cancel Order
(define-public (cancel-order (order-id uint))
  (let
    (
      (order-data (unwrap! (map-get? orders { order-id: order-id }) ERR_NOT_FOUND))
      (escrow-data (map-get? order-escrow { order-id: order-id }))
    )
    (asserts! (is-eq tx-sender (get trader order-data)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status order-data) ORDER_STATUS_ACTIVE) ERR_ORDER_CANCELLED)
    
    ;; Refund escrow if buy order
    (if (is-eq (get order-type order-data) ORDER_TYPE_BUY)
      (match escrow-data
        escrow-info (try! (as-contract (stx-transfer? (get escrowed-amount escrow-info) tx-sender (get trader order-data))))
        true
      )
      true
    )
    
    ;; Update order status
    (map-set orders
      { order-id: order-id }
      (merge order-data { status: ORDER_STATUS_CANCELLED })
    )
    
    (ok true)
  )
)

;; Developer Revenue Withdrawal
(define-public (withdraw-developer-revenue (project-id uint))
  (let
    (
      (revenue-data (default-to { total-earned: u0, withdrawable: u0 } 
                     (map-get? developer-revenue { project-id: project-id, developer: tx-sender })))
      (withdrawable (get withdrawable revenue-data))
    )
    (asserts! (> withdrawable u0) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer revenue to developer
    (try! (as-contract (stx-transfer? withdrawable tx-sender tx-sender)))
    
    ;; Update revenue record
    (map-set developer-revenue
      { project-id: project-id, developer: tx-sender }
      (merge revenue-data { withdrawable: u0 })
    )
    
    (ok withdrawable)
  )
)

;; Private Helper Functions

(define-private (update-market-bid (project-id uint) (bid-price uint))
  (let
    (
      (current-data (default-to 
        { last-price: u0, volume-24h: u0, total-volume: u0, best-bid: u0, best-ask: u0, last-updated: u0 }
        (map-get? market-data { project-id: project-id })))
    )
    (map-set market-data
      { project-id: project-id }
      (merge current-data { 
        best-bid: (if (> bid-price (get best-bid current-data)) bid-price (get best-bid current-data)),
        last-updated: burn-block-height
      })
    )
  )
)

(define-private (update-market-ask (project-id uint) (ask-price uint))
  (let
    (
      (current-data (default-to 
        { last-price: u0, volume-24h: u0, total-volume: u0, best-bid: u0, best-ask: u0, last-updated: u0 }
        (map-get? market-data { project-id: project-id })))
    )
    (map-set market-data
      { project-id: project-id }
      (merge current-data { 
        best-ask: (if (or (is-eq (get best-ask current-data) u0) (< ask-price (get best-ask current-data))) 
                     ask-price (get best-ask current-data)),
        last-updated: burn-block-height
      })
    )
  )
)

(define-private (update-market-data (project-id uint) (trade-price uint) (trade-value uint))
  (let
    (
      (current-data (default-to 
        { last-price: u0, volume-24h: u0, total-volume: u0, best-bid: u0, best-ask: u0, last-updated: u0 }
        (map-get? market-data { project-id: project-id })))
    )
    (map-set market-data
      { project-id: project-id }
      (merge current-data { 
        last-price: trade-price,
        total-volume: (+ (get total-volume current-data) trade-value),
        last-updated: burn-block-height
      })
    )
  )
)

(define-private (update-developer-revenue (project-id uint) (revenue-amount uint))
  (let
    (
      ;; Note: We would need to get the developer from the project registry
      ;; For this demo, we use the contract owner
      (developer CONTRACT_OWNER)
      (current-revenue (default-to { total-earned: u0, withdrawable: u0 } 
                       (map-get? developer-revenue { project-id: project-id, developer: developer })))
    )
    (map-set developer-revenue
      { project-id: project-id, developer: developer }
      {
        total-earned: (+ (get total-earned current-revenue) revenue-amount),
        withdrawable: (+ (get withdrawable current-revenue) revenue-amount)
      }
    )
  )
)

(define-private (update-user-stats (user principal) (amount uint) (value uint) (is-buy bool))
  (let
    (
      (current-stats (default-to { total-bought: u0, total-sold: u0, total-volume: u0, trade-count: u0 }
                     (map-get? user-stats { user: user })))
    )
    (map-set user-stats
      { user: user }
      {
        total-bought: (if is-buy (+ (get total-bought current-stats) amount) (get total-bought current-stats)),
        total-sold: (if is-buy (get total-sold current-stats) (+ (get total-sold current-stats) amount)),
        total-volume: (+ (get total-volume current-stats) value),
        trade-count: (+ (get trade-count current-stats) u1)
      }
    )
  )
)

;; Read-only Functions

(define-read-only (get-order (order-id uint))
  (map-get? orders { order-id: order-id })
)

(define-read-only (get-trade (trade-id uint))
  (map-get? trades { trade-id: trade-id })
)

(define-read-only (get-market-data (project-id uint))
  (map-get? market-data { project-id: project-id })
)

(define-read-only (get-developer-revenue (project-id uint) (developer principal))
  (map-get? developer-revenue { project-id: project-id, developer: developer })
)

(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

(define-read-only (get-platform-stats)
  {
    total-volume: (var-get total-volume),
    total-trades: (var-get total-trades),
    platform-fee-collected: (var-get platform-fee-collected),
    next-order-id: (var-get next-order-id),
    next-trade-id: (var-get next-trade-id)
  }
)

