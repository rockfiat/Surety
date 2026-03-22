;; title: Surety
;; version: 1.0.0
;; summary: Performance bond escrow with milestone-gated release and default penalty withholding
;; description:
;;   Obligee (project owner) creates a bond defining up to 10 milestones, each carrying
;;   a percentage of the total bond amount. The contractor deposits the bond in STX.
;;   As the obligee approves each milestone, the proportional STX is released to the
;;   contractor. If the overall deadline passes with incomplete milestones, anyone can
;;   declare default: a penalty proportional to incomplete work * penalty-rate is
;;   withheld for the obligee, and any residual is returned to the contractor.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED         (err u100))
(define-constant ERR-BOND-NOT-FOUND         (err u101))
(define-constant ERR-BOND-ALREADY-EXISTS    (err u102))
(define-constant ERR-INVALID-AMOUNT         (err u103))
(define-constant ERR-INVALID-MILESTONE      (err u104))
(define-constant ERR-MILESTONE-ALREADY-DONE (err u105))
(define-constant ERR-BOND-NOT-ACTIVE        (err u106))
(define-constant ERR-BOND-NOT-DEFAULTED     (err u107))
(define-constant ERR-DEADLINE-NOT-PASSED    (err u108))
(define-constant ERR-WRONG-DEPOSIT          (err u110))
(define-constant ERR-INVALID-PENALTY-RATE   (err u111))
(define-constant ERR-TRANSFER-FAILED        (err u112))
(define-constant ERR-NO-MILESTONES          (err u114))

;; Bond status codes
(define-constant STATUS-PENDING   u0)  ;; awaiting contractor deposit
(define-constant STATUS-ACTIVE    u1)  ;; bond funded, work in progress
(define-constant STATUS-DEFAULTED u2)  ;; deadline passed, penalties applied
(define-constant STATUS-SETTLED   u3)  ;; fully resolved

;; Basis points denominator (100.00%)
(define-constant BASIS-POINTS u10000)

;; Maximum number of milestones per bond
(define-constant MAX-MILESTONES u10)

;; ============================================================
;; Data Structures
;; ============================================================

;; A single milestone record stored per (bond-id, milestone-index)
(define-map milestones
  { bond-id: uint, index: uint }
  {
    description:  (string-ascii 200),
    pct-of-bond:  uint,   ;; basis points of total bond this milestone releases
    deadline:     uint,   ;; stacks-block-height by which milestone must be approved
    completed:    bool,
    completed-at: uint    ;; stacks-block-height when approved (0 if not yet)
  }
)

;; Main bond record
(define-map bonds
  uint  ;; bond-id
  {
    obligee:          principal,  ;; project owner / beneficiary
    contractor:       principal,  ;; party performing the work
    bond-amount:      uint,       ;; total STX locked (in micro-STX)
    penalty-rate-bps: uint,       ;; penalty in basis points applied on default
    milestone-count:  uint,       ;; total number of milestones (1-10)
    milestones-done:  uint,       ;; count of approved milestones
    released-amount:  uint,       ;; STX already released to contractor
    withheld-amount:  uint,       ;; STX withheld as penalty (claimable by obligee)
    overall-deadline: uint,       ;; stacks-block-height for overall project deadline
    status:           uint,       ;; one of STATUS-* constants
    created-at:       uint
  }
)

;; Sequential bond ID counter
(define-data-var next-bond-id uint u1)

;; ============================================================
;; Private helpers
;; ============================================================

;; Returns the sum of all milestone pct-of-bond values stored for a bond.
;; Reads all 10 slots; unused slots default to 0.
(define-private (sum-milestone-pcts (bond-id uint))
  (let (
    (m0 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u0 }))))
    (m1 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u1 }))))
    (m2 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u2 }))))
    (m3 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u3 }))))
    (m4 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u4 }))))
    (m5 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u5 }))))
    (m6 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u6 }))))
    (m7 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u7 }))))
    (m8 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u8 }))))
    (m9 (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u9 }))))
  )
  (+ m0 (+ m1 (+ m2 (+ m3 (+ m4 (+ m5 (+ m6 (+ m7 (+ m8 m9)))))))))
  )
)

