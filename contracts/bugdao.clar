;; BugDAO - Smart Cybersecurity Bounties Main Contract
;; A decentralized autonomous organization for managing bug bounty programs

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-BOUNTY-NOT-FOUND (err u101))
(define-constant ERR-SUBMISSION-NOT-FOUND (err u102))
(define-constant ERR-ALREADY-VOTED (err u103))
(define-constant ERR-INSUFFICIENT-FUNDS (err u104))
(define-constant ERR-BOUNTY-EXPIRED (err u105))
(define-constant ERR-INVALID-SEVERITY (err u106))
(define-constant ERR-ALREADY-REGISTERED (err u107))
(define-constant ERR-NOT-REGISTERED (err u108))
(define-constant ERR-VOTING-PERIOD-ENDED (err u109))
(define-constant ERR-INVALID-STATUS (err u110))

;; Security severity levels
(define-constant SEVERITY-CRITICAL u4)
(define-constant SEVERITY-HIGH u3)
(define-constant SEVERITY-MEDIUM u2)
(define-constant SEVERITY-LOW u1)

;; Bounty status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-COMPLETED u2)
(define-constant STATUS-EXPIRED u3)
(define-constant STATUS-CANCELLED u4)

;; Submission status constants
(define-constant SUBMISSION-PENDING u1)
(define-constant SUBMISSION-APPROVED u2)
(define-constant SUBMISSION-REJECTED u3)
(define-constant SUBMISSION-DISPUTED u4)

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Minimum voting period (blocks)
(define-constant MIN-VOTING-PERIOD u144) ;; ~24 hours

;; Data structures

;; Bounty information
(define-map bounties
    uint
    {
        organization: principal,
        title: (string-ascii 256),
        description: (string-ascii 1024),
        reward-amount: uint,
        severity-required: uint,
        expiry-block: uint,
        status: uint,
        target-system: (string-ascii 256),
        created-at: uint,
        submissions-count: uint
    }
)

;; Organization registration
(define-map organizations
    principal
    {
        name: (string-ascii 256),
        reputation-score: uint,
        bounties-created: uint,
        total-rewards-paid: uint,
        registered-at: uint,
        is-verified: bool
    }
)

;; Researcher registration
(define-map researchers
    principal
    {
        name: (string-ascii 256),
        reputation-score: uint,
        submissions-count: uint,
        successful-submissions: uint,
        total-rewards-earned: uint,
        registered-at: uint,
        specializations: (string-ascii 512)
    }
)

;; Vulnerability submissions
(define-map submissions
    uint
    {
        bounty-id: uint,
        researcher: principal,
        title: (string-ascii 256),
        description: (string-ascii 2048),
        severity-claimed: uint,
        proof-hash: (string-ascii 128),
        submitted-at: uint,
        status: uint,
        votes-for: uint,
        votes-against: uint,
        voting-deadline: uint
    }
)

;; Voting records
(define-map votes
    {voter: principal, submission-id: uint}
    {vote: bool, voted-at: uint}
)

;; DAO member stakes
(define-map dao-members
    principal
    {
        staked-amount: uint,
        voting-power: uint,
        total-votes-cast: uint,
        reputation-score: uint,
        joined-at: uint
    }
)

;; Contract state variables
(define-data-var next-bounty-id uint u1)
(define-data-var next-submission-id uint u1)
(define-data-var total-bounties uint u0)
(define-data-var total-submissions uint u0)
(define-data-var dao-treasury uint u0)
(define-data-var min-stake-amount uint u1000000) ;; 1 STX minimum stake

;; Helper functions

;; Check if caller is registered organization
(define-private (is-registered-organization (org principal))
    (is-some (map-get? organizations org))
)

;; Check if caller is registered researcher
(define-private (is-registered-researcher (researcher principal))
    (is-some (map-get? researchers researcher))
)

;; Check if caller is DAO member with sufficient stake
(define-private (is-dao-member (member principal))
    (match (map-get? dao-members member)
        dao-info (>= (get staked-amount dao-info) (var-get min-stake-amount))
        false
    )
)

;; Calculate voting power based on stake and reputation
(define-private (calculate-voting-power (stake uint) (reputation uint))
    (+ stake (/ (* reputation u100) u10))
)

;; Public functions

;; Organization registration
(define-public (register-organization (name (string-ascii 256)))
    (begin
        (asserts! (not (is-registered-organization tx-sender)) ERR-ALREADY-REGISTERED)
        (map-set organizations tx-sender {
            name: name,
            reputation-score: u100, ;; Starting reputation
            bounties-created: u0,
            total-rewards-paid: u0,
            registered-at: stacks-block-height,
            is-verified: false
        })
        (ok true)
    )
)

