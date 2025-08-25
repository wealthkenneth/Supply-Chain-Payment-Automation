;; Supply Chain Payment Automation Smart Contract
;; This contract automates payments based on supply chain milestones

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ORDER-NOT-FOUND (err u101))
(define-constant ERR-INVALID-STATUS (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-ALREADY-PAID (err u104))
(define-constant ERR-MILESTONE-NOT-REACHED (err u105))

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Order status constants
(define-constant STATUS-CREATED u0)
(define-constant STATUS-MANUFACTURED u1)
(define-constant STATUS-SHIPPED u2)
(define-constant STATUS-DELIVERED u3)
(define-constant STATUS-COMPLETED u4)

;; Data structures
(define-map orders
  { order-id: uint }
  {
    buyer: principal,
    supplier: principal,
    manufacturer: principal,
    shipper: principal,
    total-amount: uint,
    current-status: uint,
    created-at: uint,
    milestones: {
      manufacture-payment: uint,
      shipping-payment: uint,
      delivery-payment: uint
    },
    payments-made: {
      manufacture-paid: bool,
      shipping-paid: bool,
      delivery-paid: bool
    }
  }
)

;; Track escrow balances for each order
(define-map order-escrow
  { order-id: uint }
  { balance: uint }
)

;; Order counter
(define-data-var order-counter uint u0)

;; Authorized updaters for each role
(define-map authorized-updaters
  { order-id: uint, role: (string-ascii 20) }
  { updater: principal }
)

;; Create a new supply chain order
(define-public (create-order 
  (supplier principal)
  (manufacturer principal) 
  (shipper principal)
  (total-amount uint)
  (manufacture-payment uint)
  (shipping-payment uint)
  (delivery-payment uint))
  (let ((order-id (+ (var-get order-counter) u1)))
    (asserts! (> total-amount u0) ERR-INVALID-STATUS)
    (asserts! (is-eq (+ manufacture-payment shipping-payment delivery-payment) total-amount) ERR-INVALID-STATUS)
    
    ;; Create the order
    (map-set orders
      { order-id: order-id }
      {
        buyer: tx-sender,
        supplier: supplier,
        manufacturer: manufacturer,
        shipper: shipper,
        total-amount: total-amount,
        current-status: STATUS-CREATED,
        created-at: u0,
        milestones: {
          manufacture-payment: manufacture-payment,
          shipping-payment: shipping-payment,
          delivery-payment: delivery-payment
        },
        payments-made: {
          manufacture-paid: false,
          shipping-paid: false,
          delivery-paid: false
        }
      }
    )
    
    ;; Initialize escrow balance
    (map-set order-escrow
      { order-id: order-id }
      { balance: u0 }
    )
    
    ;; Set authorized updaters
    (map-set authorized-updaters { order-id: order-id, role: "manufacturer" } { updater: manufacturer })
    (map-set authorized-updaters { order-id: order-id, role: "shipper" } { updater: shipper })
    (map-set authorized-updaters { order-id: order-id, role: "supplier" } { updater: supplier })
    
    ;; Update counter
    (var-set order-counter order-id)
    
    (ok order-id)
  )
)

;; Fund escrow for an order
(define-public (fund-escrow (order-id uint) (amount uint))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) ERR-ORDER-NOT-FOUND))
        (current-balance (default-to u0 (get balance (map-get? order-escrow { order-id: order-id })))))
    
    ;; Only buyer can fund escrow
    (asserts! (is-eq tx-sender (get buyer order)) ERR-NOT-AUTHORIZED)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update escrow balance
    (map-set order-escrow
      { order-id: order-id }
      { balance: (+ current-balance amount) }
    )
    
    (ok true)
  )
)

;; Update order status (can trigger automatic payments)
(define-public (update-order-status (order-id uint) (new-status uint))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) ERR-ORDER-NOT-FOUND)))
    
    ;; Validate status progression
    (asserts! (> new-status (get current-status order)) ERR-INVALID-STATUS)
    (asserts! (<= new-status STATUS-COMPLETED) ERR-INVALID-STATUS)
    
    ;; Check authorization based on status being updated to
    (asserts! (is-authorized-for-status tx-sender order-id new-status) ERR-NOT-AUTHORIZED)
    
    ;; Update status
    (map-set orders
      { order-id: order-id }
      (merge order { current-status: new-status })
    )
    
    ;; Trigger automatic payment if milestone reached
    (try! (process-milestone-payment order-id new-status))
    
    (ok true)
  )
)

