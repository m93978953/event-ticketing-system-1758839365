;; Event Ticketing System Contract
;; Issue event tickets with controlled resale pricing and authenticity verification

;; Constants
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-EVENT-NOT-FOUND (err u402))
(define-constant ERR-TICKET-NOT-FOUND (err u403))
(define-constant ERR-INVALID-PRICE (err u404))
(define-constant ERR-SOLD-OUT (err u405))
(define-constant ERR-EVENT-EXPIRED (err u406))
(define-constant ERR-INVALID-RESALE-PRICE (err u407))
(define-constant ERR-NOT-OWNER (err u408))
(define-constant ERR-ALREADY-USED (err u409))
(define-constant ERR-TRANSFER-BLOCKED (err u410))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-RESALE-MARKUP u150) ;; 150% of original price
(define-constant PLATFORM-FEE u5) ;; 5% platform fee

;; Data Variables
(define-data-var next-event-id uint u1)
(define-data-var next-ticket-id uint u1)
(define-data-var total-events uint u0)
(define-data-var total-tickets-sold uint u0)
(define-data-var platform-revenue uint u0)

;; Data Maps
(define-map events
  { event-id: uint }
  {
    organizer: principal,
    name: (string-ascii 100),
    venue: (string-ascii 100),
    event-date: uint,
    total-tickets: uint,
    tickets-sold: uint,
    base-price: uint,
    resale-allowed: bool,
    created-at: uint,
    active: bool
  }
)

(define-map tickets
  { ticket-id: uint }
  {
    event-id: uint,
    owner: principal,
    original-price: uint,
    current-price: uint,
    tier: (string-ascii 50),
    seat-number: (string-ascii 20),
    used: bool,
    for-sale: bool,
    issued-at: uint,
    transfer-count: uint
  }
)

(define-map ticket-sales
  { sale-id: uint }
  {
    ticket-id: uint,
    seller: principal,
    buyer: principal,
    price: uint,
    sale-type: (string-ascii 20),
    timestamp: uint
  }
)

(define-map user-tickets
  { user: principal, ticket-index: uint }
  { ticket-id: uint }
)

(define-map user-ticket-counts
  { user: principal }
  { count: uint }
)

(define-map event-revenues
  { event-id: uint }
  {
    primary-sales: uint,
    resale-fees: uint,
    total-revenue: uint
  }
)

;; Private Functions
(define-private (calculate-platform-fee (price uint))
  (/ (* price PLATFORM-FEE) u100)
)

(define-private (is-valid-resale-price (original-price uint) (resale-price uint))
  (<= resale-price (/ (* original-price MAX-RESALE-MARKUP) u100))
)

(define-private (increment-user-ticket-count (user principal))
  (let (
    (current-count (default-to u0 (get count (map-get? user-ticket-counts { user: user }))))
    (new-count (+ current-count u1))
  )
    (map-set user-ticket-counts { user: user } { count: new-count })
    new-count
  )
)

(define-private (add-user-ticket (user principal) (ticket-id uint))
  (let (
    (ticket-index (- (increment-user-ticket-count user) u1))
  )
    (map-set user-tickets { user: user, ticket-index: ticket-index } { ticket-id: ticket-id })
    (ok ticket-index)
  )
)

;; Public Functions
(define-public (create-event (name (string-ascii 100)) (venue (string-ascii 100)) (event-date uint) (total-tickets uint) (base-price uint) (resale-allowed bool))
  (let (
    (event-id (var-get next-event-id))
    (organizer tx-sender)
  )
    (asserts! (> total-tickets u0) ERR-INVALID-PRICE)
    (asserts! (> base-price u0) ERR-INVALID-PRICE)
    (asserts! (> event-date stacks-block-height) ERR-EVENT-EXPIRED)
    
    (map-set events
      { event-id: event-id }
      {
        organizer: organizer,
        name: name,
        venue: venue,
        event-date: event-date,
        total-tickets: total-tickets,
        tickets-sold: u0,
        base-price: base-price,
        resale-allowed: resale-allowed,
        created-at: stacks-block-height,
        active: true
      }
    )
    
    (map-set event-revenues
      { event-id: event-id }
      {
        primary-sales: u0,
        resale-fees: u0,
        total-revenue: u0
      }
    )
    
    (var-set next-event-id (+ event-id u1))
    (var-set total-events (+ (var-get total-events) u1))
    
    (ok event-id)
  )
)

(define-public (purchase-ticket (event-id uint) (tier (string-ascii 50)) (seat-number (string-ascii 20)))
  (let (
    (event-data (unwrap! (map-get? events { event-id: event-id }) ERR-EVENT-NOT-FOUND))
    (ticket-id (var-get next-ticket-id))
    (buyer tx-sender)
    (base-price (get base-price event-data))
    (platform-fee (calculate-platform-fee base-price))
    (total-cost (+ base-price platform-fee))
  )
    (asserts! (get active event-data) ERR-EVENT-EXPIRED)
    (asserts! (< (get tickets-sold event-data) (get total-tickets event-data)) ERR-SOLD-OUT)
    (asserts! (< stacks-block-height (get event-date event-data)) ERR-EVENT-EXPIRED)
    
    ;; Create ticket
    (map-set tickets
      { ticket-id: ticket-id }
      {
        event-id: event-id,
        owner: buyer,
        original-price: base-price,
        current-price: base-price,
        tier: tier,
        seat-number: seat-number,
        used: false,
        for-sale: false,
        issued-at: stacks-block-height,
        transfer-count: u0
      }
    )
    
    ;; Update event
    (map-set events
      { event-id: event-id }
      (merge event-data { tickets-sold: (+ (get tickets-sold event-data) u1) })
    )
    
    ;; Add to user's tickets
    (unwrap-panic (add-user-ticket buyer ticket-id))
    
    ;; Update revenues
    (let (
      (current-revenue (default-to { primary-sales: u0, resale-fees: u0, total-revenue: u0 }
                        (map-get? event-revenues { event-id: event-id })))
    )
      (map-set event-revenues
        { event-id: event-id }
        {
          primary-sales: (+ (get primary-sales current-revenue) base-price),
          resale-fees: (get resale-fees current-revenue),
          total-revenue: (+ (get total-revenue current-revenue) base-price)
        }
      )
    )
    
    ;; Update global counters
    (var-set next-ticket-id (+ ticket-id u1))
    (var-set total-tickets-sold (+ (var-get total-tickets-sold) u1))
    (var-set platform-revenue (+ (var-get platform-revenue) platform-fee))
    
    (ok ticket-id)
  )
)

