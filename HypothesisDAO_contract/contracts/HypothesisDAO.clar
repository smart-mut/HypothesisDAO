;; HypothesisDAO
;; A decentralized autonomous organization for research communities to rank
;; investigation priorities and distribute scientific funding transparently.
;;
;; Flow:
;;   1. Users join the DAO by staking STX (min stake required).
;;   2. Members submit research hypotheses with metadata and a funding request.
;;   3. During an open voting window members upvote hypotheses (one vote each per hypothesis).
;;   4. The contract owner triggers funding rounds from the treasury.
;;   5. Approved hypotheses receive STX payouts proportional to their vote tallies.
;;   6. Researchers can withdraw allocated funding.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-ALREADY-MEMBER        (err u101))
(define-constant ERR-NOT-MEMBER            (err u102))
(define-constant ERR-INSUFFICIENT-STAKE    (err u103))
(define-constant ERR-HYPOTHESIS-NOT-FOUND  (err u104))
(define-constant ERR-ALREADY-VOTED         (err u105))
(define-constant ERR-VOTING-CLOSED         (err u106))
(define-constant ERR-VOTING-OPEN           (err u107))
(define-constant ERR-ROUND-NOT-FOUND       (err u108))
(define-constant ERR-ROUND-ALREADY-ACTIVE  (err u109))
(define-constant ERR-NO-ACTIVE-ROUND       (err u110))
(define-constant ERR-INVALID-AMOUNT        (err u111))
(define-constant ERR-NOTHING-TO-WITHDRAW   (err u112))
(define-constant ERR-SELF-VOTE             (err u114))
(define-constant ERR-HYPOTHESIS-INACTIVE   (err u115))
(define-constant ERR-ALREADY-FINALIZED     (err u116))
(define-constant ERR-INVALID-PARAM         (err u118))
(define-constant ERR-ROUND-NOT-ENDED       (err u119))

;; Minimum STX a user must lock to become a member (in micro-STX).
(define-constant MIN-STAKE u1000000) ;; 1 STX

;; Maximum title / description / uri lengths.
(define-constant MAX-TITLE-LEN  u80)
(define-constant MAX-DESC-LEN   u500)
(define-constant MAX-URI-LEN    u200)

;; Minimum duration (in blocks) a voting round must run.
(define-constant MIN-ROUND-DURATION u144) ;; ~1 day at ~10 min/block

;; Governance quorum: minimum fraction of members that must vote for a
;; hypothesis to be eligible for funding (parts-per-thousand).
(define-constant QUORUM-PPT u100) ;; 10 %

;; ---------------------------------------------------------------------------
;; Data vars
;; ---------------------------------------------------------------------------

(define-data-var next-hypothesis-id uint u1)
(define-data-var next-round-id       uint u1)
(define-data-var active-round-id     uint u0) ;; 0 = no active round
(define-data-var total-members       uint u0)
(define-data-var treasury-balance    uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Member registry
(define-map members
  { member: principal }
  {
    stake:     uint,  ;; locked STX (micro-STX)
    joined-at: uint,  ;; block height when joined
    rep-score: uint,  ;; reputation points earned by receiving funding
    active:    bool
  }
)

;; Research hypotheses
(define-map hypotheses
  { id: uint }
  {
    submitter:       principal,
    title:           (string-utf8 80),
    description:     (string-utf8 500),
    reference-uri:   (string-ascii 200), ;; IPFS / HTTPS link to full proposal
    funding-request: uint,               ;; requested STX (micro-STX)
    vote-count:      uint,
    allocated:       uint,               ;; STX allocated after round finalization
    withdrawn:       uint,               ;; STX already withdrawn by researcher
    submitted-at:    uint,               ;; block height of submission
    round-id:        uint,               ;; 0 = not yet assigned to a round
    active:          bool
  }
)

;; Voting records - one entry per (voter, hypothesis) pair prevents double voting
(define-map votes
  { voter: principal, hypothesis-id: uint }
  { voted-at: uint }
)

;; Funding rounds
(define-map rounds
  { id: uint }
  {
    start-block:    uint,
    end-block:      uint,
    budget:         uint,              ;; total STX budget for this round
    distributed:    uint,              ;; STX actually allocated to hypotheses
    finalized:      bool,
    hypothesis-ids: (list 50 uint)     ;; hypotheses included in this round
  }
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (is-member (who principal))
  (match (map-get? members { member: who })
    info (get active info)
    false
  )
)

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (get-hypothesis-votes (id uint))
  (match (map-get? hypotheses { id: id })
    h (get vote-count h)
    u0
  )
)

;; Proportional allocation: (hyp-votes / total-votes) * budget
(define-private (calc-allocation (hyp-votes uint) (total-votes uint) (budget uint))
  (if (is-eq total-votes u0)
    u0
    (/ (* hyp-votes budget) total-votes)
  )
)