;; Researcher registration
(define-public (register-researcher (name (string-ascii 256)) (specializations (string-ascii 512)))
    (begin
        (asserts! (not (is-registered-researcher tx-sender)) ERR-ALREADY-REGISTERED)
        (map-set researchers tx-sender {
            name: name,
            reputation-score: u100, ;; Starting reputation
            submissions-count: u0,
            successful-submissions: u0,
            total-rewards-earned: u0,
            registered-at: stacks-block-height,
            specializations: specializations
        })
        (ok true)
    )
)

;; DAO member registration (requires staking)
(define-public (join-dao (stake-amount uint))
    (begin
        (asserts! (>= stake-amount (var-get min-stake-amount)) ERR-INSUFFICIENT-FUNDS)
        ;; In a real implementation, would transfer STX to contract
        (map-set dao-members tx-sender {
            staked-amount: stake-amount,
            voting-power: (calculate-voting-power stake-amount u100),
            total-votes-cast: u0,
            reputation-score: u100,
            joined-at: stacks-block-height
        })
        (var-set dao-treasury (+ (var-get dao-treasury) stake-amount))
        (ok true)
    )
)

;; Create a new bounty
(define-public (create-bounty 
    (title (string-ascii 256))
    (description (string-ascii 1024))
    (reward-amount uint)
    (severity-required uint)
    (duration-blocks uint)
    (target-system (string-ascii 256))
)
    (let
        (
            (bounty-id (var-get next-bounty-id))
            (expiry-block (+ stacks-block-height duration-blocks))
        )
        (begin
            (asserts! (is-registered-organization tx-sender) ERR-NOT-REGISTERED)
            (asserts! (<= severity-required SEVERITY-CRITICAL) ERR-INVALID-SEVERITY)
            (asserts! (>= severity-required SEVERITY-LOW) ERR-INVALID-SEVERITY)
            (asserts! (> reward-amount u0) ERR-INSUFFICIENT-FUNDS)
            
            ;; Create the bounty
            (map-set bounties bounty-id {
                organization: tx-sender,
                title: title,
                description: description,
                reward-amount: reward-amount,
                severity-required: severity-required,
                expiry-block: expiry-block,
                status: STATUS-ACTIVE,
                target-system: target-system,
                created-at: stacks-block-height,
                submissions-count: u0
            })
            
            ;; Update organization stats
            (map-set organizations tx-sender
                (merge (unwrap-panic (map-get? organizations tx-sender))
                    {bounties-created: (+ (get bounties-created (unwrap-panic (map-get? organizations tx-sender))) u1)}
                )
            )
            
            ;; Update counters
            (var-set next-bounty-id (+ bounty-id u1))
            (var-set total-bounties (+ (var-get total-bounties) u1))
            
            (ok bounty-id)
        )
    )
)

;; Submit vulnerability report
(define-public (submit-vulnerability 
    (bounty-id uint)
    (title (string-ascii 256))
    (description (string-ascii 2048))
    (severity-claimed uint)
    (proof-hash (string-ascii 128))
)
    (let
        (
            (submission-id (var-get next-submission-id))
            (bounty-info (unwrap! (map-get? bounties bounty-id) ERR-BOUNTY-NOT-FOUND))
            (voting-deadline (+ stacks-block-height MIN-VOTING-PERIOD))
        )
        (begin
            (asserts! (is-registered-researcher tx-sender) ERR-NOT-REGISTERED)
            (asserts! (is-eq (get status bounty-info) STATUS-ACTIVE) ERR-INVALID-STATUS)
            (asserts! (< stacks-block-height (get expiry-block bounty-info)) ERR-BOUNTY-EXPIRED)
            (asserts! (<= severity-claimed SEVERITY-CRITICAL) ERR-INVALID-SEVERITY)
            (asserts! (>= severity-claimed SEVERITY-LOW) ERR-INVALID-SEVERITY)
            
            ;; Create submission
            (map-set submissions submission-id {
                bounty-id: bounty-id,
                researcher: tx-sender,
                title: title,
                description: description,
                severity-claimed: severity-claimed,
                proof-hash: proof-hash,
                submitted-at: stacks-block-height,
                status: SUBMISSION-PENDING,
                votes-for: u0,
                votes-against: u0,
                voting-deadline: voting-deadline
            })
            
            ;; Update bounty submission count
            (map-set bounties bounty-id
                (merge bounty-info
                    {submissions-count: (+ (get submissions-count bounty-info) u1)}
                )
            )
            
            ;; Update researcher stats
            (map-set researchers tx-sender
                (merge (unwrap-panic (map-get? researchers tx-sender))
                    {submissions-count: (+ (get submissions-count (unwrap-panic (map-get? researchers tx-sender))) u1)}
                )
            )
            
            ;; Update counters
            (var-set next-submission-id (+ submission-id u1))
            (var-set total-submissions (+ (var-get total-submissions) u1))
            
            (ok submission-id)
        )
    )
)