(define-public (list-ticket-for-sale (ticket-id uint) (sale-price uint))
  (let (
    (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
    (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) ERR-EVENT-NOT-FOUND))
    (original-price (get original-price ticket-data))
  )
    (asserts! (is-eq tx-sender (get owner ticket-data)) ERR-NOT-OWNER)
    (asserts! (not (get used ticket-data)) ERR-ALREADY-USED)
    (asserts! (get resale-allowed event-data) ERR-TRANSFER-BLOCKED)
    (asserts! (> sale-price u0) ERR-INVALID-PRICE)
    (asserts! (is-valid-resale-price original-price sale-price) ERR-INVALID-RESALE-PRICE)
    
    (map-set tickets
      { ticket-id: ticket-id }
      (merge ticket-data {
        for-sale: true,
        current-price: sale-price
      })
    )
    
    (ok true)
  )
)

(define-public (buy-resale-ticket (ticket-id uint))
  (let (
    (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
    (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) ERR-EVENT-NOT-FOUND))
    (seller (get owner ticket-data))
    (buyer tx-sender)
    (sale-price (get current-price ticket-data))
    (platform-fee (calculate-platform-fee sale-price))
  )
    (asserts! (get for-sale ticket-data) ERR-NOT-AUTHORIZED)
    (asserts! (not (get used ticket-data)) ERR-ALREADY-USED)
    (asserts! (not (is-eq buyer seller)) ERR-NOT-AUTHORIZED)
    (asserts! (< stacks-block-height (get event-date event-data)) ERR-EVENT-EXPIRED)
    
    ;; Transfer ownership
    (map-set tickets
      { ticket-id: ticket-id }
      (merge ticket-data {
        owner: buyer,
        for-sale: false,
        transfer-count: (+ (get transfer-count ticket-data) u1)
      })
    )
    
    ;; Update user ticket tracking
    (unwrap-panic (add-user-ticket buyer ticket-id))
    
    ;; Update event revenue
    (let (
      (current-revenue (default-to { primary-sales: u0, resale-fees: u0, total-revenue: u0 }
                        (map-get? event-revenues { event-id: (get event-id ticket-data) })))
    )
      (map-set event-revenues
        { event-id: (get event-id ticket-data) }
        {
          primary-sales: (get primary-sales current-revenue),
          resale-fees: (+ (get resale-fees current-revenue) platform-fee),
          total-revenue: (+ (get total-revenue current-revenue) platform-fee)
        }
      )
    )
    
    (var-set platform-revenue (+ (var-get platform-revenue) platform-fee))
    
    (ok true)
  )
)

(define-public (use-ticket (ticket-id uint))
  (let (
    (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
    (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) ERR-EVENT-NOT-FOUND))
  )
    (asserts! (or (is-eq tx-sender (get owner ticket-data)) 
                  (is-eq tx-sender (get organizer event-data))) ERR-NOT-AUTHORIZED)
    (asserts! (not (get used ticket-data)) ERR-ALREADY-USED)
    
    (map-set tickets
      { ticket-id: ticket-id }
      (merge ticket-data { used: true, for-sale: false })
    )
    
    (ok true)
  )
)

;; Read-only Functions
(define-read-only (get-event (event-id uint))
  (map-get? events { event-id: event-id })
)

(define-read-only (get-ticket (ticket-id uint))
  (map-get? tickets { ticket-id: ticket-id })
)

(define-read-only (get-user-ticket (user principal) (ticket-index uint))
  (map-get? user-tickets { user: user, ticket-index: ticket-index })
)

(define-read-only (get-user-ticket-count (user principal))
  (default-to u0 (get count (map-get? user-ticket-counts { user: user })))
)

(define-read-only (get-event-revenue (event-id uint))
  (map-get? event-revenues { event-id: event-id })
)

(define-read-only (get-platform-stats)
  {
    total-events: (var-get total-events),
    total-tickets-sold: (var-get total-tickets-sold),
    platform-revenue: (var-get platform-revenue),
    next-event-id: (var-get next-event-id),
    next-ticket-id: (var-get next-ticket-id)
  }
)

(define-read-only (calculate-resale-limit (original-price uint))
  (/ (* original-price MAX-RESALE-MARKUP) u100)
)

(define-read-only (get-ticket-availability (event-id uint))
  (match (map-get? events { event-id: event-id })
    event-data
    (some {
      available: (- (get total-tickets event-data) (get tickets-sold event-data)),
      total: (get total-tickets event-data),
      sold: (get tickets-sold event-data)
    })
    none
  )
)