;; Returns the sum of pct-of-bond for completed milestones only.
(define-private (sum-completed-pcts (bond-id uint))
  (let (
    (d0 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u0 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u0 }))) u0))
    (d1 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u1 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u1 }))) u0))
    (d2 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u2 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u2 }))) u0))
    (d3 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u3 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u3 }))) u0))
    (d4 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u4 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u4 }))) u0))
    (d5 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u5 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u5 }))) u0))
    (d6 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u6 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u6 }))) u0))
    (d7 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u7 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u7 }))) u0))
    (d8 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u8 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u8 }))) u0))
    (d9 (if (default-to false (get completed (map-get? milestones { bond-id: bond-id, index: u9 })))
            (default-to u0 (get pct-of-bond (map-get? milestones { bond-id: bond-id, index: u9 }))) u0))
  )
  (+ d0 (+ d1 (+ d2 (+ d3 (+ d4 (+ d5 (+ d6 (+ d7 (+ d8 d9)))))))))
  )
)

;; Returns the basis-point percentage of the bond that is still incomplete.
(define-private (incomplete-bps (bond-id uint))
  (let (
    (total-pct (sum-milestone-pcts bond-id))
    (done-pct  (sum-completed-pcts bond-id))
  )
  (if (>= total-pct done-pct)
    (- total-pct done-pct)
    u0
  )
  )
)

;; ============================================================
;; Phase 1 -- Bond Creation (called by obligee)
;; ============================================================
;;
;; The obligee creates the bond record, defining all milestones up front.
;; Milestone percentages (in basis points) MUST sum to exactly 10000 (100%).
;; The contractor must subsequently call fund-bond to lock the STX.
;;
;; Unused milestone slots (beyond milestone-count) should be passed with
;; pct=0, deadline=0, and desc="" to satisfy the parameter list.