;; Vote on a submission (DAO members only)
(define-public (vote-on-submission (submission-id uint) (vote-for bool))
    (let
        (
            (submission-info (unwrap! (map-get? submissions submission-id) ERR-SUBMISSION-NOT-FOUND))
            (voter-info (unwrap! (map-get? dao-members tx-sender) ERR-NOT-AUTHORIZED))
            (vote-key {voter: tx-sender, submission-id: submission-id})
        )
        (begin
            (asserts! (is-dao-member tx-sender) ERR-NOT-AUTHORIZED)
            (asserts! (< stacks-block-height (get voting-deadline submission-info)) ERR-VOTING-PERIOD-ENDED)
            (asserts! (is-none (map-get? votes vote-key)) ERR-ALREADY-VOTED)
            (asserts! (is-eq (get status submission-info) SUBMISSION-PENDING) ERR-INVALID-STATUS)
            
            ;; Record vote
            (map-set votes vote-key {
                vote: vote-for,
                voted-at: stacks-block-height
            })
            
            ;; Update submission vote counts
            (if vote-for
                (map-set submissions submission-id
                    (merge submission-info
                        {votes-for: (+ (get votes-for submission-info) (get voting-power voter-info))}
                    )
                )
                (map-set submissions submission-id
                    (merge submission-info
                        {votes-against: (+ (get votes-against submission-info) (get voting-power voter-info))}
                    )
                )
            )
            
            ;; Update voter stats
            (map-set dao-members tx-sender
                (merge voter-info
                    {total-votes-cast: (+ (get total-votes-cast voter-info) u1)}
                )
            )
            
            (ok true)
        )
    )
)

;; Finalize submission voting (can be called by anyone after voting period)
(define-public (finalize-submission (submission-id uint))
    (let
        (
            (submission-info (unwrap! (map-get? submissions submission-id) ERR-SUBMISSION-NOT-FOUND))
            (votes-for (get votes-for submission-info))
            (votes-against (get votes-against submission-info))
            (new-status (if (> votes-for votes-against) SUBMISSION-APPROVED SUBMISSION-REJECTED))
        )
        (begin
            (asserts! (>= stacks-block-height (get voting-deadline submission-info)) ERR-VOTING-PERIOD-ENDED)
            (asserts! (is-eq (get status submission-info) SUBMISSION-PENDING) ERR-INVALID-STATUS)
            
            ;; Update submission status
            (map-set submissions submission-id
                (merge submission-info {status: new-status})
            )
            
            ;; If approved, update researcher reputation
            (if (is-eq new-status SUBMISSION-APPROVED)
                (begin
                    (map-set researchers (get researcher submission-info)
                        (merge (unwrap-panic (map-get? researchers (get researcher submission-info)))
                            {successful-submissions: (+ (get successful-submissions (unwrap-panic (map-get? researchers (get researcher submission-info)))) u1)}
                        )
                    )
                    (ok {status: "approved", submission-id: submission-id})
                )
                (ok {status: "rejected", submission-id: submission-id})
            )
        )
    )
)

;; Read-only functions

;; Get bounty information
(define-read-only (get-bounty (bounty-id uint))
    (map-get? bounties bounty-id)
)

;; Get submission information
(define-read-only (get-submission (submission-id uint))
    (map-get? submissions submission-id)
)

;; Get organization information
(define-read-only (get-organization (org principal))
    (map-get? organizations org)
)

;; Get researcher information
(define-read-only (get-researcher (researcher principal))
    (map-get? researchers researcher)
)

;; Get DAO member information
(define-read-only (get-dao-member (member principal))
    (map-get? dao-members member)
)

;; Get contract stats
(define-read-only (get-contract-stats)
    {
        total-bounties: (var-get total-bounties),
        total-submissions: (var-get total-submissions),
        dao-treasury: (var-get dao-treasury),
        min-stake-amount: (var-get min-stake-amount)
    }
)

;; Check if user has voted on submission
(define-read-only (has-voted (voter principal) (submission-id uint))
    (is-some (map-get? votes {voter: voter, submission-id: submission-id}))
)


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