;; Check if sender is authorized to update to specific status
(define-private (is-authorized-for-status (sender principal) (order-id uint) (status uint))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) false)))
    (if (is-eq status STATUS-MANUFACTURED)
        ;; Manufacturer can update to MANUFACTURED
        (is-eq sender (get manufacturer order))
        (if (is-eq status STATUS-SHIPPED)
            ;; Shipper can update to SHIPPED  
            (is-eq sender (get shipper order))
            (if (is-eq status STATUS-DELIVERED)
                ;; Buyer can update to DELIVERED
                (is-eq sender (get buyer order))
                (if (is-eq status STATUS-COMPLETED)
                    ;; Supplier can update to COMPLETED
                    (is-eq sender (get supplier order))
                    ;; Default false
                    false))))
  )
)

;; Process milestone payments automatically
(define-private (process-milestone-payment (order-id uint) (status uint))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) ERR-ORDER-NOT-FOUND)))
    (if (and (is-eq status STATUS-MANUFACTURED) 
             (not (get manufacture-paid (get payments-made order))))
        ;; Manufacturing completed - pay manufacturer
        (make-payment order-id 
                     (get manufacturer order) 
                     (get manufacture-payment (get milestones order))
                     "manufacture-paid")
        (if (and (is-eq status STATUS-SHIPPED)
                 (not (get shipping-paid (get payments-made order))))
            ;; Shipping completed - pay shipper  
            (make-payment order-id 
                         (get shipper order) 
                         (get shipping-payment (get milestones order))
                         "shipping-paid")
            (if (and (is-eq status STATUS-DELIVERED)
                     (not (get delivery-paid (get payments-made order))))
                ;; Delivery completed - pay supplier
                (make-payment order-id 
                             (get supplier order) 
                             (get delivery-payment (get milestones order))
                             "delivery-paid")
                ;; Default - no payment needed
                (ok true))))
  )
)

;; Make payment from escrow
(define-private (make-payment (order-id uint) (recipient principal) (amount uint) (payment-type (string-ascii 20)))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) ERR-ORDER-NOT-FOUND))
        (escrow (unwrap! (map-get? order-escrow { order-id: order-id }) ERR-ORDER-NOT-FOUND)))
    
    ;; Check sufficient escrow balance
    (asserts! (>= (get balance escrow) amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer payment
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    
    ;; Update escrow balance
    (map-set order-escrow
      { order-id: order-id }
      { balance: (- (get balance escrow) amount) }
    )
    
    ;; Update payment status
    (let ((updated-payments 
           (if (is-eq payment-type "manufacture-paid")
               (merge (get payments-made order) { manufacture-paid: true })
               (if (is-eq payment-type "shipping-paid") 
                   (merge (get payments-made order) { shipping-paid: true })
                   (merge (get payments-made order) { delivery-paid: true })))))
      (map-set orders
        { order-id: order-id }
        (merge order { payments-made: updated-payments }))
    )
    
    (ok true)
  )
)

;; Emergency withdrawal by buyer (if supplier fails to deliver)
;; Modified to use order counter difference instead of block-height
(define-public (emergency-withdraw (order-id uint))
  (let ((order (unwrap! (map-get? orders { order-id: order-id }) ERR-ORDER-NOT-FOUND))
        (escrow (unwrap! (map-get? order-escrow { order-id: order-id }) ERR-ORDER-NOT-FOUND))
        (current-counter (var-get order-counter)))
    
    ;; Only buyer can withdraw
    (asserts! (is-eq tx-sender (get buyer order)) ERR-NOT-AUTHORIZED)
    
    ;; Can only withdraw if order is not completed and is an older order
    ;; Using order-id difference as a time proxy (at least 100 orders old)
    (asserts! (< (get current-status order) STATUS-COMPLETED) ERR-INVALID-STATUS)
    (asserts! (>= (- current-counter order-id) u100) ERR-MILESTONE-NOT-REACHED)
    
    ;; Transfer remaining balance back to buyer
    (let ((remaining-balance (get balance escrow)))
      (if (> remaining-balance u0)
          (begin
            (try! (as-contract (stx-transfer? remaining-balance tx-sender (get buyer order))))
            (map-set order-escrow { order-id: order-id } { balance: u0 })
            (ok remaining-balance))
          (ok u0)))
  )
)

;; Read-only functions

;; Get order details
(define-read-only (get-order (order-id uint))
  (map-get? orders { order-id: order-id })
)

;; Get escrow balance
(define-read-only (get-escrow-balance (order-id uint))
  (default-to u0 (get balance (map-get? order-escrow { order-id: order-id })))
)

;; Get current order counter
(define-read-only (get-order-counter)
  (var-get order-counter)
)

;; Check if all payments are made
(define-read-only (are-all-payments-made (order-id uint))
  (match (map-get? orders { order-id: order-id })
    order (let ((payments (get payments-made order)))
            (and (get manufacture-paid payments)
                 (get shipping-paid payments) 
                 (get delivery-paid payments)))
    false
  )
)