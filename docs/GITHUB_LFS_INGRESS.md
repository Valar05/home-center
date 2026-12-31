# Verified Git LFS ingress

Stable Home Center `drive_operation` operations (no extra connector installation):

- `github_admin.lfs.inventory`: owner-scoped immutable source commit/tree, paged candidate paths, Git blob IDs, no mutation. A truncated tree fails closed.
- `github_admin.lfs.ingest_artifact`: accepts an already verified owner-bound Home Center artifact, expected SHA-256/size, explicit private repo/branch/path, approved=true, and requestId.
- `github_admin.lfs.copy_from_git`: accepts source repo, immutable commit, exact path/blob SHA, private destination, approved=true, and requestId. The source is never mutated. Raw Git data is checked against its immutable Git blob SHA; a source LFS pointer resolves to the actual object.
- `github_admin.lfs.verify`: independently reads the specified LFS object from GitHub and compares length and SHA-256.

Each import is limited to 256 MiB per object, streamed from storage or Git, verified on source read, uploaded using the Git LFS basic batch protocol, then downloaded and hashed at GitHub **before** a canonical pointer is written. A separate immutable Git commit readback verifies that exact pointer. Existing identical pointers may be reused; different contents are not overwritten. Audit receipts bind input and object identity. No credential, signed action URL or raw binary is emitted. All source and destination repositories are constrained to the authenticated user's GitHub Admin owner profile; destination must be private and explicit LFS extension tracking must exist. Nested or complex filters fail closed rather than guessing their Git attribute semantics. No public upload, deletion, history rewrite, or branch force is available.

Transfer is deliberately one object per call; the control plane uses streamed I/O without media worker sizing. Inventory and caller-side catalog provide a safe resume point. Retrying an uncertain transfer should reuse the identical requestId, destination and expected identity; verify actual remote object and pointer before treating it as complete. Repository-wide migration must pin a source tree and preserve relative paths, selecting only confirmed project assets rather than blindly moving scripts/builds or deleting source files.

`node tools/github_lfs_contract_test.mjs` verifies provider doubles including independent wrong-byte/missing-object rejection, no premature pointer, no-overwrite, private destination, LFS tracking, host restriction, inventory truncation, raw Git and source LFS resolution. The test is not evidence of a live provider or deployment.

The protocol follows the official Git LFS Batch and Basic Transfer API documents. No new service or deployment worker profile is introduced.