(define-public (create-bond
    (contractor        principal)
    (bond-amount       uint)
    (penalty-rate-bps  uint)
    (overall-deadline  uint)
    (milestone-count   uint)
    (m0-pct uint) (m0-deadline uint) (m0-desc (string-ascii 200))
    (m1-pct uint) (m1-deadline uint) (m1-desc (string-ascii 200))
    (m2-pct uint) (m2-deadline uint) (m2-desc (string-ascii 200))
    (m3-pct uint) (m3-deadline uint) (m3-desc (string-ascii 200))
    (m4-pct uint) (m4-deadline uint) (m4-desc (string-ascii 200))
    (m5-pct uint) (m5-deadline uint) (m5-desc (string-ascii 200))
    (m6-pct uint) (m6-deadline uint) (m6-desc (string-ascii 200))
    (m7-pct uint) (m7-deadline uint) (m7-desc (string-ascii 200))
    (m8-pct uint) (m8-deadline uint) (m8-desc (string-ascii 200))
    (m9-pct uint) (m9-deadline uint) (m9-desc (string-ascii 200))
  )
  (let (
    (bond-id  (var-get next-bond-id))
    (obligee  tx-sender)
    (pct-sum  (+ m0-pct (+ m1-pct (+ m2-pct (+ m3-pct (+ m4-pct
               (+ m5-pct (+ m6-pct (+ m7-pct (+ m8-pct m9-pct))))))))))
  )
  (asserts! (> bond-amount u0)                               ERR-INVALID-AMOUNT)
  (asserts! (and (>= milestone-count u1)
                 (<= milestone-count MAX-MILESTONES))         ERR-NO-MILESTONES)
  (asserts! (is-eq pct-sum BASIS-POINTS)                     ERR-INVALID-MILESTONE)
  (asserts! (< penalty-rate-bps BASIS-POINTS)                ERR-INVALID-PENALTY-RATE)
  (asserts! (> overall-deadline stacks-block-height)         ERR-INVALID-MILESTONE)
  (asserts! (not (is-eq contractor obligee))                 ERR-NOT-AUTHORIZED)

  ;; Write all 10 milestone records (unused slots carry pct=0)
  (map-set milestones { bond-id: bond-id, index: u0 }
    { description: m0-desc, pct-of-bond: m0-pct, deadline: m0-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u1 }
    { description: m1-desc, pct-of-bond: m1-pct, deadline: m1-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u2 }
    { description: m2-desc, pct-of-bond: m2-pct, deadline: m2-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u3 }
    { description: m3-desc, pct-of-bond: m3-pct, deadline: m3-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u4 }
    { description: m4-desc, pct-of-bond: m4-pct, deadline: m4-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u5 }
    { description: m5-desc, pct-of-bond: m5-pct, deadline: m5-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u6 }
    { description: m6-desc, pct-of-bond: m6-pct, deadline: m6-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u7 }
    { description: m7-desc, pct-of-bond: m7-pct, deadline: m7-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u8 }
    { description: m8-desc, pct-of-bond: m8-pct, deadline: m8-deadline,
      completed: false, completed-at: u0 })
  (map-set milestones { bond-id: bond-id, index: u9 }
    { description: m9-desc, pct-of-bond: m9-pct, deadline: m9-deadline,
      completed: false, completed-at: u0 })

  ;; Write bond record
  (map-set bonds bond-id {
    obligee:          obligee,
    contractor:       contractor,
    bond-amount:      bond-amount,
    penalty-rate-bps: penalty-rate-bps,
    milestone-count:  milestone-count,
    milestones-done:  u0,
    released-amount:  u0,
    withheld-amount:  u0,
    overall-deadline: overall-deadline,
    status:           STATUS-PENDING,
    created-at:       stacks-block-height
  })

  (var-set next-bond-id (+ bond-id u1))
  (ok bond-id)
  )
)

;; ============================================================
;; Phase 2 -- Bond Funding (called by contractor)
;; ============================================================
;;
;; Contractor deposits exactly bond-amount STX to activate the bond.

(define-public (fund-bond (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds bond-id) ERR-BOND-NOT-FOUND))
  )
  (asserts! (is-eq tx-sender (get contractor bond)) ERR-NOT-AUTHORIZED)
  (asserts! (is-eq (get status bond) STATUS-PENDING)  ERR-BOND-NOT-ACTIVE)

  (unwrap! (stx-transfer? (get bond-amount bond) tx-sender (as-contract tx-sender))
           ERR-TRANSFER-FAILED)

  (map-set bonds bond-id (merge bond { status: STATUS-ACTIVE }))
  (ok true)
  )
)

;; ============================================================
;; Phase 3 -- Milestone Approval (called by obligee)
;; ============================================================
;;
;; The obligee approves a specific milestone, releasing the proportional
;; STX to the contractor immediately. Once all milestones are approved,
;; the bond is automatically moved to STATUS-SETTLED.

(define-public (approve-milestone (bond-id uint) (milestone-index uint))
  (let (
    (bond (unwrap! (map-get? bonds bond-id) ERR-BOND-NOT-FOUND))
    (ms   (unwrap! (map-get? milestones { bond-id: bond-id, index: milestone-index })
                   ERR-INVALID-MILESTONE))
  )
  (asserts! (is-eq tx-sender (get obligee bond))           ERR-NOT-AUTHORIZED)
  (asserts! (is-eq (get status bond) STATUS-ACTIVE)        ERR-BOND-NOT-ACTIVE)
  (asserts! (< milestone-index (get milestone-count bond))  ERR-INVALID-MILESTONE)
  (asserts! (not (get completed ms))                       ERR-MILESTONE-ALREADY-DONE)

  (let (
    (pct             (get pct-of-bond ms))
    (release-amt     (/ (* (get bond-amount bond) pct) BASIS-POINTS))
    (new-released    (+ (get released-amount bond) release-amt))
    (new-done        (+ (get milestones-done bond) u1))
    (all-done        (is-eq new-done (get milestone-count bond)))
    (new-status      (if all-done STATUS-SETTLED STATUS-ACTIVE))
  )
  ;; Mark milestone complete
  (map-set milestones { bond-id: bond-id, index: milestone-index }
    (merge ms { completed: true, completed-at: stacks-block-height }))

  ;; Update bond totals
  (map-set bonds bond-id
    (merge bond {
      milestones-done: new-done,
      released-amount: new-released,
      status:          new-status
    }))

  ;; Release proportional STX to contractor
  (unwrap! (as-contract (stx-transfer? release-amt tx-sender (get contractor bond)))
           ERR-TRANSFER-FAILED)

  (ok release-amt)
  )
  )
)

