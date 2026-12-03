# Repository conventions

These rules apply to humans and to automated contributors alike.

## Language

British English in documentation, comments and user-facing strings (`-ise`,
`-our`, `-re`, `-ence`). The installer's messages are part of the product's
surface: write them as sentences, not as codes.

## Documentation first

The documents in `docs/` are the specification, and `docs/index.md` is the map
of them: `contract.md` for the external contract, `pages.md` for the wizard
surface, `install-flow.md` for the stage order and the settings' provenance,
`architecture.md` for the structure and the core/frontend boundary,
`webui.md` for the browser front end, `testing.md` for the acceptance tests,
`implementation.md` for the module layout, `upstream.md` for the boundary with
Guix. Code is written from the reviewed documents, never the other way round.
A change in behaviour that is not reflected there is incomplete, regardless of
whether the code works. Status lives in the roadmap in `README.md`; a document
in `docs/` states what the software does, not how far along it is.

Promote a feature to the roadmap in `README.md` only after its page or option is
specified in `docs/`. Specifications describe observable behaviour; they do not
describe implementation.

## Commits

- Conventional Commits: `feat:`, `fix:`, `docs:`, `test:`, `refactor:`,
  `chore:`.
- Imperative mood, no trailing full stop, subject at most 72 characters.
- The body explains *why*; the diff already explains *what*.
- Every commit is signed.
- This section governs commits in **this** repository. A patch destined for Guix
  follows Guix's rules instead: ChangeLog-format log, `Signed-off-by` trailer,
  `git format-patch --base`. See `docs/implementation.md`.

## Language and upstream patches

- The implementation language is Guile Scheme. Coding conventions are in
  `docs/implementation.md`; they are Guix's conventions on purpose.
- Do not copy code from this AGPL-3.0-or-later repository into a Guix patch.
  Upstream patches are written for Guix and offered under Guix's licence.
- A patch that cannot be sent upstream without mentioning a private machine,
  domain or fleet is not upstreamable; keep it here and say so in the commit.

## Syntax gate

The implementation is Guile Scheme, where a single unbalanced parenthesis
silences an entire file. Before committing, run `make check-parens`: it reads
every tracked `.scm` file through the Guile reader and fails with the exact
location of the first imbalance. It is part of `make check`.

## Branches and review

The model is `feat/* → development → master`:

```
docs/* · feat/* · fix/* ──merge──▶ development ──pull request──▶ master ──tag──▶ release
   short-lived                     integration                    release line
```

- `master` is the release line. It is protected by a repository ruleset: no
  direct push, no deletion, no force push, signed commits only, and every
  change arrives through a pull request. Feature work never lands on `master`
  directly.
- `development` is the integration line. Direct pushes are allowed; deletion and
  force pushes are not.
- Work happens on `feat/<topic>`, `fix/<topic>` or `docs/<topic>`, cut from
  `development` and merged back into it.
- `development` reaches `master` by pull request, **merge-merged**. Of the
  three methods a forge offers, only two can be used here, and one of them is
  right:
  - *squash* authors a new commit under the forge's identity. The signature a
    reviewer then checks is the forge's, not the author's, so
    `required_signatures` passes for the wrong reason.
  - *rebase* keeps the author's commit — but GitHub refuses it outright on a
    branch that requires signatures: `Rebase merges cannot be automatically
    signed by GitHub`. It is not a setting that can be turned on.
  - *merge* keeps the author's commits and their signatures. That is what this
    repository uses.
- The flow is one-way. Nothing is merged from `master` back into `development`.
  Linear history on the release line was tried and dropped: with squash broken
  and rebase unavailable, a linear release line can only be written by replaying
  history by hand, and the reverse merges that repair it are what made
  `development` unrebased in the first place.
- Tags are created on `master` only.
- A change to the contract needs its own commit and an explicit version
  decision (see below).

## Versioning

- `VERSION` holds the product version, plain SemVer without build metadata.
- The contract version lives in `docs/contract.md` and changes only on a
  breaking change to an existing caller.
- Product major version never runs ahead of contract major version.
- Releases are tagged `vX.Y.Z` on `master`, signed, with the acceptance-test
  evidence from `docs/testing.md` in the release notes.

## Testing

- Documentation-only changes need no installation test.
- Any change to storage, boot, source or answer-file handling requires the tests
  in `docs/testing.md` that cover that area, on the release candidate; T2 and T5
  are the minimum, and T6–T8 apply when the change touches proxy, substitute
  services or bootloader selection. T1-u is required before the first public
  release; T1-i before the interactive pages are called usable.
- Test evidence is a transcript and a diffable artefact, never a screenshot.
- Heavy builds and VM runs happen on a dedicated build host with KVM enabled,
  never on a machine whose availability matters during the test.

## Confidentiality gate

This repository is public. Before every commit, check the staged diff for
private identifiers: fleet names, internal domains, host names, private cache
URLs, IP addresses of machines that are not part of the product. A hit is
removed or generalised; it is never explained away.

A stronger version of this gate exists on the maintainer's machine, driven by an
untracked pattern file. That list is local and is not part of this tree; a
contributor must not need it.

## Identity

Commits use the identity configured for this repository, never a machine's
default. Automated contributors must check
`git log -1 --format='%an <%ae>'` before the first commit of a session.

## Local notes

An untracked `AGENTS.local.md` may exist on the maintainer's machine. It holds
machine-local facts — the signing identity, the build host, the private pattern
list — and it is never referenced by tracked documentation, never referenced by
code, and never committed. Everything a contributor needs is in this file.

## Scope discipline

The installer does not manage an installed system and does not know about
fleets, roles or sites. A patch that adds a proper noun outside standard system
vocabulary is rejected, however convenient it is.