;; Fold helper: sum vote counts across a list of hypothesis ids.
(define-private (sum-votes-fold (id uint) (acc uint))
  (+ acc (get-hypothesis-votes id))
)

(define-private (sum-votes (ids (list 50 uint)))
  (fold sum-votes-fold ids u0)
)

;; ---------------------------------------------------------------------------
;; Membership
;; ---------------------------------------------------------------------------

;; Join the DAO by staking STX. Stake is held by the contract until leave-dao.
(define-public (join-dao (stake-amount uint))
  (begin
    (asserts! (>= stake-amount MIN-STAKE)  ERR-INSUFFICIENT-STAKE)
    (asserts! (not (is-member tx-sender))  ERR-ALREADY-MEMBER)
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    (map-set members
      { member: tx-sender }
      {
        stake:     stake-amount,
        joined-at: stacks-block-height,
        rep-score: u0,
        active:    true
      }
    )
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

;; Leave the DAO and reclaim stake.
;; Blocked while a voting round is active to prevent vote-then-exit attacks.
(define-public (leave-dao)
  (let (
    (info (unwrap! (map-get? members { member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (get active info)                    ERR-NOT-MEMBER)
    (asserts! (is-eq (var-get active-round-id) u0) ERR-VOTING-OPEN)
    (let ((stake (get stake info)))
      (map-set members { member: tx-sender }
        (merge info { active: false, stake: u0 })
      )
      (var-set total-members (- (var-get total-members) u1))
      (try! (as-contract (stx-transfer? stake tx-sender tx-sender)))
      (ok stake)
    )
  )
)

;; Increase stake after joining.
(define-public (increase-stake (additional uint))
  (let (
    (info (unwrap! (map-get? members { member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (get active info)   ERR-NOT-MEMBER)
    (asserts! (> additional u0)   ERR-INVALID-AMOUNT)
    (try! (stx-transfer? additional tx-sender (as-contract tx-sender)))
    (map-set members { member: tx-sender }
      (merge info { stake: (+ (get stake info) additional) })
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Treasury management
;; ---------------------------------------------------------------------------

;; Anyone can donate STX to the treasury to fund future rounds.
(define-public (fund-treasury (amount uint))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Hypothesis submission
;; ---------------------------------------------------------------------------

;; Submit a new research hypothesis.
;; Only DAO members may submit. The reference-uri should point to a full
;; proposal document (IPFS CID or HTTPS URL).
(define-public (submit-hypothesis
    (title           (string-utf8 80))
    (description     (string-utf8 500))
    (reference-uri   (string-ascii 200))
    (funding-request uint)
  )
  (let (
    (id (var-get next-hypothesis-id))
  )
    (asserts! (is-member tx-sender)                    ERR-NOT-MEMBER)
    (asserts! (> funding-request u0)                   ERR-INVALID-AMOUNT)
    (asserts! (<= (len title) MAX-TITLE-LEN)           ERR-INVALID-PARAM)
    (asserts! (<= (len description) MAX-DESC-LEN)      ERR-INVALID-PARAM)
    (asserts! (<= (len reference-uri) MAX-URI-LEN)     ERR-INVALID-PARAM)
    (map-set hypotheses { id: id }
      {
        submitter:       tx-sender,
        title:           title,
        description:     description,
        reference-uri:   reference-uri,
        funding-request: funding-request,
        vote-count:      u0,
        allocated:       u0,
        withdrawn:       u0,
        submitted-at:    stacks-block-height,
        round-id:        u0,
        active:          true
      }
    )
    (var-set next-hypothesis-id (+ id u1))
    (ok id)
  )
)

;; Retract your own hypothesis before it has been assigned to a round.
(define-public (retract-hypothesis (id uint))
  (let (
    (h (unwrap! (map-get? hypotheses { id: id }) ERR-HYPOTHESIS-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get submitter h)) ERR-NOT-OWNER)
    (asserts! (is-eq (get round-id h) u0)         ERR-VOTING-OPEN)
    (map-set hypotheses { id: id } (merge h { active: false }))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Voting rounds
;; ---------------------------------------------------------------------------

;; Open a new voting round (owner only).
;;   hypothesis-ids  - list of existing hypothesis IDs to include (max 50)
;;   duration-blocks - voting window length in blocks (min MIN-ROUND-DURATION)
;;   budget          - STX to pull from treasury for distribution
(define-public (open-round
    (hypothesis-ids  (list 50 uint))
    (duration-blocks uint)
    (budget          uint)
  )
  (let (
    (round-id (var-get next-round-id))
    (treasury (var-get treasury-balance))
  )
    (asserts! (is-owner)                              ERR-NOT-OWNER)
    (asserts! (is-eq (var-get active-round-id) u0)   ERR-ROUND-ALREADY-ACTIVE)
    (asserts! (>= duration-blocks MIN-ROUND-DURATION) ERR-INVALID-PARAM)
    (asserts! (> budget u0)                           ERR-INVALID-AMOUNT)
    (asserts! (>= treasury budget)                    ERR-INSUFFICIENT-STAKE)
    (asserts! (> (len hypothesis-ids) u0)             ERR-INVALID-PARAM)
    ;; Set active-round-id first so assign-round-to-hypothesis can read it.
    (var-set active-round-id round-id)
    (map assign-round-to-hypothesis hypothesis-ids)
    (var-set treasury-balance (- treasury budget))
    (map-set rounds { id: round-id }
      {
        start-block:    stacks-block-height,
        end-block:      (+ stacks-block-height duration-blocks),
        budget:         budget,
        distributed:    u0,
        finalized:      false,
        hypothesis-ids: hypothesis-ids
      }
    )
    (var-set next-round-id (+ round-id u1))
    (ok round-id)
  )
)

;; Tag each hypothesis with the current active round id.
(define-private (assign-round-to-hypothesis (id uint))
  (match (map-get? hypotheses { id: id })
    h (map-set hypotheses { id: id }
        (merge h { round-id: (var-get active-round-id) })
      )
    false
  )
)

;; Cast an upvote for a hypothesis in the active round.
;; Each member may vote once per hypothesis. Self-voting is blocked.
(define-public (vote (hypothesis-id uint))
  (let (
    (round-id (var-get active-round-id))
    (h        (unwrap! (map-get? hypotheses { id: hypothesis-id }) ERR-HYPOTHESIS-NOT-FOUND))
    (round    (unwrap! (map-get? rounds { id: round-id })          ERR-NO-ACTIVE-ROUND))
  )
    (asserts! (is-member tx-sender)                                       ERR-NOT-MEMBER)
    (asserts! (not (is-eq round-id u0))                                   ERR-NO-ACTIVE-ROUND)
    (asserts! (<= stacks-block-height (get end-block round))              ERR-VOTING-CLOSED)
    (asserts! (get active h)                                              ERR-HYPOTHESIS-INACTIVE)
    (asserts! (is-eq (get round-id h) round-id)                           ERR-VOTING-CLOSED)
    (asserts! (not (is-eq tx-sender (get submitter h)))                   ERR-SELF-VOTE)
    (asserts!
      (is-none (map-get? votes { voter: tx-sender, hypothesis-id: hypothesis-id }))
      ERR-ALREADY-VOTED
    )
    (map-set votes
      { voter: tx-sender, hypothesis-id: hypothesis-id }
      { voted-at: stacks-block-height }
    )
    (map-set hypotheses { id: hypothesis-id }
      (merge h { vote-count: (+ (get vote-count h) u1) })
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Round finalization
;; ---------------------------------------------------------------------------

;; Finalize the active round after the voting window has closed.
;; Can be called by anyone once end-block has passed.
;; Allocations are proportional to vote tallies; hypotheses below quorum get zero.
(define-public (finalize-round)
  (let (
    (round-id (var-get active-round-id))
    (round    (unwrap! (map-get? rounds { id: round-id }) ERR-NO-ACTIVE-ROUND))
  )
    (asserts! (not (is-eq round-id u0))                     ERR-NO-ACTIVE-ROUND)
    (asserts! (> stacks-block-height (get end-block round)) ERR-ROUND-NOT-ENDED)
    (asserts! (not (get finalized round))                   ERR-ALREADY-FINALIZED)
    (let (
      (ids         (get hypothesis-ids round))
      (budget      (get budget round))
      (total-votes (sum-votes ids))
      (init-state  { budget: budget, total-votes: total-votes, acc: u0 })
    )
      (let ((final-state (fold allocate-hypothesis ids init-state)))
        (map-set rounds { id: round-id }
          (merge round { finalized: true, distributed: (get acc final-state) })
        )
        (var-set active-round-id u0)
        (ok (get acc final-state))
      )
    )
  )
)

;; Fold helper: compute and store allocation for one hypothesis, accumulate total.
(define-private (allocate-hypothesis
    (id    uint)
    (state { budget: uint, total-votes: uint, acc: uint })
  )
  (let (
    (budget      (get budget state))
    (total-votes (get total-votes state))
    (acc         (get acc state))
  )
    (match (map-get? hypotheses { id: id })
      h (let (
          (votes-for     (get vote-count h))
          (member-count  (var-get total-members))
          ;; Quorum: votes must be >= QUORUM-PPT/1000 of current members.
          (quorum-needed (/ (* member-count QUORUM-PPT) u1000))
          (allocation
            (if (>= votes-for quorum-needed)
              (calc-allocation votes-for total-votes budget)
              u0
            )
          )
        )
        (map-set hypotheses { id: id } (merge h { allocated: allocation }))
        { budget: budget, total-votes: total-votes, acc: (+ acc allocation) }
      )
      state
    )
  )
)

;; ---------------------------------------------------------------------------
;; Funding withdrawal
;; ---------------------------------------------------------------------------

;; Hypothesis submitter withdraws their allocated STX after round finalization.
(define-public (withdraw-funding (hypothesis-id uint))
  (let (
    (h (unwrap! (map-get? hypotheses { id: hypothesis-id }) ERR-HYPOTHESIS-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get submitter h)) ERR-NOT-OWNER)
    (let (
      (available (- (get allocated h) (get withdrawn h)))
    )
      (asserts! (> available u0) ERR-NOTHING-TO-WITHDRAW)
      (let (
        (round (unwrap!
                  (map-get? rounds { id: (get round-id h) })
                  ERR-ROUND-NOT-FOUND
               ))
      )
        (asserts! (get finalized round) ERR-VOTING-OPEN)
      )
      (map-set hypotheses { id: hypothesis-id }
        (merge h { withdrawn: (+ (get withdrawn h) available) })
      )
      ;; Increment submitter reputation score.
      (match (map-get? members { member: tx-sender })
        info (map-set members { member: tx-sender }
               (merge info { rep-score: (+ (get rep-score info) u1) })
             )
        false
      )
      (try! (as-contract (stx-transfer? available tx-sender tx-sender)))
      (ok available)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Owner utilities
;; ---------------------------------------------------------------------------

;; Owner reclaims unallocated treasury balance.
(define-public (owner-withdraw-treasury (amount uint))
  (begin
    (asserts! (is-owner)                             ERR-NOT-OWNER)
    (asserts! (> amount u0)                          ERR-INVALID-AMOUNT)
    (asserts! (<= amount (var-get treasury-balance)) ERR-INVALID-AMOUNT)
    (var-set treasury-balance (- (var-get treasury-balance) amount))
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (ok amount)
  )
)

;; Emergency close: terminates an active round without finalization (owner only).
;; Budget is returned to the treasury.
(define-public (emergency-close-round)
  (let (
    (round-id (var-get active-round-id))
    (round    (unwrap! (map-get? rounds { id: round-id }) ERR-NO-ACTIVE-ROUND))
  )
    (asserts! (is-owner)                  ERR-NOT-OWNER)
    (asserts! (not (is-eq round-id u0))   ERR-NO-ACTIVE-ROUND)
    (asserts! (not (get finalized round)) ERR-ALREADY-FINALIZED)
    (var-set treasury-balance (+ (var-get treasury-balance) (get budget round)))
    (map-set rounds { id: round-id }
      (merge round { finalized: true, distributed: u0 })
    )
    (var-set active-round-id u0)
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Read-only queries
;; ---------------------------------------------------------------------------

(define-read-only (get-member-info (who principal))
  (map-get? members { member: who })
)

(define-read-only (get-hypothesis (id uint))
  (map-get? hypotheses { id: id })
)

(define-read-only (get-round (id uint))
  (map-get? rounds { id: id })
)

(define-read-only (get-active-round)
  (let ((id (var-get active-round-id)))
    (if (is-eq id u0)
      none
      (map-get? rounds { id: id })
    )
  )
)

(define-read-only (get-active-round-id)
  (var-get active-round-id)
)

(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

(define-read-only (get-total-members)
  (var-get total-members)
)

(define-read-only (get-next-hypothesis-id)
  (var-get next-hypothesis-id)
)

(define-read-only (has-voted (voter principal) (hypothesis-id uint))
  (is-some (map-get? votes { voter: voter, hypothesis-id: hypothesis-id }))
)

(define-read-only (get-vote-record (voter principal) (hypothesis-id uint))
  (map-get? votes { voter: voter, hypothesis-id: hypothesis-id })
)

(define-read-only (get-withdrawable (hypothesis-id uint))
  (match (map-get? hypotheses { id: hypothesis-id })
    h (- (get allocated h) (get withdrawn h))
    u0
  )
)

(define-read-only (get-contract-info)
  {
    owner:              CONTRACT-OWNER,
    min-stake:          MIN-STAKE,
    min-round-duration: MIN-ROUND-DURATION,
    quorum-ppt:         QUORUM-PPT,
    total-members:      (var-get total-members),
    treasury-balance:   (var-get treasury-balance),
    active-round-id:    (var-get active-round-id),
    next-hypothesis-id: (var-get next-hypothesis-id),
    next-round-id:      (var-get next-round-id)
  }
)
