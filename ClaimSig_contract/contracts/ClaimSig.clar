;; ClaimSig
;; Evaluates insurance-claim assessor objectivity, turnaround speed,
;; and payout-accuracy track records on-chain.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER            (err u100))
(define-constant ERR-NOT-AUTHORIZED       (err u101))
(define-constant ERR-ASSESSOR-NOT-FOUND   (err u102))
(define-constant ERR-CLAIM-NOT-FOUND      (err u103))
(define-constant ERR-ALREADY-REGISTERED   (err u104))
(define-constant ERR-ALREADY-EVALUATED    (err u105))
(define-constant ERR-INVALID-SCORE        (err u106))
(define-constant ERR-INVALID-STATUS       (err u107))
(define-constant ERR-CLAIM-NOT-CLOSED     (err u108))
(define-constant ERR-SELF-EVALUATION      (err u109))
(define-constant ERR-NOT-CLAIM-OWNER      (err u110))
(define-constant ERR-ZERO-AMOUNT          (err u111))
(define-constant ERR-ALREADY-DISPUTED     (err u113))

;; Claim status codes
(define-constant STATUS-OPEN       u1)
(define-constant STATUS-ASSESSED   u2)
(define-constant STATUS-APPROVED   u3)
(define-constant STATUS-REJECTED   u4)
(define-constant STATUS-DISPUTED   u5)
(define-constant STATUS-CLOSED     u6)

;; Score bounds (1-100 inclusive)
(define-constant SCORE-MIN u1)
(define-constant SCORE-MAX u100)

;; ============================================================
;; Data maps and variables
;; ============================================================

;; Tracks next IDs
(define-data-var next-claim-id    uint u1)
(define-data-var next-assessor-id uint u1)

;; Registered assessors
(define-map assessors
  { assessor-id: uint }
  {
    address:            principal,
    name:               (string-ascii 64),
    registered-at:      uint,
    is-active:          bool,
    total-claims:       uint,
    total-approved:     uint,
    total-rejected:     uint,
    total-disputed:     uint,
    ;; Aggregate score accumulators (sum / count = average)
    objectivity-sum:    uint,
    speed-sum:          uint,
    accuracy-sum:       uint,
    evaluation-count:   uint
  }
)

;; Reverse lookup: principal -> assessor-id
(define-map assessor-by-address
  { address: principal }
  { assessor-id: uint }
)

;; Claims submitted by policyholders
(define-map claims
  { claim-id: uint }
  {
    claimant:           principal,
    assessor-id:        uint,
    description:        (string-ascii 256),
    claimed-amount:     uint,       ;; in micro-STX
    approved-amount:    uint,       ;; set by assessor
    submitted-at:       uint,       ;; stacks-block-height at submission
    assessed-at:        uint,       ;; stacks-block-height when assessed
    closed-at:          uint,
    status:             uint,
    is-evaluated:       bool,
    dispute-reason:     (string-ascii 256)
  }
)

;; Per-claim evaluations submitted by claimants after closure
(define-map claim-evaluations
  { claim-id: uint }
  {
    evaluator:          principal,
    objectivity-score:  uint,   ;; 1-100
    speed-score:        uint,   ;; 1-100
    accuracy-score:     uint,   ;; 1-100
    comments:           (string-ascii 256),
    evaluated-at:       uint
  }
)

;; Governance: addresses authorised to register/deactivate assessors
(define-map admins
  { address: principal }
  { is-admin: bool }
)

;; ============================================================
;; Private helpers
;; ============================================================

(define-private (is-admin (addr principal))
  (default-to false (get is-admin (map-get? admins { address: addr })))
)

(define-private (is-valid-score (score uint))
  (and (>= score SCORE-MIN) (<= score SCORE-MAX))
)

;; ============================================================
;; Admin management
;; ============================================================

(define-public (add-admin (addr principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set admins { address: addr } { is-admin: true })
    (ok true)
  )
)

