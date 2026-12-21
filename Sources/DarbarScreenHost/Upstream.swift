// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.

/// The Sill release this fork is cut from. Sent to the coordinator as `hostVersion`, so devices see the
/// upstream version and decide what this Mac can do from it (sill:docs/COMPATIBILITY.md). Never
/// Darbar's own version. Bump it at every rebase (DARBAR.md, "Monthly rebase").
enum Upstream {
    static let version = "0.6.2"
}
