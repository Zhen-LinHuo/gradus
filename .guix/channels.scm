;; .guix/channels.scm — the channel pin the documentation build resolves against.
;;
;; Why pin a commit instead of following (branch "master"): bordeaux serves
;; substitutes for exactly one revision of master at a time.  Following the
;; moving HEAD means every derivation hash comes from a different moment than
;; the build farm's, every narinfo comes back empty, and guix rebuilds the
;; whole bootstrap chain from seed — which is what turned the first CI runs
;; into a thirty-minute compile of `uv` and its toolchain.
;;
;; fc3d77383da1fd87e40a5e35a41786a095080aec is the revision qa.guix.gnu.org
;; reports as built, with 99.1% substitute availability on x86_64-linux.
;; Release tags are not an option: bordeaux serves branch revisions, not tags.
;;
;; Bump policy: event-driven only — when this revision ages out of the build
;; farm, or a package this file's manifest needs stops existing.  Confirm
;; narinfo answers on bordeaux before changing it; do not chase the branch.
(list
 (channel
  (name 'guix)
  (url "https://git.guix.gnu.org/guix.git")
  (commit "fc3d77383da1fd87e40a5e35a41786a095080aec")
  (introduction
   (make-channel-introduction
    "9edb3f66fd807b096b48283debdcddccfea34bad"   ; 2020-05-26
    (openpgp-fingerprint
     "BBB0 2DDF 2CEA F6A8 0D1D  E643 A2A0 6DF2 A33A 54FA")))))