(define-public (remove-admin (addr principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set admins { address: addr } { is-admin: false })
    (ok true)
  )
)

;; ============================================================
;; Assessor management
;; ============================================================

;; Register a new assessor (admin or owner only)
(define-public (register-assessor (address principal) (name (string-ascii 64)))
  (let (
    (caller tx-sender)
    (new-id (var-get next-assessor-id))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-admin caller)) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? assessor-by-address { address: address })) ERR-ALREADY-REGISTERED)
    (map-set assessors
      { assessor-id: new-id }
      {
        address:          address,
        name:             name,
        registered-at:    stacks-block-height,
        is-active:        true,
        total-claims:     u0,
        total-approved:   u0,
        total-rejected:   u0,
        total-disputed:   u0,
        objectivity-sum:  u0,
        speed-sum:        u0,
        accuracy-sum:     u0,
        evaluation-count: u0
      }
    )
    (map-set assessor-by-address { address: address } { assessor-id: new-id })
    (var-set next-assessor-id (+ new-id u1))
    (ok new-id)
  )
)

;; Deactivate an assessor
(define-public (deactivate-assessor (assessor-id uint))
  (let (
    (caller   tx-sender)
    (assessor (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-admin caller)) ERR-NOT-AUTHORIZED)
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor { is-active: false })
    )
    (ok true)
  )
)

;; Reactivate an assessor
(define-public (reactivate-assessor (assessor-id uint))
  (let (
    (caller   tx-sender)
    (assessor (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-admin caller)) ERR-NOT-AUTHORIZED)
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor { is-active: true })
    )
    (ok true)
  )
)

;; ============================================================
;; Claim lifecycle
;; ============================================================

;; Submit a new insurance claim assigned to a specific assessor
(define-public (submit-claim
    (assessor-id    uint)
    (description    (string-ascii 256))
    (claimed-amount uint))
  (let (
    (claimant  tx-sender)
    (assessor  (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
    (claim-id  (var-get next-claim-id))
  )
    (asserts! (get is-active assessor) ERR-NOT-AUTHORIZED)
    (asserts! (> claimed-amount u0) ERR-ZERO-AMOUNT)
    (map-set claims
      { claim-id: claim-id }
      {
        claimant:        claimant,
        assessor-id:     assessor-id,
        description:     description,
        claimed-amount:  claimed-amount,
        approved-amount: u0,
        submitted-at:    stacks-block-height,
        assessed-at:     u0,
        closed-at:       u0,
        status:          STATUS-OPEN,
        is-evaluated:    false,
        dispute-reason:  ""
      }
    )
    ;; Increment assessor claim counter
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor { total-claims: (+ (get total-claims assessor) u1) })
    )
    (var-set next-claim-id (+ claim-id u1))
    (ok claim-id)
  )
)

;; Assessor sets assessment result (approved or rejected) and the approved payout
(define-public (assess-claim
    (claim-id        uint)
    (approved-amount uint)
    (approve         bool))
  (let (
    (assessor-addr  tx-sender)
    (claim          (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (assessor-entry (unwrap! (map-get? assessor-by-address { address: assessor-addr }) ERR-NOT-AUTHORIZED))
    (assessor-id    (get assessor-id assessor-entry))
    (assessor       (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
    (new-status     (if approve STATUS-APPROVED STATUS-REJECTED))
  )
    ;; Only the assigned assessor may assess
    (asserts! (is-eq assessor-id (get assessor-id claim)) ERR-NOT-AUTHORIZED)
    ;; Claim must still be open
    (asserts! (is-eq (get status claim) STATUS-OPEN) ERR-INVALID-STATUS)
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        approved-amount: approved-amount,
        assessed-at:     stacks-block-height,
        status:          new-status
      })
    )
    ;; Update assessor counters
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor {
        total-approved: (if approve (+ (get total-approved assessor) u1) (get total-approved assessor)),
        total-rejected: (if approve (get total-rejected assessor) (+ (get total-rejected assessor) u1))
      })
    )
    (ok true)
  )
)