;; ============================================================
;; Phase 4 -- Default Declaration (permissionless after deadline)
;; ============================================================
;;
;; After the overall deadline has passed with incomplete milestones,
;; anyone can trigger default.
;;
;; Penalty calculation:
;;   incomplete-portion = incomplete-bps / 10000
;;   penalty = bond-amount * incomplete-portion * penalty-rate-bps / 10000
;;   capped at remaining balance (bond-amount - already-released)
;;
;; Any balance beyond the penalty is returned to the contractor immediately.
;; The penalty is held until the obligee calls claim-penalty.

(define-public (declare-default (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds bond-id) ERR-BOND-NOT-FOUND))
  )
  (asserts! (is-eq (get status bond) STATUS-ACTIVE)             ERR-BOND-NOT-ACTIVE)
  (asserts! (>= stacks-block-height (get overall-deadline bond)) ERR-DEADLINE-NOT-PASSED)

  (let (
    (bond-amount         (get bond-amount bond))
    (already-released    (get released-amount bond))
    (remaining           (- bond-amount already-released))
    (inc-pct             (incomplete-bps bond-id))
    ;; Portion of bond corresponding to incomplete work (in micro-STX)
    (incomplete-amt      (/ (* bond-amount inc-pct) BASIS-POINTS))
    ;; Penalty = that incomplete portion * penalty-rate-bps / 10000
    (penalty-raw         (/ (* incomplete-amt (get penalty-rate-bps bond)) BASIS-POINTS))
    ;; Cap penalty at whatever is still sitting in escrow
    (capped-penalty      (if (> penalty-raw remaining) remaining penalty-raw))
    ;; Residual goes back to contractor right now
    (contractor-residual (if (>= remaining capped-penalty)
                            (- remaining capped-penalty)
                            u0))
  )
  ;; Persist defaulted state and withheld penalty
  (map-set bonds bond-id
    (merge bond {
      status:          STATUS-DEFAULTED,
      withheld-amount: capped-penalty
    }))

  ;; Return residual to contractor immediately
  (if (> contractor-residual u0)
    (unwrap! (as-contract
               (stx-transfer? contractor-residual tx-sender (get contractor bond)))
             ERR-TRANSFER-FAILED)
    true
  )

  (ok { penalty: capped-penalty, contractor-residual: contractor-residual })
  )
  )
)

;; ============================================================
;; Phase 5 -- Penalty Claim (called by obligee after default)
;; ============================================================
;;
;; Obligee withdraws the withheld penalty STX.
;; Zeroes out withheld-amount before the STX transfer as a
;; re-entrancy guard.

(define-public (claim-penalty (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds bond-id) ERR-BOND-NOT-FOUND))
  )
  (asserts! (is-eq tx-sender (get obligee bond))        ERR-NOT-AUTHORIZED)
  (asserts! (is-eq (get status bond) STATUS-DEFAULTED)  ERR-BOND-NOT-DEFAULTED)

  (let (
    (withheld (get withheld-amount bond))
  )
  (asserts! (> withheld u0) ERR-INVALID-AMOUNT)

  ;; Zero out before transfer (re-entrancy guard)
  (map-set bonds bond-id
    (merge bond { withheld-amount: u0, status: STATUS-SETTLED }))

  (unwrap! (as-contract (stx-transfer? withheld tx-sender (get obligee bond)))
           ERR-TRANSFER-FAILED)

  (ok withheld)
  )
  )
)

