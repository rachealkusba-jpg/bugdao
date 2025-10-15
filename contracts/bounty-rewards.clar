;; BugDAO Bounty Rewards Contract
;; Handles reward distribution, payments, and treasury management

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INSUFFICIENT-FUNDS (err u201))
(define-constant ERR-BOUNTY-NOT-FOUND (err u202))
(define-constant ERR-SUBMISSION-NOT-FOUND (err u203))
(define-constant ERR-ALREADY-CLAIMED (err u204))
(define-constant ERR-NOT-APPROVED (err u205))
(define-constant ERR-INVALID-AMOUNT (err u206))
(define-constant ERR-TREASURY-LOCKED (err u207))
(define-constant ERR-PAYOUT-FAILED (err u208))
(define-constant ERR-ESCROW-EXPIRED (err u209))
(define-constant ERR-INVALID-RECIPIENT (err u210))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant TREASURY-FEE-BASIS-POINTS u250) ;; 2.5% fee
(define-constant MAX-FEE-BASIS-POINTS u1000) ;; 10% maximum fee
(define-constant ESCROW-PERIOD-BLOCKS u1008) ;; ~7 days
(define-constant MIN-REWARD-AMOUNT u100000) ;; 0.1 STX minimum
(define-constant SEVERITY-MULTIPLIERS (list u100 u150 u200 u300)) ;; Low, Medium, High, Critical

;; Data structures

;; Bounty reward pools
(define-map reward-pools
    uint ;; bounty-id
    {
        total-amount: uint,
        available-amount: uint,
        organization: principal,
        created-at: uint,
        escrow-released: bool,
        release-block: uint
    }
)

;; Reward claims tracking
(define-map reward-claims
    {bounty-id: uint, submission-id: uint}
    {
        researcher: principal,
        amount: uint,
        claimed-at: uint,
        severity-level: uint,
        status: uint ;; 1=pending, 2=paid, 3=disputed
    }
)

;; Treasury management
(define-map treasury-allocations
    uint ;; allocation-id
    {
        purpose: (string-ascii 256),
        amount: uint,
        recipient: principal,
        approved: bool,
        executed: bool,
        created-at: uint,
        votes-for: uint,
        votes-against: uint
    }
)

;; Researcher earnings tracking
(define-map researcher-earnings
    principal
    {
        total-earned: uint,
        total-claims: uint,
        pending-amount: uint,
        last-payout: uint,
        average-severity: uint
    }
)

;; Organization deposit tracking
(define-map organization-deposits
    principal
    {
        total-deposited: uint,
        total-paid-out: uint,
        active-bounties: uint,
        last-deposit: uint,
        reputation-bond: uint
    }
)

;; Staking rewards for DAO members
(define-map staking-rewards
    principal
    {
        total-rewards: uint,
        last-claim: uint,
        voting-rewards: uint,
        participation-bonus: uint
    }
)

;; Contract state variables
(define-data-var total-treasury uint u0)
(define-data-var total-rewards-paid uint u0)
(define-data-var next-allocation-id uint u1)
(define-data-var treasury-locked bool false)
(define-data-var fee-rate-basis-points uint TREASURY-FEE-BASIS-POINTS)
(define-data-var min-voting-threshold uint u100000000) ;; 100 STX worth of voting power needed

;; Helper functions

;; Calculate fee amount
(define-private (calculate-fee (amount uint))
    (/ (* amount (var-get fee-rate-basis-points)) u10000)
)

;; Calculate severity-based reward multiplier
(define-private (get-severity-multiplier (severity uint))
    (match (element-at SEVERITY-MULTIPLIERS (- severity u1))
        multiplier multiplier
        u100 ;; Default multiplier if severity invalid
    )
)

;; Calculate final reward amount based on severity
(define-private (calculate-final-reward (base-amount uint) (severity uint))
    (let
        (
            (multiplier (get-severity-multiplier severity))
            (adjusted-amount (/ (* base-amount multiplier) u100))
        )
        adjusted-amount
    )
)

;; Validate reward recipient
(define-private (is-valid-recipient (recipient principal))
    (and 
        (not (is-eq recipient (as-contract tx-sender)))
        (not (is-eq recipient CONTRACT-OWNER))
    )
)

;; Public functions