;; Claimant closes their own claim (moves to CLOSED state)
(define-public (close-claim (claim-id uint))
  (let (
    (claimant tx-sender)
    (claim    (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
  )
    (asserts! (is-eq claimant (get claimant claim)) ERR-NOT-CLAIM-OWNER)
    ;; Claim must be in APPROVED or REJECTED state to close
    (asserts!
      (or (is-eq (get status claim) STATUS-APPROVED)
          (is-eq (get status claim) STATUS-REJECTED))
      ERR-INVALID-STATUS)
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        status:    STATUS-CLOSED,
        closed-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Claimant raises a dispute on an APPROVED or REJECTED claim
(define-public (dispute-claim (claim-id uint) (reason (string-ascii 256)))
  (let (
    (claimant    tx-sender)
    (claim       (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (assessor-id (get assessor-id claim))
    (assessor    (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
  )
    (asserts! (is-eq claimant (get claimant claim)) ERR-NOT-CLAIM-OWNER)
    (asserts!
      (or (is-eq (get status claim) STATUS-APPROVED)
          (is-eq (get status claim) STATUS-REJECTED))
      ERR-INVALID-STATUS)
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        status:         STATUS-DISPUTED,
        dispute-reason: reason
      })
    )
    ;; Increment assessor dispute counter
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor { total-disputed: (+ (get total-disputed assessor) u1) })
    )
    (ok true)
  )
)

;; Admin resolves a disputed claim with a final approve/reject decision
(define-public (resolve-dispute (claim-id uint) (approve bool))
  (let (
    (caller     tx-sender)
    (claim      (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (new-status (if approve STATUS-APPROVED STATUS-REJECTED))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-admin caller)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status claim) STATUS-DISPUTED) ERR-INVALID-STATUS)
    (map-set claims
      { claim-id: claim-id }
      (merge claim { status: new-status })
    )
    (ok true)
  )
)

;; ============================================================
;; Evaluation (scoring)
;; ============================================================

;; Claimant evaluates the assessor after the claim is CLOSED.
;; objectivity-score: how impartial the assessor was (1-100)
;; speed-score:       how quickly the claim was processed (1-100)
;; accuracy-score:    how accurate the payout decision was (1-100)
(define-public (evaluate-assessor
    (claim-id          uint)
    (objectivity-score uint)
    (speed-score       uint)
    (accuracy-score    uint)
    (comments          (string-ascii 256)))
  (let (
    (evaluator   tx-sender)
    (claim       (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (assessor-id (get assessor-id claim))
    (assessor    (unwrap! (map-get? assessors { assessor-id: assessor-id }) ERR-ASSESSOR-NOT-FOUND))
  )
    ;; Only the original claimant may evaluate
    (asserts! (is-eq evaluator (get claimant claim)) ERR-NOT-CLAIM-OWNER)
    ;; Assessor cannot self-evaluate
    (asserts! (not (is-eq evaluator (get address assessor))) ERR-SELF-EVALUATION)
    ;; Claim must be closed
    (asserts! (is-eq (get status claim) STATUS-CLOSED) ERR-CLAIM-NOT-CLOSED)
    ;; Must not already be evaluated
    (asserts! (not (get is-evaluated claim)) ERR-ALREADY-EVALUATED)
    ;; Validate score ranges
    (asserts! (is-valid-score objectivity-score) ERR-INVALID-SCORE)
    (asserts! (is-valid-score speed-score)       ERR-INVALID-SCORE)
    (asserts! (is-valid-score accuracy-score)    ERR-INVALID-SCORE)

    ;; Store the evaluation
    (map-set claim-evaluations
      { claim-id: claim-id }
      {
        evaluator:         evaluator,
        objectivity-score: objectivity-score,
        speed-score:       speed-score,
        accuracy-score:    accuracy-score,
        comments:          comments,
        evaluated-at:      stacks-block-height
      }
    )
    ;; Mark claim as evaluated
    (map-set claims
      { claim-id: claim-id }
      (merge claim { is-evaluated: true })
    )
    ;; Accumulate scores in assessor record
    (map-set assessors
      { assessor-id: assessor-id }
      (merge assessor {
        objectivity-sum:  (+ (get objectivity-sum assessor) objectivity-score),
        speed-sum:        (+ (get speed-sum assessor) speed-score),
        accuracy-sum:     (+ (get accuracy-sum assessor) accuracy-score),
        evaluation-count: (+ (get evaluation-count assessor) u1)
      })
    )
    (ok true)
  )
)

;; ============================================================
;; Read-only queries
;; ============================================================

;; Get full assessor record
(define-read-only (get-assessor (assessor-id uint))
  (map-get? assessors { assessor-id: assessor-id })
)

;; Resolve assessor-id from principal
(define-read-only (get-assessor-id-by-address (address principal))
  (map-get? assessor-by-address { address: address })
)

;; Get full claim record
(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; Get evaluation for a specific claim
(define-read-only (get-evaluation (claim-id uint))
  (map-get? claim-evaluations { claim-id: claim-id })
)

;; Compute average scores for an assessor.
;; Returns zeros when no evaluations have been submitted yet.
(define-read-only (get-assessor-averages (assessor-id uint))
  (match (map-get? assessors { assessor-id: assessor-id })
    assessor
      (let (
        (count (get evaluation-count assessor))
      )
        (if (> count u0)
          (ok {
            avg-objectivity: (/ (get objectivity-sum assessor) count),
            avg-speed:       (/ (get speed-sum assessor) count),
            avg-accuracy:    (/ (get accuracy-sum assessor) count),
            total-evals:     count
          })
          (ok {
            avg-objectivity: u0,
            avg-speed:       u0,
            avg-accuracy:    u0,
            total-evals:     u0
          })
        )
      )
    ERR-ASSESSOR-NOT-FOUND
  )
)

;; Composite score = simple mean of the three metric averages (0-100)
(define-read-only (get-assessor-composite-score (assessor-id uint))
  (match (map-get? assessors { assessor-id: assessor-id })
    assessor
      (let (
        (count (get evaluation-count assessor))
      )
        (if (> count u0)
          (ok (/
            (+ (/ (get objectivity-sum assessor) count)
               (+ (/ (get speed-sum assessor) count)
                  (/ (get accuracy-sum assessor) count)))
            u3))
          (ok u0)
        )
      )
    ERR-ASSESSOR-NOT-FOUND
  )
)

;; Turnaround in blocks between claim submission and assessment
(define-read-only (get-turnaround-blocks (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim
      (if (> (get assessed-at claim) u0)
        (ok (- (get assessed-at claim) (get submitted-at claim)))
        ERR-CLAIM-NOT-CLOSED)
    ERR-CLAIM-NOT-FOUND
  )
)

;; Payout accuracy ratio for a claim: (approved-amount * 100) / claimed-amount
;; A ratio of 100 means the full claimed amount was approved.
;; Returns 0 for rejected claims (approved-amount = 0).
(define-read-only (get-payout-accuracy-ratio (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim
      (if (> (get claimed-amount claim) u0)
        (ok (/ (* (get approved-amount claim) u100) (get claimed-amount claim)))
        ERR-ZERO-AMOUNT)
    ERR-CLAIM-NOT-FOUND
  )
)

;; Get current ID counters
(define-read-only (get-next-claim-id)
  (var-get next-claim-id)
)

(define-read-only (get-next-assessor-id)
  (var-get next-assessor-id)
)

;; Check if an address is an admin
(define-read-only (check-admin (address principal))
  (is-admin address)
)

;; Check if an address is the contract owner
(define-read-only (check-owner (address principal))
  (is-eq address CONTRACT-OWNER)
)
