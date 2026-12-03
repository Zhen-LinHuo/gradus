;;; release/guix.scm — the environment a release build runs in.
;;;
;;; The documentation build has its own manifest next to this one; a release
;;; build needs the installer's tools instead — guix to build the image, and
;;; the utilities the Makefile calls (install, sha256sum, sed, git, tar).
;;;
;;;   guix shell -m release/guix.scm -- make release-assets CAPSA_COMMIT=<sha>
;;;
;;; Keeping this list apart from guix.scm is deliberate: the docs build should
;;; not start downloading a Guix that builds images, and a release build should
;;; not depend on uv.

(specifications->manifest
 '("guix"
   "guile"
   "coreutils"
   "sed"
   "findutils"
   "git"
   "tar"
   "gzip"
   "make"
   ;; The workflow publishes through gh; the executor image has neither gh
   ;; nor make, so anything the workflow runs has to be pinned here.
   "github-cli"))
