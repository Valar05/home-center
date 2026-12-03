# HC-CREATOR-001 v2.0.1: native live queries

Supersedes unexecuted v1.1.0. No analytics cache, history database, polling or cooldown. Every query performs a native account identity check and provider request. No automatic refresh. Provider reporting latency remains distinct from retrieval time. Query results are returned in the MCP response, not stored by this module.

Implemented: flexible YouTube Data list requests, Analytics reports.query, Reporting reportTypes/jobs/reports metadata lists; Instagram account/media/stories/insights/comment edges with caller-selected fields and metrics, bounded pages and opaque cursors. Actual report file download, dynamic discovery-driven method dispatch, OAuth enrollment/renewal/revocation UI, publishing, scheduling, comment mutations and media transport integration are NOT implemented. Publication/schedule plan operations are shape validation only, not approvals or execution. Do not advertise these as deployed capabilities.

Separate owner-bound Secret Manager credentials as in prior proposal; secret name creator-<first 32 hex of SHA256(lowercase email)>-youtube or -instagram. JSON owner is full email digest, platform and accountId required. YouTube requires clientId/clientSecret/refreshToken, Instagram requires apiVersion/accessToken. Never paste tokens into chat, Git or command history. Provider consent and exact secret IAM are pending. Do not deploy until verified. Existing Drive OAuth unchanged. No provider calls during installation. No analytics persistence. No writes to main.

Source base 3e8a133b0170201e2cf3abd768cedbe7b15bae28; locked bridge SHA256 5e0463e5b8128d28fd331fd4f04b61762a779c3ccd59c45379d30371e59f42ed. Isolated review branch only, no deployment. Tests are fixtures, not live provider proof.

Remaining implementation requires artifact-bound approval, durable idempotent mutation and scheduling executor, provider setup and live acceptance, actual billing baseline and repository review gates. Do not claim full migration completion from this branch.

Recovery v2.0.1: independent private sparse clone, bounded diagnostic log, exact staged-path guard; no change to provider implementation. Previous failed worktree is preserved.