;; Create reward pool for bounty (called by organizations)
(define-public (create-reward-pool (bounty-id uint) (amount uint))
    (let
        (
            (release-block (+ stacks-block-height ESCROW-PERIOD-BLOCKS))
        )
        (begin
            (asserts! (>= amount MIN-REWARD-AMOUNT) ERR-INVALID-AMOUNT)
            (asserts! (is-none (map-get? reward-pools bounty-id)) ERR-BOUNTY-NOT-FOUND)
            
            ;; In a real implementation, would transfer STX from organization to contract
            ;; (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
            
            ;; Create reward pool
            (map-set reward-pools bounty-id {
                total-amount: amount,
                available-amount: amount,
                organization: tx-sender,
                created-at: stacks-block-height,
                escrow-released: false,
                release-block: release-block
            })
            
            ;; Update organization deposit tracking
            (map-set organization-deposits tx-sender
                (merge 
                    (default-to 
                        {total-deposited: u0, total-paid-out: u0, active-bounties: u0, last-deposit: u0, reputation-bond: u0}
                        (map-get? organization-deposits tx-sender)
                    )
                    {
                        total-deposited: (+ amount (get total-deposited (default-to {total-deposited: u0, total-paid-out: u0, active-bounties: u0, last-deposit: u0, reputation-bond: u0} (map-get? organization-deposits tx-sender)))),
                        active-bounties: (+ u1 (get active-bounties (default-to {total-deposited: u0, total-paid-out: u0, active-bounties: u0, last-deposit: u0, reputation-bond: u0} (map-get? organization-deposits tx-sender)))),
                        last-deposit: stacks-block-height
                    }
                )
            )
            
            (ok bounty-id)
        )
    )
)

;; Process reward claim for approved submission
(define-public (process-reward-claim (bounty-id uint) (submission-id uint) (researcher principal) (severity-level uint))
    (let
        (
            (pool-info (unwrap! (map-get? reward-pools bounty-id) ERR-BOUNTY-NOT-FOUND))
            (base-reward (get total-amount pool-info))
            (final-reward (calculate-final-reward base-reward severity-level))
            (treasury-fee (calculate-fee final-reward))
            (net-reward (- final-reward treasury-fee))
            (claim-key {bounty-id: bounty-id, submission-id: submission-id})
        )
        (begin
            (asserts! (is-valid-recipient researcher) ERR-INVALID-RECIPIENT)
            (asserts! (is-none (map-get? reward-claims claim-key)) ERR-ALREADY-CLAIMED)
            (asserts! (>= (get available-amount pool-info) final-reward) ERR-INSUFFICIENT-FUNDS)
            
            ;; Create reward claim record
            (map-set reward-claims claim-key {
                researcher: researcher,
                amount: net-reward,
                claimed-at: stacks-block-height,
                severity-level: severity-level,
                status: u1 ;; pending
            })
            
            ;; Update reward pool
            (map-set reward-pools bounty-id
                (merge pool-info
                    {available-amount: (- (get available-amount pool-info) final-reward)}
                )
            )
            
            ;; Update treasury
            (var-set total-treasury (+ (var-get total-treasury) treasury-fee))
            
            ;; Update researcher earnings
            (map-set researcher-earnings researcher
                (merge
                    (default-to
                        {total-earned: u0, total-claims: u0, pending-amount: u0, last-payout: u0, average-severity: u0}
                        (map-get? researcher-earnings researcher)
                    )
                    {
                        pending-amount: (+ net-reward (get pending-amount (default-to {total-earned: u0, total-claims: u0, pending-amount: u0, last-payout: u0, average-severity: u0} (map-get? researcher-earnings researcher)))),
                        total-claims: (+ u1 (get total-claims (default-to {total-earned: u0, total-claims: u0, pending-amount: u0, last-payout: u0, average-severity: u0} (map-get? researcher-earnings researcher))))
                    }
                )
            )
            
            (ok {reward-amount: net-reward, fee-amount: treasury-fee, claim-id: claim-key})
        )
    )
)

;; Execute payout to researcher (can be called after escrow period)
(define-public (execute-payout (bounty-id uint) (submission-id uint))
    (let
        (
            (claim-key {bounty-id: bounty-id, submission-id: submission-id})
            (claim-info (unwrap! (map-get? reward-claims claim-key) ERR-SUBMISSION-NOT-FOUND))
            (pool-info (unwrap! (map-get? reward-pools bounty-id) ERR-BOUNTY-NOT-FOUND))
        )
        (begin
            (asserts! (is-eq (get status claim-info) u1) ERR-ALREADY-CLAIMED)
            (asserts! (>= stacks-block-height (get release-block pool-info)) ERR-ESCROW-EXPIRED)
            
            ;; In a real implementation, would transfer STX to researcher
            ;; (try! (as-contract (stx-transfer? (get amount claim-info) tx-sender (get researcher claim-info))))
            
            ;; Update claim status
            (map-set reward-claims claim-key
                (merge claim-info {status: u2}) ;; paid
            )
            
            ;; Update researcher earnings
            (map-set researcher-earnings (get researcher claim-info)
                (merge
                    (unwrap-panic (map-get? researcher-earnings (get researcher claim-info)))
                    {
                        total-earned: (+ (get amount claim-info) (get total-earned (unwrap-panic (map-get? researcher-earnings (get researcher claim-info))))),
                        pending-amount: (- (get pending-amount (unwrap-panic (map-get? researcher-earnings (get researcher claim-info)))) (get amount claim-info)),
                        last-payout: stacks-block-height
                    }
                )
            )
            
            ;; Update organization stats
            (map-set organization-deposits (get organization pool-info)
                (merge
                    (unwrap-panic (map-get? organization-deposits (get organization pool-info)))
                    {total-paid-out: (+ (get amount claim-info) (get total-paid-out (unwrap-panic (map-get? organization-deposits (get organization pool-info)))))}
                )
            )
            
            ;; Update global counter
            (var-set total-rewards-paid (+ (var-get total-rewards-paid) (get amount claim-info)))
            
            (ok (get amount claim-info))
        )
    )
)

;; Distribute staking rewards to DAO members
(define-public (distribute-staking-rewards (member principal) (reward-amount uint))
    (begin
        (asserts! (> reward-amount u0) ERR-INVALID-AMOUNT)
        (asserts! (<= reward-amount (var-get total-treasury)) ERR-INSUFFICIENT-FUNDS)
        
        ;; Update member staking rewards
        (map-set staking-rewards member
            (merge
                (default-to
                    {total-rewards: u0, last-claim: u0, voting-rewards: u0, participation-bonus: u0}
                    (map-get? staking-rewards member)
                )
                {
                    voting-rewards: (+ reward-amount (get voting-rewards (default-to {total-rewards: u0, last-claim: u0, voting-rewards: u0, participation-bonus: u0} (map-get? staking-rewards member)))),
                    last-claim: stacks-block-height
                }
            )
        )
        
        ;; Reduce treasury
        (var-set total-treasury (- (var-get total-treasury) reward-amount))
        
        (ok reward-amount)
    )
)

;; Create treasury allocation proposal
(define-public (propose-treasury-allocation (purpose (string-ascii 256)) (amount uint) (recipient principal))
    (let
        (
            (allocation-id (var-get next-allocation-id))
        )
        (begin
            (asserts! (> amount u0) ERR-INVALID-AMOUNT)
            (asserts! (<= amount (var-get total-treasury)) ERR-INSUFFICIENT-FUNDS)
            (asserts! (is-valid-recipient recipient) ERR-INVALID-RECIPIENT)
            
            ;; Create allocation proposal
            (map-set treasury-allocations allocation-id {
                purpose: purpose,
                amount: amount,
                recipient: recipient,
                approved: false,
                executed: false,
                created-at: stacks-block-height,
                votes-for: u0,
                votes-against: u0
            })
            
            (var-set next-allocation-id (+ allocation-id u1))
            (ok allocation-id)
        )
    )
)

;; Emergency treasury lock (owner only)
(define-public (emergency-lock-treasury)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set treasury-locked true)
        (ok true)
    )
)

