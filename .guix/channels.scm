;; .guix/channels.scm — the channel pin the documentation build resolves against.
;;
;; Why pin a commit instead of following (branch "master"): bordeaux serves
;; substitutes for exactly one revision of master at a time.  Following the
;; moving HEAD means every derivation hash comes from a different moment than
;; the build farm's, every narinfo comes back empty, and guix rebuilds the
;; whole bootstrap chain from seed — which is what turned the first CI runs
;; into a thirty-minute compile of `uv` and its toolchain.
;;
;; The pin below is the revision qa.guix.gnu.org/branch/master reports as
;; built; release tags are not an option, because bordeaux serves branch
;; revisions and not tags (QA has no tag view either).
;;
;; Bump policy: event-driven only — when this revision ages out of the build
;; farm, or a package this file's manifest needs stops existing.  To bump,
;; read the revision hash from qa.guix.gnu.org/branch/master, then confirm
;; narinfo answers on bordeaux with
;;   GUIX_SUBSTITUTE_URLS="https://bordeaux.guix.gnu.org https://ci.guix.gnu.org" \
;;     guix time-machine -C .guix/channels.scm -- build --dry-run guix uv python
;; — "would be downloaded" is the answer that matters; "would be built" means
;; the revision has aged out.  Do not chase the branch.
(list
 (channel
  (name 'guix)
  (url "https://git.guix.gnu.org/guix.git")
  (commit "3f5d79669b7e9d2e80485eff32f8c1b1ad707844")
  (introduction
   (make-channel-introduction
    "9edb3f66fd807b096b48283debdcddccfea34bad"   ; 2020-05-26
    (openpgp-fingerprint
     "BBB0 2DDF 2CEA F6A8 0D1D  E643 A2A0 6DF2 A33A 54FA")))))