;; ============================================================
;; Early Close (called by obligee to waive remaining milestones)
;; ============================================================
;;
;; The obligee may voluntarily close an active bond at any time,
;; releasing the entire remaining balance to the contractor without
;; any penalty.

(define-public (close-bond-early (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds bond-id) ERR-BOND-NOT-FOUND))
  )
  (asserts! (is-eq tx-sender (get obligee bond))    ERR-NOT-AUTHORIZED)
  (asserts! (is-eq (get status bond) STATUS-ACTIVE)  ERR-BOND-NOT-ACTIVE)

  (let (
    (remaining (- (get bond-amount bond) (get released-amount bond)))
  )
  (map-set bonds bond-id
    (merge bond {
      released-amount: (get bond-amount bond),
      status:          STATUS-SETTLED
    }))

  (if (> remaining u0)
    (unwrap! (as-contract (stx-transfer? remaining tx-sender (get contractor bond)))
             ERR-TRANSFER-FAILED)
    true
  )

  (ok remaining)
  )
  )
)

;; ============================================================
;; Read-only views
;; ============================================================

(define-read-only (get-bond (bond-id uint))
  (map-get? bonds bond-id)
)

(define-read-only (get-milestone (bond-id uint) (index uint))
  (map-get? milestones { bond-id: bond-id, index: index })
)

(define-read-only (get-next-bond-id)
  (var-get next-bond-id)
)

(define-read-only (get-bond-summary (bond-id uint))
  (match (map-get? bonds bond-id)
    bond (ok {
      status:           (get status bond),
      bond-amount:      (get bond-amount bond),
      released-amount:  (get released-amount bond),
      withheld-amount:  (get withheld-amount bond),
      milestones-done:  (get milestones-done bond),
      milestone-count:  (get milestone-count bond),
      overall-deadline: (get overall-deadline bond),
      obligee:          (get obligee bond),
      contractor:       (get contractor bond)
    })
    ERR-BOND-NOT-FOUND
  )
)

(define-read-only (get-milestone-summary (bond-id uint) (index uint))
  (match (map-get? milestones { bond-id: bond-id, index: index })
    ms (ok {
      description:  (get description ms),
      pct-of-bond:  (get pct-of-bond ms),
      deadline:     (get deadline ms),
      completed:    (get completed ms),
      completed-at: (get completed-at ms)
    })
    ERR-INVALID-MILESTONE
  )
)

;; Returns the STX balance still held in escrow for this bond.
(define-read-only (get-escrow-balance (bond-id uint))
  (match (map-get? bonds bond-id)
    bond (ok (- (get bond-amount bond) (get released-amount bond)))
    ERR-BOND-NOT-FOUND
  )
)

;; Preview what a default would cost right now without triggering it.
(define-read-only (preview-default-penalty (bond-id uint))
  (match (map-get? bonds bond-id)
    bond
    (let (
      (bond-amount      (get bond-amount bond))
      (released         (get released-amount bond))
      (remaining        (- bond-amount released))
      (inc-pct          (incomplete-bps bond-id))
      (incomplete-amt   (/ (* bond-amount inc-pct) BASIS-POINTS))
      (penalty-raw      (/ (* incomplete-amt (get penalty-rate-bps bond)) BASIS-POINTS))
      (capped-penalty   (if (> penalty-raw remaining) remaining penalty-raw))
    )
    (ok {
      incomplete-bps:      inc-pct,
      estimated-penalty:   capped-penalty,
      contractor-residual: (if (>= remaining capped-penalty)
                              (- remaining capped-penalty)
                              u0)
    }))
    ERR-BOND-NOT-FOUND
  )
)