;; Read-only functions

;; Get reward pool information
(define-read-only (get-reward-pool (bounty-id uint))
    (map-get? reward-pools bounty-id)
)

;; Get reward claim information
(define-read-only (get-reward-claim (bounty-id uint) (submission-id uint))
    (map-get? reward-claims {bounty-id: bounty-id, submission-id: submission-id})
)

;; Get researcher earnings
(define-read-only (get-researcher-earnings (researcher principal))
    (map-get? researcher-earnings researcher)
)

;; Get organization deposits
(define-read-only (get-organization-deposits (organization principal))
    (map-get? organization-deposits organization)
)

;; Get staking rewards
(define-read-only (get-staking-rewards (member principal))
    (map-get? staking-rewards member)
)

;; Get treasury allocation
(define-read-only (get-treasury-allocation (allocation-id uint))
    (map-get? treasury-allocations allocation-id)
)

;; Get contract financial stats
(define-read-only (get-financial-stats)
    {
        total-treasury: (var-get total-treasury),
        total-rewards-paid: (var-get total-rewards-paid),
        treasury-locked: (var-get treasury-locked),
        current-fee-rate: (var-get fee-rate-basis-points),
        min-reward-amount: MIN-REWARD-AMOUNT
    }
)

;; Calculate potential reward for severity level
(define-read-only (calculate-potential-reward (base-amount uint) (severity uint))
    (let
        (
            (final-reward (calculate-final-reward base-amount severity))
            (fee-amount (calculate-fee final-reward))
            (net-reward (- final-reward fee-amount))
        )
        {
            gross-reward: final-reward,
            fee-amount: fee-amount,
            net-reward: net-reward,
            severity-multiplier: (get-severity-multiplier severity)
        }
    )
)

;; title: bounty-rewards
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

